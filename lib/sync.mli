(** The session worker: process the pending set once. *)

type outcome = {
  built : string list;
  failed : string list;
  removed : string list;
}

val log : Switch.t -> string -> unit
(** Append a timestamped line to the switch's switchdocs log. Best-effort; never
    raises. *)

val sync : ?driver:Bos.Cmd.t -> Switch.t -> (outcome, [ `Msg of string ]) result
(** Process the pending set: delete the docs of removed packages, rebuild stale
    ones in dependency order (each erased then rebuilt via the driver, default
    [odoc_driver_opam]), update the landing page. Entries are dropped from the
    pending file per package on success, so failures are retried by the next
    session. Runs under a lock file; driver output goes to the log. *)

val summary : outcome -> string
(** One line, e.g. ["2 built, 0 failed, 1 removed"]. *)
