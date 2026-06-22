(* Print the documentation of an item named by an odoc reference.

   This is, in essence, the reference-resolution half of [odoc link] (see
   [src/odoc/url.ml] in odoc, the [odoc html-url] command) run standalone over
   the whole switch, followed by fetching and rendering the resolved item's doc
   comment. Three stages:

   1. Scan the switch's [doc/] tree once for the include directories (dirs
      holding [.odoc] files) and an index of linked units ([.odocl] by name).
   2. Resolve the reference string to a canonical identifier with
      [Odoc_xref2.Ref_tools.resolve_reference], exactly as odoc does.
   3. Load the identifier's owning unit's [.odocl] and walk its [Lang] tree to
      the item, returning its doc comment, then render it to Markdown. *)

module Id = Odoc_model.Paths.Identifier
module Lang = Odoc_model.Lang

(* {1 Stage 1: scan the switch} *)

(* All files (not directories) beneath [root], recursively. *)
let all_files root =
  let rec loop acc dir =
    match Bos.OS.Dir.contents ~rel:false dir with
    | Error _ -> acc
    | Ok entries ->
        List.fold_left
          (fun acc p ->
            match Bos.OS.Dir.exists p with
            | Ok true -> loop acc p
            | _ -> p :: acc)
          acc entries
  in
  loop [] root

(* The include directories (every dir containing a [.odoc] file) and an index
   from capitalised unit name to its [.odocl] files. odoc names a compilation
   unit's file after the lowercased module name, e.g. [Astring] ->
   [astring.odocl], and [Accessible_paths] looks units up by capitalised
   basename, so we key the index the same way. *)
let scan sw =
  let files = all_files (Switch.doc_dir sw) in
  let dirs = Hashtbl.create 256 in
  let odocl = Hashtbl.create 256 in
  List.iter
    (fun p ->
      match Fpath.get_ext p with
      | ".odoc" ->
          let d = Fpath.parent p in
          Hashtbl.replace dirs (Fpath.to_string d) d
      | ".odocl" ->
          let name =
            Fpath.(rem_ext p |> basename) |> String.capitalize_ascii
          in
          Hashtbl.add odocl name p
      | _ -> ())
    files;
  let dirs = Hashtbl.fold (fun _ d acc -> d :: acc) dirs [] in
  (dirs, odocl)

(* {1 Stage 2: resolve the reference} *)

let resolve_to_id ~directories ref_str =
  let directories =
    List.map
      (fun d -> Odoc_odoc.Fs.Directory.of_string (Fpath.to_string d))
      directories
  in
  let resolver =
    Odoc_odoc.Resolver.create ~important_digests:false ~directories
      ~open_modules:[] ~roots:None
  in
  let warnings_options =
    {
      Odoc_model.Error.warn_error = false;
      print_warnings = false;
      warnings_tag = None;
    }
  in
  match
    Odoc_model.Semantics.parse_reference ref_str
    |> Odoc_model.Error.handle_errors_and_warnings ~warnings_options
  with
  | Error (`Msg m) ->
      Error (`Msg (Printf.sprintf "cannot parse reference %S: %s" ref_str m))
  | Ok reference -> (
      let env = Odoc_odoc.Resolver.build_env_for_reference resolver in
      match
        Odoc_xref2.Ref_tools.resolve_reference env reference
        |> Odoc_model.Error.raise_warnings
      with
      | Error e ->
          Error
            (`Msg
               (Format.asprintf "cannot resolve reference %S: %a" ref_str
                  Odoc_xref2.Errors.Tools_error.pp_reference_lookup_error e))
      | Ok (resolved, _synopsis) -> (
          match Odoc_model.Paths.Reference.Resolved.identifier resolved with
          | Some id -> Ok id
          | None ->
              Error
                (`Msg
                   (Printf.sprintf
                      "reference %S resolves to a hidden item with no \
                       identifier"
                      ref_str))))

(* {1 Stage 3: fetch the doc comment from the linked unit} *)

(* The signature exposed by a module/module-type expression, when an expansion
   is present (it always is in a linked [.odocl]). *)
let rec simple_expansion_sig : Lang.ModuleType.simple_expansion -> _ = function
  | Signature s -> Some s
  | Functor (_, e) -> simple_expansion_sig e

let rec modtype_expr_sig : Lang.ModuleType.expr -> Lang.Signature.t option =
  function
  | Signature s -> Some s
  | Path { p_expansion = Some se; _ } -> simple_expansion_sig se
  | With { w_expansion = Some se; _ } -> simple_expansion_sig se
  | TypeOf { t_expansion = Some se; _ } -> simple_expansion_sig se
  | Strengthen { s_expansion = Some se; _ } -> simple_expansion_sig se
  | Functor (_, e) -> modtype_expr_sig e
  | Path { p_expansion = None; _ }
  | With { w_expansion = None; _ }
  | TypeOf { t_expansion = None; _ }
  | Strengthen { s_expansion = None; _ } ->
      None

