(* Opam-mode driver

   - Must be run package-by-package, like the voodoo driver
   - Documents packages installed in the current opam switch, using opam's
     .changes file to determine which files belong to each package
*)

open Odoc_driver_lib

type action_mode = CompileOnly | LinkAndGen | All

(* Output always uses the flat layout, with each package's docs directly
   under <package>/ as in the default odoc_driver. *)
let flat = true

let run package_name actions odoc_dir odocl_dir
    { Common_args.verbose; html_dir; nb_workers; odoc_bin; odoc_md_bin; _ } =
  Option.iter (fun odoc_bin -> Odoc.odoc := Bos.Cmd.v odoc_bin) odoc_bin;
  Option.iter
    (fun odoc_md_bin -> Odoc.odoc_md := Bos.Cmd.v odoc_md_bin)
    odoc_md_bin;
  let switch_odoc_dir = Fpath.(v (Opam.prefix ()) / "odoc") in
  let odoc_dir = Option.value odoc_dir ~default:switch_odoc_dir in
  let odocl_dir = Option.value odocl_dir ~default:odoc_dir in
  let html_dir = Option.value html_dir ~default:switch_odoc_dir in
  let index_dir = Fpath.v "_index" in
  let mld_dir = Fpath.v "_mld" in
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  if verbose then Logs.set_level (Some Logs.Debug);
  Logs.set_reporter (Logs_fmt.reporter ());
  Stats.init_nprocs nb_workers;
  let () = Worker_pool.start_workers env sw nb_workers in

  let all, extra_paths, actions, generate_json, occurrence_file, odocl_dirs =
    let pkg =
      let pkg_opt = Voodoo.find_opam_pkg package_name in
      match pkg_opt with Some pkg -> pkg | None -> exit 1
    in
    let all = Voodoo.of_voodoo ~flat pkg in
    let odocl_dirs =
      List.map
        (fun l -> Fpath.(odocl_dir // Odoc_unit.lib_dir all l))
        all.libraries
    in
    let occurrence_file =
      Fpath.(odocl_dir // Voodoo.occurrence_file_of_pkg ~flat pkg)
    in
    let extra_paths = Voodoo.extra_paths ~flat odoc_dir in
    (all, extra_paths, actions, true, occurrence_file, odocl_dirs)
  in

  let all = Packages.remap_virtual [ all ] in

  let partial =
    match all with
    | [ p ] ->
        let output_path = Fpath.(odoc_dir // p.pkg_dir) in
        Some output_path
    | _ -> failwith "Error, expecting singleton library in opam mode"
  in
  let units =
    let dirs = { Odoc_unit.odoc_dir; odocl_dir; index_dir; mld_dir } in
    Odoc_units_of.packages ~dirs ~indices_style:Voodoo ~extra_paths ~remap:false
      all
  in
  Compile.init_stats units;
  let compiled =
    match actions with
    | LinkAndGen -> units
    | CompileOnly | All -> Compile.compile ?partial ~partial_dir:odoc_dir units
  in
  let () = Voodoo.write_lib_markers odoc_dir all in
  let () =
    match actions with
    | CompileOnly -> ()
    | LinkAndGen | All ->
        let linked =
          Compile.link ~warnings_tags:[ package_name ] ~custom_layout:false
            compiled
        in
        let () =
          Odoc.count_occurrences ~input:odocl_dirs ~output:occurrence_file
        in
        let () =
          Compile.html_generate ~occurrence_file ~remaps:[] ~generate_json
            ~simplified_search_output:true ~search_dbs:[ `js; `marshal ]
            html_dir linked
        in
        let _ = Odoc.support_files html_dir in
        ()
  in

  List.iter
    (fun { Cmd_outputs.log_dest; prefix; run } ->
      match log_dest with
      | `Link ->
          [ run.Run.output; run.Run.errors ]
          |> List.iter @@ fun content ->
             if String.length content = 0 then ()
             else
               let lines = String.split_on_char '\n' content in
               List.iter (fun l -> Format.printf "%s: %s\n" prefix l) lines
      | _ -> ())
    !Cmd_outputs.outputs

open Cmdliner

let run package_name actions = run package_name actions

let package_name =
  let doc = "Name of package to process" in
  Arg.(value & pos 0 string "" & info [] ~doc ~docv:"PACKAGE")

let action_conv =
  Arg.enum
    [
      ("compile-only", CompileOnly); ("link-and-gen", LinkAndGen); ("all", All);
    ]

let actions =
  let doc =
    "Actions to perform. Valid values are 'compile-only', 'link-and-gen' and \
     'all'."
  in
  Arg.(value & opt action_conv All & info [ "actions" ] ~doc)

let switch_odoc_dir_doc = "the odoc directory of the current opam switch"

let odoc_dir =
  let doc =
    Printf.sprintf
      "Directory in which the intermediate odoc files go (default: %s)"
      switch_odoc_dir_doc
  in
  Arg.(
    value & opt (some Common_args.fpath_arg) None & info [ "odoc-dir" ] ~doc)

let odocl_dir =
  let doc =
    "Directory in which the intermediate odocl files go (default: the value \
     of --odoc-dir)"
  in
  Arg.(
    value & opt (some Common_args.fpath_arg) None & info [ "odocl-dir" ] ~doc)

let cmd =
  let doc =
    "Generate documentation for a single package installed in the current \
     opam switch, using opam's .changes file to determine which files belong \
     to the package. Designed to be run package-by-package, with the \
     intermediate files of a package's dependencies available in the \
     directory given by --odoc-dir."
  in
  let info = Cmd.info "odoc_driver_opam" ~doc in
  let common =
    Common_args.term
      ~html_dir_doc:
        (Printf.sprintf
           "Directory in which the generated HTML files go (default: %s)"
           switch_odoc_dir_doc)
      ()
  in
  Cmd.v info
    Term.(
      const run $ package_name $ actions $ odoc_dir $ odocl_dir $ common)

let _ = exit (Cmd.eval cmd)
