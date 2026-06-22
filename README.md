# odoc-switchdocs

Keep an opam switch's HTML documentation continuously up to date.

`switchdocs` wires opam's `post-install-commands`, `post-remove-commands`
and `post-session-commands` hooks to `odoc_driver_opam` so that after every
successful `opam install` / `opam upgrade` / `opam remove`, the docs for
exactly the packages that changed are regenerated, in dependency order.
Docs are written to `$OPAM_SWITCH_PREFIX/odoc/<package>/`, with a landing
page at `$OPAM_SWITCH_PREFIX/odoc/index.html`. (This is switchdocs' own tree,
kept separate from opam's `$OPAM_SWITCH_PREFIX/doc`, where packages install
their own documentation.)

See [DESIGN.md](DESIGN.md) for the full design.

## Setup

```
$ switchdocs setup          # show the opam configuration to be added
$ switchdocs setup --apply  # add it to ~/.opam/config via `opam option`
```

`odoc_driver_opam` must be installed in each switch you want documented
(it links against the switch's odoc).

## Commands

- `switchdocs record {install|remove} NAME VERSION` — hook recorder; appends
  to the pending set. Always exits 0 (a recording failure must never fail an
  opam action).
- `switchdocs sync` — session worker; processes the pending set: deletes
  docs of removed packages, rebuilds stale ones in dependency order, updates
  the landing page. Always exits 0; details go to
  `$OPAM_SWITCH_PREFIX/var/cache/switchdocs/log`.
- `switchdocs rebuild [--all | PKG...]` — mark packages stale and sync.
  Exits non-zero on failure (user-facing, unlike the hook commands).
- `switchdocs order [PKG...]` — print the dependency order that sync would
  use (debugging aid).
- `switchdocs search [--package PKG]... [-n N] QUERY` — search the generated
  documentation. Queries every package's `sherlodoc_db.marshal` together (a
  single query covers the whole switch), printing each match with its owning
  package. `--package` restricts to named packages.

## Development

```
$ opam install . --deps-only --with-test
$ dune build
$ dune runtest
```