let module_decl_sig : Lang.Module.decl -> Lang.Signature.t option = function
  | Alias (_, Some se) -> simple_expansion_sig se
  | Alias (_, None) -> None
  | ModuleType e -> modtype_expr_sig e

(* A module's own declaration is frequently undocumented, the prose living in
   the top-comment of its signature instead (the [(** ... *)] just inside
   [sig]). Prefer the attached doc, fall back to that top-comment. *)
let prefer (doc : Odoc_model.Comment.docs) fallback =
  if doc.elements <> [] then doc
  else match fallback with Some sg -> sg.Lang.Signature.doc | None -> doc

let rec search_sig matches (sg : Lang.Signature.t) =
  List.find_map (search_item matches) sg.items

and search_item matches (item : Lang.Signature.item) :
    Odoc_model.Comment.docs option =
  match item with
  | Module (_, m) ->
      let sg = module_decl_sig m.type_ in
      if matches (m.id :> Id.t) then Some (prefer m.doc sg)
      else Option.bind sg (search_sig matches)
  | ModuleType mt ->
      let sg = Option.bind mt.expr modtype_expr_sig in
      if matches (mt.id :> Id.t) then Some (prefer mt.doc sg)
      else Option.bind sg (search_sig matches)
  | ModuleSubstitution ms ->
      if matches (ms.id :> Id.t) then Some ms.doc else None
  | ModuleTypeSubstitution mts ->
      if matches (mts.id :> Id.t) then Some mts.doc else None
  | Type (_, t) -> if matches (t.id :> Id.t) then Some t.doc else search_type matches t
  | TypeSubstitution t ->
      if matches (t.id :> Id.t) then Some t.doc else search_type matches t
  | TypExt te ->
      List.find_map
        (fun (c : Lang.Extension.Constructor.t) ->
          if matches (c.id :> Id.t) then Some c.doc else None)
        te.constructors
  | Exception e ->
      if matches (e.id :> Id.t) then Some e.doc else search_args matches e.args
  | Value v -> if matches (v.id :> Id.t) then Some v.doc else None
  | Class (_, c) ->
      if matches (c.id :> Id.t) then Some c.doc
      else Option.bind c.expansion (search_class_sig matches)
  | ClassType (_, ct) ->
      if matches (ct.id :> Id.t) then Some ct.doc
      else Option.bind ct.expansion (search_class_sig matches)
  | Include i -> search_sig matches i.expansion.content
  | Open _ | Comment _ -> None

and search_type matches (t : Lang.TypeDecl.t) =
  match t.representation with
  | None -> None
  | Some (Variant cs) -> List.find_map (search_constructor matches) cs
  | Some (Record fs) -> List.find_map (search_field matches) fs
  | Some (Record_unboxed_product fs) ->
      List.find_map
        (fun (f : Lang.TypeDecl.UnboxedField.t) ->
          if matches (f.id :> Id.t) then Some f.doc else None)
        fs
  | Some Extensible -> None

and search_constructor matches (c : Lang.TypeDecl.Constructor.t) =
  if matches (c.id :> Id.t) then Some c.doc else search_args matches c.args

and search_args matches : Lang.TypeDecl.Constructor.argument -> _ = function
  | Record fs -> List.find_map (search_field matches) fs
  | Tuple _ -> None

and search_field matches (f : Lang.TypeDecl.Field.t) =
  if matches (f.id :> Id.t) then Some f.doc else None

and search_class_sig matches (cs : Lang.ClassSignature.t) =
  List.find_map
    (fun (item : Lang.ClassSignature.item) ->
      match item with
      | Method m -> if matches (m.id :> Id.t) then Some m.doc else None
      | InstanceVariable v ->
          if matches (v.id :> Id.t) then Some v.doc else None
      | Constraint _ | Inherit _ | Comment _ -> None)
    cs.items

let docs_of_unit target (cu : Lang.Compilation_unit.t) =
  let matches id = Id.equal id target in
  match cu.content with
  | Pack _ -> None
  | Module sg ->
      if matches (cu.id :> Id.t) then Some sg.doc else search_sig matches sg

(* A unit owns [target] when its root identifier is a suffix of [target]'s key.
   Identifier keys are dotted from the leaf up to the root container page (the
   package), e.g. [t_result.r_Stdlib.p_stdlib.p_ocamlfind], so this both
   confirms the right unit and disambiguates a module name that occurs in more
   than one package — we must load the very unit the reference resolved into,
   not just any file of the same name. *)
let owns target (cu : Lang.Compilation_unit.t) =
  let tk = target.Id.ikey and uk = (cu.id :> Id.t).Id.ikey in
  let lt = String.length tk and lu = String.length uk in
  lt >= lu && String.sub tk (lt - lu) lu = uk

