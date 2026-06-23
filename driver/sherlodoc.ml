open Bos
open Cmd_outputs

let sherlodoc = Cmd.v "sherlodoc"

(* All paths relative to the html output dir *)

(* Per-package sherlodoc db for javascript search*)
let db_js_file pkg_dir = Fpath.(pkg_dir / "sherlodoc_db.js")

(* Per-package sherlodoc marshal file for server-side search *)
let db_marshal_file pkg_dir = Fpath.(pkg_dir / "sherlodoc_db.marshal")

(* Global static sherlodoc support file for javascript search *)
let js_file = Fpath.v "sherlodoc.js"

let index ?(ignore_output = false) ~format ~inputs ~dst ?favored_prefixes ?pkg ()
    =
  let desc = Printf.sprintf "Sherlodoc indexing at %s" (Fpath.to_string dst) in
  let format =
    Cmd.(v "--format" % match format with `marshal -> "marshal" | `js -> "js")
  in
  let favored_prefixes =
    match favored_prefixes with
    | None -> Cmd.empty
    | Some favored_prefixes ->
        Cmd.(v "--favoured_prefixes" % String.concat "," favored_prefixes)
  in
  let log =
    if ignore_output then None else Some (`Sherlodoc, Fpath.to_string dst)
  in
  let run extra_args =
    let cmd =
      Cmd.(
        sherlodoc % "index" %% format %% favored_prefixes %% extra_args % "-o"
        % p dst)
    in
    ignore @@ submit_ignore_failures log desc cmd (Some dst)
  in
  match pkg with
  | None -> run Cmd.(inputs |> List.map p |> of_list)
  | Some name ->
      (* sherlodoc records the owning package from tab-separated lines
         ([name<TAB>file]) read via [--file-list]; positional ODOCL_FILE
         arguments are validated as plain paths and cannot carry it. Without a
         package, entries carry none and cross-package search can neither
         attribute nor filter results. *)
      Bos.OS.File.with_tmp_oc "sherlodoc-filelist-%s.txt"
        (fun file_list oc () ->
          List.iter
            (fun i -> Printf.fprintf oc "%s\t%s\n" name (Cmd.p i))
            inputs;
          flush oc;
          run Cmd.(v "--file-list" % p file_list))
        ()
      |> function
      | Ok () -> ()
      | Error (`Msg m) ->
          Logs.err (fun f -> f "Sherlodoc indexing at %a: %s" Fpath.pp dst m)

let js dst =
  let cmd = Cmd.(sherlodoc % "js" % p dst) in
  let desc = Printf.sprintf "Sherlodoc js at %s" (Fpath.to_string dst) in
  let _lines =
    submit_ignore_failures
      (Some (`Sherlodoc, Fpath.to_string dst))
      desc cmd (Some dst)
  in
  ()
