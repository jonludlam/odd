(* Print the documentation of an item named by an odoc reference.

   This is, in essence, the reference-resolution half of [odoc link] (see
   [src/odoc/url.ml] in odoc, the [odoc html-url] command) run standalone over
   the whole switch, followed by fetching and rendering the resolved item's doc
   comment. Three stages:

   1. Scan the switch's [odoc/] tree once for the include directories (dirs
      holding [.odoc] files) and an index of linked units ([.odocl] by name).
   2. Resolve the reference string to a canonical identifier with
      [Odoc_xref2.Ref_tools.resolve_reference], exactly as odoc does.
   3. Load the identifier's owning unit's [.odocl] and walk its [Lang] tree to
      the item, returning its doc comment, then render it to Markdown. *)

module Id = Odoc_model.Paths.Identifier
module Lang = Odoc_model.Lang
module Url = Odoc_document.Url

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

(* Immediate subdirectories of [dir], as (basename, path) pairs. *)
let subdirs dir =
  match Bos.OS.Dir.contents ~rel:false dir with
  | Error _ -> []
  | Ok entries ->
      List.filter_map
        (fun p ->
          match Bos.OS.Dir.exists p with
          | Ok true -> Some (Fpath.basename p, p)
          | _ -> None)
        entries

type scan = {
  odoc : Fpath.t;  (** the switch's [odoc/] root *)
  directories : Fpath.t list;  (** every dir holding a [.odoc] (the [-I] set) *)
  odocl : (string, Fpath.t) Hashtbl.t;  (** capitalised unit name -> [.odocl] *)
  page_roots : (string * Fpath.t) list;  (** package name -> [odoc/<pkg>] ([-P]) *)
  lib_roots : (string * Fpath.t) list;
      (** library name -> [odoc/<pkg>/<lib>] ([-L]) *)
}

(* The driver links each package with [-P <pkg>:odoc/<pkg>] for every package
   and [-L <lib>:odoc/<pkg>/<lib>] for every library (see [landing_pages.ml] and
   [odoc_unit.ml] in the driver). To resolve the package-qualified path
   references those produce ([{!/pkg/...}]), we reconstruct the same named roots
   for the whole switch: packages are the top-level dirs under [odoc/], libraries
   their immediate subdirectories. (Name lookups for ordinary dotted references
   still go through the flat [-I] set; the roots only add path references.) *)
let scan sw =
  let odoc = Switch.odoc_dir sw in
  let files = all_files odoc in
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
  let directories = Hashtbl.fold (fun _ d acc -> d :: acc) dirs [] in
  let page_roots = subdirs odoc in
  let lib_roots = List.concat_map (fun (_pkg, dir) -> subdirs dir) page_roots in
  { odoc; directories; odocl; page_roots; lib_roots }

(* {1 Stage 2: resolve the reference} *)

(* Resolve references as if these modules were open, mirroring the compiler's
   (and the driver's link-time) default environment, so a bare [List] reaches
   [Stdlib.List]. If a module isn't documented in the switch, [open_units]
   simply skips it. *)
let default_open = [ "Stdlib" ]

let resolve_to_id { odoc; directories; page_roots; lib_roots; _ } ref_str =
  let dir = Odoc_odoc.Fs.Directory.of_string in
  let directories = List.map (fun d -> dir (Fpath.to_string d)) directories in
  let named = List.map (fun (n, d) -> (n, dir (Fpath.to_string d))) in
  let roots =
    Some
      {
        Odoc_odoc.Resolver.page_roots = named page_roots;
        lib_roots = named lib_roots;
        current_lib = None;
        current_package = None;
        (* No "current" unit: [show] resolves a reference from nowhere, so
           relative/current-package path references don't apply. current_dir is
           required but only feeds the include set and the (here unused)
           hierarchy, so the odoc root is a harmless value. *)
        current_dir = dir (Fpath.to_string odoc);
      }
  in
  let resolver =
    Odoc_odoc.Resolver.create ~important_digests:false ~directories
      ~open_modules:default_open ~roots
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

(* The root identifier of a loaded file: a unit's own module id, or a page's id.
   (Implementations and assets carry no doc comment we render.) *)
let content_root : Odoc_odoc.Odoc_file.content -> Id.t option = function
  | Unit_content cu -> Some (cu.id :> Id.t)
  | Page_content p -> Some (p.name :> Id.t)
  | Impl_content _ | Asset_content _ -> None

(* A file owns [target] when its root identifier is a suffix of [target]'s key.
   Identifier keys are dotted from the leaf up to the root container page (the
   package), e.g. [t_result.r_Stdlib.p_stdlib.p_ocamlfind], so this both
   confirms the right file and disambiguates a name that occurs in more than one
   package — we must load the very file the reference resolved into, not just
   any file of the same name. *)
let owns target content =
  match content_root content with
  | None -> false
  | Some root ->
      let tk = target.Id.ikey and uk = root.Id.ikey in
      let lt = String.length tk and lu = String.length uk in
      lt >= lu && String.sub tk (lt - lu) lu = uk

(* The odocl-index key (capitalised file basename) of the file owning [id]: a
   unit lives in [<RootModule>.odocl]; a doc page in [page-<name>.odocl]. *)
let index_key ~is_page id =
  match Id.fullname id with
  | [] -> None
  | root :: _ ->
      if is_page then
        match List.rev (Id.fullname id) with
        | leaf :: _ -> Some (String.capitalize_ascii ("page-" ^ leaf))
        | [] -> None
      else Some (String.capitalize_ascii root)

let load_content path =
  match Odoc_odoc.Odoc_file.load path with
  | Ok { content; _ } -> Some content
  | Error (`Msg _) -> None

let load_owning odocl ref_str ~is_page id =
  match index_key ~is_page id with
  | None -> Error (`Msg "could not determine the root of the reference")
  | Some key -> (
      match Hashtbl.find_all odocl key with
      | [] ->
          Error
            (`Msg
               (Printf.sprintf
                  "reference %S resolved, but no linked documentation for it \
                   was found in the switch"
                  ref_str))
      | candidates -> (
          (* Prefer the file that actually owns the identifier; fall back to the
             first loadable candidate if the keying scheme ever changes. *)
          let rec pick fallback = function
            | [] -> fallback
            | path :: rest -> (
                match load_content path with
                | Some c when owns id c -> Some c
                | Some c -> pick (Option.value fallback ~default:c |> Option.some) rest
                | None -> pick fallback rest)
          in
          match pick None candidates with
          | Some c -> Ok c
          | None ->
              Error
                (`Msg
                   (Printf.sprintf "could not load linked documentation for %s"
                      ref_str))))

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

(* Render a document to its tree of Markdown pages, then return the content of
   the page whose path is [target]. A compilation unit becomes its own page plus
   a child page per nested module/class, so this picks out the referenced
   module's full page (not just its top-comment); a doc page becomes a single
   page. *)
let render_document doc target =
  let pages = Odoc_markdown.Generator.render ~config doc in
  let same a b = Url.Path.to_list a = Url.Path.to_list b in
  let rec find pages =
    List.find_map
      (fun (p : Odoc_document.Renderer.page) ->
        if same p.path target then Some p else find p.children)
      pages
  in
  Option.map render_page_content (find pages)

let render_module_page cu target =
  render_document
    (Odoc_document.Renderer.document_of_compilation_unit
       ~syntax:Odoc_document.Renderer.OCaml cu)
    target

let render_doc_page page target =
  render_document
    (Odoc_document.Renderer.document_of_page ~syntax:Odoc_document.Renderer.OCaml
       page)
    target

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
  let scan = scan sw in
  Result.bind (with_suppressed_stderr (fun () -> resolve_to_id scan ref_str))
  @@ fun id ->
  let url = Url.from_identifier ~stop_before:false id in
  let target = url.Url.Anchor.page in
  let is_page =
    match url.Url.Anchor.kind with `Page | `LeafPage -> true | _ -> false
  in
  Result.bind (load_owning scan.odocl ref_str ~is_page id) @@ fun content ->
  match content with
  | Page_content page -> (
      (* A documentation (mld) page: render the whole page. *)
      match render_doc_page page target with
      | Some s -> Ok s
      | None -> Error (`Msg (Printf.sprintf "could not render page %s" ref_str)))
  | Unit_content cu -> (
      (* An identifier whose URL has no anchor is its own page (a module, module
         type, class or the unit itself): render that whole page. Anything with
         an anchor is an item living inside a page (a value, type, exception, …):
         show just its doc comment. *)
      match url.Url.Anchor.anchor with
      | "" -> (
          match render_module_page cu target with
          | Some s -> Ok s
          | None -> docstring_of ref_str id cu)
      | _ -> docstring_of ref_str id cu)
  | Impl_content _ | Asset_content _ ->
      Error
        (`Msg (Printf.sprintf "%s does not refer to documentation" ref_str))
