(** The switch-wide landing page, [<prefix>/odoc/index.html]: a list of every
    installed package that has documentation. The per-package pages are the
    driver's job; this one page is ours. *)

val write : Switch.t -> (unit, [ `Msg of string ]) result
