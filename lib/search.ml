type result = {
  kind : string;
  name : string;
  rhs : string option;
  pkg : string;
  lib : string option;
  url : string;
}

(* sherlodoc stores names and signatures HTML-escaped; decode the handful of
   entities it actually emits, for plain-text display. *)
let unescape s =
  let entities =
    [
      ("&amp;", '&');
      ("&lt;", '<');
      ("&gt;", '>');
      ("&quot;", '"');
      ("&#x27;", '\'');
      ("&#45;", '-');
    ]
  in
  let n = String.length s in
  if not (String.contains s '&') then s
  else begin
    let b = Buffer.create n in
    let i = ref 0 in
    while !i < n do
      match
        List.find_opt
          (fun (e, _) ->
            let le = String.length e in
            !i + le <= n && String.sub s !i le = e)
          entities
      with
      | Some (e, c) ->
          Buffer.add_char b c;
          i := !i + String.length e
      | None ->
          Buffer.add_char b s.[!i];
          incr i
    done;
    Buffer.contents b
  end

let string_of_kind : Db.Entry.Kind.t -> string = function
  | Doc -> "doc"
  | Page -> "page"
  | Impl -> "source"
  | Module -> "mod"
  | Module_type -> "sig"
  | Class -> "class"
  | Class_type -> "class"
  | Method -> "meth"
  | Val _ -> "val"
  | Type_decl _ -> "type"
  | Type_extension -> "type"
  | Extension_constructor _ -> "cons"
  | Exception _ -> "exn"
  | Constructor _ -> "cons"
  | Field _ -> "field"

(* The driver writes HTML at <pkg>/<lib>/<Module>/..., so the library is the
   second path component of the entry's url — but only for code entries; doc and
   standalone pages live directly under the package, not in a library. *)
let library_of_url url =
  match String.split_on_char '/' url with
  | _pkg :: lib :: _ :: _ -> Some lib
  | _ -> None

let result_of_entry (e : Db.Entry.t) =
  {
    kind = string_of_kind e.kind;
    name = unescape e.name;
    rhs = Option.map unescape e.rhs;
    pkg = e.pkg.Db.Entry.Package.name;
    lib =
      (match e.kind with
      | Db.Entry.Kind.Doc | Page -> None
      | _ -> library_of_url e.url);
    url = e.url;
  }

(* The per-package marshal databases under <prefix>/odoc/, as (package, file). *)
let marshal_dbs sw =
  let odoc = Switch.odoc_dir sw in
  match Bos.OS.Dir.contents odoc with
  | Error _ -> []
  | Ok entries ->
      List.filter_map
        (fun d ->
          let f = Fpath.(d / "sherlodoc_db.marshal") in
          match Bos.OS.File.exists f with
          | Ok true -> Some (Fpath.basename d, f)
          | _ -> None)
        entries

let search ?(warn = fun _ -> ()) ?(limit = 25) ?(packages = []) sw query =
  let dbs = marshal_dbs sw in
  let dbs =
    match packages with
    | [] -> dbs
    | pkgs -> List.filter (fun (p, _) -> List.mem p pkgs) dbs
  in
  let module Storage = (val Db_store.storage_module `marshal) in
  let shards =
    List.concat_map
      (fun (p, f) ->
        try Storage.load (Fpath.to_string f)
        with exn ->
          warn
            (Printf.sprintf "skipping search database for %s: %s" p
               (Printexc.to_string exn));
          [])
      dbs
  in
  match shards with
  | [] -> []
  | _ :: _ ->
      Query.Blocking.search ~shards { Query.query; packages = []; limit }
      |> List.map result_of_entry

let pp ppf { kind; name; rhs; pkg; lib; url = _ } =
  let rhs = match rhs with None -> "" | Some r -> r in
  (* Show the library before the package, unless it adds nothing (a library
     named after its package, or an entry with no library such as a page). *)
  let lib = match lib with Some l when l <> pkg -> l ^ " " | _ -> "" in
  Format.fprintf ppf "%-6s %s%s  %s(%s)" kind name rhs lib pkg
