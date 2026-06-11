module SS = Set.Make (String)

let mentions_post (cond : OpamTypes.condition) =
  OpamFormula.fold_left
    (fun acc (fc : OpamTypes.filter OpamTypes.filter_or_constraint) ->
      acc
      ||
      match fc with
      | Filter f ->
          List.exists
            (fun v -> OpamVariable.Full.to_string v = "post")
            (OpamFilter.variables f)
      | Constraint _ -> false)
    false cond

let names_of_formula (ff : OpamTypes.filtered_formula) =
  OpamFormula.fold_left
    (fun acc (name, cond) ->
      if mentions_post cond then acc
      else SS.add (OpamPackage.Name.to_string name) acc)
    SS.empty ff

let direct_deps sw ~name ~version =
  let path = Fpath.(Switch.packages_dir sw / (name ^ "." ^ version) / "opam") in
  match
    OpamFile.OPAM.read (OpamFile.make (OpamFilename.raw (Fpath.to_string path)))
  with
  | exception _ -> SS.empty
  | opam ->
      SS.union
        (names_of_formula (OpamFile.OPAM.depends opam))
        (names_of_formula (OpamFile.OPAM.depopts opam))

let order ?(warn = fun _ -> ()) sw names =
  let installed = Switch.installed sw in
  let version_of n =
    List.find_map
      (fun (n', v) -> if String.equal n n' then Some v else None)
      installed
  in
  let targets = SS.filter (fun n -> version_of n <> None) (SS.of_list names) in
  let state = Hashtbl.create 16 in
  let out = ref [] in
  let rec visit n =
    match Hashtbl.find_opt state n with
    | Some `Done -> ()
    | Some `Visiting ->
        warn (Printf.sprintf "dependency cycle through %s; breaking it" n)
    | None ->
        Hashtbl.replace state n `Visiting;
        let version = Option.get (version_of n) in
        SS.iter visit (SS.inter (direct_deps sw ~name:n ~version) targets);
        Hashtbl.replace state n `Done;
        out := n :: !out
  in
  (* SS.iter is in increasing element order, so the result is
     deterministic. *)
  SS.iter visit targets;
  List.rev !out
