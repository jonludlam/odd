(* Print the documentation of an item named by an odoc reference, as Markdown.

   The resolution and loading is {!Refs}; this module is the rendering on top:
   given the located item (or the whole module/page), turn it into Markdown via
   odoc's document model and the markdown backend. *)

module Url = Odoc_document.Url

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

(* A module's own declaration is frequently undocumented, the prose living in
   the top-comment of its signature instead (the [(** ... *)] just inside
   [sig]). Prefer the attached doc, fall back to that top-comment. *)
let doc_of : Refs.located -> Odoc_model.Comment.docs = function
  | Lmodule (doc, sg) ->
      if doc.elements <> [] then doc
      else (
        match sg with Some sg -> sg.Refs.Lang.Signature.doc | None -> doc)
  | Lclass (doc, _) | Ltype (doc, _) | Lleaf doc -> doc

(* The leaf-item fallback: just the doc comment. *)
let docstring_of ref_str id cu =
  match Option.map doc_of (Refs.find id cu) with
  | None | Some { elements = []; _ } ->
      Error (`Msg (Printf.sprintf "no documentation found for %s" ref_str))
  | Some docs -> Ok (render_docs docs)

(* The package and library an item lives in, from its URL path. odoc lays the
   path out as <pkg>/<lib>/<Module>/...; the package is the first component and
   the library is the page directly before the first module component (a doc
   page has no module component, hence no library). *)
let provenance url =
  let comps = Url.Path.to_list url.Url.Anchor.page in
  let is_code = function
    | `Module | `ModuleType | `Parameter _ | `Class | `ClassType -> true
    | _ -> false
  in
  match comps with
  | [] -> None
  | (_, pkg) :: rest ->
      let rec lib_before prev = function
        | (k, _) :: _ when is_code k -> prev
        | (_, n) :: tl -> lib_before (Some n) tl
        | [] -> None
      in
      Some (pkg, lib_before None rest)

(* A one-line header naming the item and where it comes from, prepended to every
   rendering — e.g. [**Stdlib.List.map** — *stdlib (ocaml-compiler)*]. *)
let header id url =
  let name = String.concat "." (Refs.Id.fullname id) in
  match provenance url with
  | Some (pkg, Some lib) when lib <> pkg ->
      Printf.sprintf "**%s** — *%s (%s)*\n\n" name lib pkg
  | Some (pkg, _) -> Printf.sprintf "**%s** — *%s*\n\n" name pkg
  | None -> Printf.sprintf "**%s**\n\n" name

let show sw ref_str =
  let scan = Refs.scan sw in
  Result.bind (Refs.resolve_to_id scan ref_str) @@ fun id ->
  let url = Url.from_identifier ~stop_before:false id in
  let target = url.Url.Anchor.page in
  Result.bind (Refs.owning_content scan ~ref_str id) @@ fun content ->
  let body =
    match content with
    | Page_content page -> (
        (* A documentation (mld) page: render the whole page. *)
        match render_doc_page page target with
        | Some s -> Ok s
        | None ->
            Error (`Msg (Printf.sprintf "could not render page %s" ref_str)))
    | Unit_content cu -> (
        (* An identifier whose URL has no anchor is its own page (a module,
           module type, class or the unit itself): render that whole page.
           Anything with an anchor is an item living inside a page (a value,
           type, exception, …): show just its doc comment. *)
        match url.Url.Anchor.anchor with
        | "" -> (
            match render_module_page cu target with
            | Some s -> Ok s
            | None -> docstring_of ref_str id cu)
        | _ -> docstring_of ref_str id cu)
    | Impl_content _ | Asset_content _ ->
        Error (`Msg (Printf.sprintf "%s does not refer to documentation" ref_str))
  in
  Result.map (fun body -> header id url ^ body) body
