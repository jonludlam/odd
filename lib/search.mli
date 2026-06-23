(** Search across the switch's per-package sherlodoc databases.

    The driver writes a [sherlodoc_db.marshal] into each
    [<prefix>/odoc/<pkg>/]. This module loads them all and queries them as a
    single corpus — sherlodoc searches a list of databases and unions the
    results — so one query covers every documented package in the switch.

    A database that fails to load (for instance one written by an incompatible
    sherlodoc version, since the marshal format is version-specific) is skipped
    via [?warn] rather than aborting the whole search. *)

type result = {
  kind : string;  (** ["val"], ["type"], ["mod"], … *)
  name : string;
  rhs : string option;  (** type signature / right-hand side, if any *)
  pkg : string;  (** package the entry belongs to *)
  lib : string option;  (** library the entry belongs to, for code entries *)
  url : string;  (** location of the entry within the package's docs *)
}

val search :
  ?warn:(string -> unit) ->
  ?limit:int ->
  ?packages:string list ->
  Switch.t ->
  string ->
  result list
(** [search sw query] queries every [sherlodoc_db.marshal] under the switch's
    odoc directory. [?packages] restricts the search to the named packages'
    databases (default: all installed). [?limit] caps the number of results
    (default 25). [?warn] reports databases that could not be loaded. *)

val pp : Format.formatter -> result -> unit
(** A one-line rendering of a result, ending with the owning package. *)
