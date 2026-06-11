(** Dependency ordering of installed packages, computed from opam's
    installed-package metadata ([<prefix>/.opam-switch/packages/]).

    Dependencies marked [{post}] are excluded (they may legitimately be circular
    and do not constrain build order); [depopts:] are included (an installed
    optional dependency influenced the build, hence the docs). Formulas are
    over-approximated: every package name mentioned counts, intersected with the
    installed set. *)

val order : ?warn:(string -> unit) -> Switch.t -> string list -> string list
(** [order sw names] is [names] (restricted to installed packages, deduplicated)
    in dependency order: every package appears after its dependencies.
    Deterministic, with an alphabetical tie-break. Dependency cycles (which
    should not occur with [{post}] excluded) are reported via [?warn] and broken
    arbitrarily. *)
