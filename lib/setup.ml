let quote s = Printf.sprintf "%S" s

let fields ~exe =
  let record verb =
    Printf.sprintf
      {|[%s "record" "%s" "--prefix" "%%{prefix}%%" "%%{name}%%" "%%{version}%%"] {error-code = 0}|}
      (quote exe) verb
  in
  [
    ("post-install-commands", record "install");
    ("post-remove-commands", record "remove");
    ( "post-session-commands",
      Printf.sprintf {|[%s "sync" "--prefix" "%%{prefix}%%"] {success}|}
        (quote exe) );
  ]

let opam_option_arg (field, value) = Printf.sprintf "%s+=%s" field value

let print ~exe =
  List.iter
    (fun fv -> Printf.printf "opam option --global '%s'\n" (opam_option_arg fv))
    (fields ~exe)

let already_set field exe =
  let cmd = Bos.Cmd.(v "opam" % "option" % "--global" % field) in
  match Bos.OS.Cmd.(run_out ~err:err_null cmd |> to_string ~trim:true) with
  | Ok current -> Astring.String.is_infix ~affix:exe current
  | Error _ -> false

let apply ~exe =
  List.fold_left
    (fun acc (field, value) ->
      Result.bind acc @@ fun () ->
      if already_set field exe then (
        Printf.printf "%s already configured; skipping\n" field;
        Ok ())
      else
        let cmd =
          Bos.Cmd.(
            v "opam" % "option" % "--global" % opam_option_arg (field, value))
        in
        match Bos.OS.Cmd.run cmd with
        | Ok () ->
            Printf.printf "added to %s\n" field;
            Ok ()
        | Error (`Msg m) ->
            Error (`Msg (Printf.sprintf "failed to set %s: %s" field m)))
    (Ok ()) (fields ~exe)
