let has_docs sw name =
  Bos.OS.File.exists Fpath.(Switch.odoc_dir sw / name / "index.html")
  |> Result.value ~default:false

let page entries =
  let li (name, version) =
    Printf.sprintf
      {|      <li><a href="%s/index.html">%s</a> <span class="version">%s</span></li>|}
      name name version
  in
  Printf.sprintf
    {|<!DOCTYPE html>
<html lang="en">
  <head>
    <meta charset="utf-8"/>
    <title>Switch documentation</title>
    <style>
      body { font-family: system-ui, sans-serif; max-width: 40rem;
             margin: 2rem auto; padding: 0 1rem; }
      li { margin: 0.2rem 0; }
      .version { color: #888; font-size: 0.85em; }
    </style>
  </head>
  <body>
    <h1>Switch documentation</h1>
    <ul>
%s
    </ul>
  </body>
</html>
|}
    (String.concat "\n" (List.map li entries))

let write sw =
  let entries =
    List.filter (fun (name, _) -> has_docs sw name) (Switch.installed sw)
  in
  let content = page entries in
  let file = Fpath.(Switch.odoc_dir sw / "index.html") in
  (* [sync] regenerates the page every session (so removals are reflected even
     when nothing was rebuilt), so skip the write when nothing changed. *)
  match Bos.OS.File.read file with
  | Ok current when current = content -> Ok ()
  | _ ->
      Result.bind (Bos.OS.Dir.create ~path:true (Switch.odoc_dir sw))
      @@ fun (_ : bool) -> Bos.OS.File.write file content
