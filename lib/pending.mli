(** The pending file: the set of packages whose documentation is out of date.
    Appended to by the hook recorder, consumed by sync.

    Line order carries no meaning — ordering is recomputed from package metadata
    at sync time (see {!Deps}). *)

type verb = Install | Remove
type entry = { verb : verb; name : string; version : string }

val verb_of_string : string -> verb option

val record :
  Switch.t ->
  verb ->
  name:string ->
  version:string ->
  (unit, [ `Msg of string ]) result
(** Append one entry with a single [O_APPEND] write, so concurrent recorders
    (opam runs package actions in parallel) cannot interleave within a line.
    Creates the state directory if needed. *)

val read : Switch.t -> entry list
(** All well-formed entries; malformed lines are ignored. *)

val remove_packages :
  Switch.t -> string list -> (unit, [ `Msg of string ]) result
(** Drop every entry for the given package names, atomically
    (rewrite-and-rename). Safe against concurrent recorders only because sync
    runs under opam's switch lock. *)