let load_cu path =
  match Odoc_odoc.Odoc_file.load path with
  | Ok { content = Unit_content cu; _ } -> Some cu
  | Ok _ | Error (`Msg _) -> None

let load_unit odocl ref_str id =
  match Id.fullname id with
  | [] -> Error (`Msg "could not determine the root module of the reference")
  | root :: _ -> (
      match Hashtbl.find_all odocl (String.capitalize_ascii root) with
      | [] ->
          Error
            (`Msg
               (Printf.sprintf
                  "reference %S resolves into %s, but no linked documentation \
                   for it was found in the switch"
                  ref_str root))
      | candidates -> (
          (* Prefer the unit that actually owns the identifier; fall back to
             the first loadable candidate if the keying scheme ever changes. *)
          let rec pick fallback = function
            | [] -> fallback
            | path :: rest -> (
                match load_cu path with
                | Some cu when owns id cu -> Some cu
                | Some cu -> pick (match fallback with None -> Some cu | f -> f) rest
                | None -> pick fallback rest)
          in
          match pick None candidates with
          | Some cu -> Ok cu
          | None ->
              Error
                (`Msg
                   (Printf.sprintf
                      "could not load any linked documentation for %s" root))))

(* {1 Rendering} *)

let config = Odoc_markdown.Config.make ~root_url:None ~allow_html:false ()

(* A single leaf item's doc comment, on its own. *)
let render_docs (docs : Odoc_model.Comment.docs) =
  let blocks =
    Odoc_document.Comment.standalone docs.elements
    |> Odoc_markdown.Generator.items ~config
         ~resolve:(Odoc_markdown.Link.Base "")
  in
  Odoc_markdown.Renderer.to_string (Odoc_markdown.Renderer.Block.Blocks blocks)

let render_page_content (p : Odoc_document.Renderer.page) =
  let b = Buffer.create 4096 in
  let fmt = Format.formatter_of_buffer b in
  p.content fmt;
  Format.pp_print_flush fmt ();
  Buffer.contents b

(* Render the whole compilation unit to its tree of Markdown pages (the unit's
   own page plus a child page per nested module/class), then return the page
   whose path is [target] — i.e. the full content of the referenced module,
   not just its top-comment. *)
let render_module_page cu target =
  let doc =
    Odoc_document.Renderer.document_of_compilation_unit
      ~syntax:Odoc_document.Renderer.OCaml cu
  in
  let pages = Odoc_markdown.Generator.render ~config doc in
  let same a b =
    Odoc_document.Url.Path.to_list a = Odoc_document.Url.Path.to_list b
  in
  let rec find pages =
    List.find_map
      (fun (p : Odoc_document.Renderer.page) ->
        if same p.path target then Some p else find p.children)
      pages
  in
  Option.map render_page_content (find pages)

(* {1 Entry point} *)

(* The resolver prints ambiguity notices straight to stderr (it cannot help it:
   the same module name legitimately occurs in several packages when the whole
   switch is on the search path). We follow the resolved identifier, so the
   "first match" it reports is the right one — silence the noise around the
   call. Errors are returned as values, not printed, so nothing useful is lost. *)
let with_suppressed_stderr f =
  flush stderr;
  let saved = Unix.dup Unix.stderr in
  let devnull = Unix.openfile "/dev/null" [ Unix.O_WRONLY ] 0o600 in
  Unix.dup2 devnull Unix.stderr;
  Unix.close devnull;
  Fun.protect f ~finally:(fun () ->
      flush stderr;
      Unix.dup2 saved Unix.stderr;
      Unix.close saved)

(* The leaf-item fallback: just the doc comment. *)
let docstring_of ref_str id cu =
  match docs_of_unit id cu with
  | None | Some { elements = []; _ } ->
      Error (`Msg (Printf.sprintf "no documentation found for %s" ref_str))
  | Some docs -> Ok (render_docs docs)

let show sw ref_str =
  let directories, odocl = scan sw in
  Result.bind (with_suppressed_stderr (fun () -> resolve_to_id ~directories ref_str))
  @@ fun id ->
  Result.bind (load_unit odocl ref_str id) @@ fun cu ->
  (* An identifier whose URL has no anchor is its own page (a module, module
     type, class or the unit itself): render that whole page. Anything with an
     anchor is an item living inside a page (a value, type, exception, …): show
     just its doc comment. *)
  let url = Odoc_document.Url.from_identifier ~stop_before:false id in
  if url.Odoc_document.Url.Anchor.anchor = "" then
    match render_module_page cu url.Odoc_document.Url.Anchor.page with
    | Some s -> Ok s
    | None -> docstring_of ref_str id cu
  else docstring_of ref_str id cu
