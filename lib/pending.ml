type verb = Install | Remove
type entry = { verb : verb; name : string; version : string }

let verb_of_string = function
  | "install" -> Some Install
  | "remove" -> Some Remove
  | _ -> None

let verb_to_string = function Install -> "install" | Remove -> "remove"

let record sw verb ~name ~version =
  Result.bind (Bos.OS.Dir.create ~path:true (Switch.state_dir sw))
  @@ fun (_ : bool) ->
  let line = Printf.sprintf "%s %s %s\n" (verb_to_string verb) name version in
  match
    Unix.openfile
      (Fpath.to_string (Switch.pending_file sw))
      [ O_WRONLY; O_APPEND; O_CREAT ]
      0o644
  with
  | exception Unix.Unix_error (e, _, _) -> Error (`Msg (Unix.error_message e))
  | fd ->
      Fun.protect
        ~finally:(fun () -> Unix.close fd)
        (fun () ->
          let len = String.length line in
          if Unix.write_substring fd line 0 len = len then Ok ()
          else Error (`Msg "short write to pending file"))

let parse_line l =
  match String.split_on_char ' ' (String.trim l) with
  | [ verb; name; version ] -> (
      match verb_of_string verb with
      | Some verb when name <> "" && version <> "" ->
          Some { verb; name; version }
      | _ -> None)
  | _ -> None

let read sw =
  let file = Switch.pending_file sw in
  match Bos.OS.File.read_lines file with
  | Error _ -> []
  | Ok lines -> List.filter_map parse_line lines

let remove_packages sw names =
  let kept = List.filter (fun e -> not (List.mem e.name names)) (read sw) in
  let file = Switch.pending_file sw in
  if kept = [] then Bos.OS.File.delete file
  else
    let tmp = Fpath.(Switch.state_dir sw / "pending.tmp") in
    let content =
      String.concat ""
        (List.map
           (fun e ->
             Printf.sprintf "%s %s %s\n" (verb_to_string e.verb) e.name
               e.version)
           kept)
    in
    Result.bind (Bos.OS.File.write tmp content) @@ fun () ->
    match Unix.rename (Fpath.to_string tmp) (Fpath.to_string file) with
    | () -> Ok ()
    | exception Unix.Unix_error (e, _, _) -> Error (`Msg (Unix.error_message e))
