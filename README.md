# odoc-switchdocs

Keep an opam switch's HTML documentation continuously up to date.

`switchdocs` wires opam's `post-install-commands`, `post-remove-commands`
and `post-session-commands` hooks so that after every successful
`opam install` / `opam upgrade` / `opam remove`, the docs for exactly the
packages that changed are regenerated, in dependency order, by
`odoc_driver_opam`. The per-package hooks are plain coreutils (a `touch` to
mark a package stale, an `rm -rf` to drop a removed one's docs), so they keep
working even when switchdocs itself isn't installed in the switch; only the
once-per-session worker needs the binary.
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

- `switchdocs sync` — session worker (the post-session hook); rebuilds every
  package marked stale, in dependency order, and regenerates the landing page.
  Always exits 0; details go to
  `$OPAM_SWITCH_PREFIX/var/cache/switchdocs/log`.
- `switchdocs rebuild [--all | PKG...]` — mark packages stale and sync.
  Exits non-zero on failure (user-facing, unlike the hook commands).
- `switchdocs order [PKG...]` — print the dependency order that sync would
  use (debugging aid).
- `switchdocs search [--package PKG]... [-n N] QUERY` — search the generated
  documentation. Queries every package's `sherlodoc_db.marshal` together (a
  single query covers the whole switch), printing each match with its owning
  library and package. `--package` restricts to named packages.
- `switchdocs show REFERENCE` — print an item's documentation as Markdown,
  under a header naming the item and the library/package it comes from,
  resolving an odoc reference against the whole switch. `Stdlib` is open, so
  bare names work (`List`, `print_endline`); references may also be qualified
  (`Astring.String`) or package-qualified (`/stdlib/Stdlib.List.map`). When a
  reference is ambiguous (e.g. a bare `index`, a page in every package), it
  lists the package-qualified alternatives instead of picking one.
- `switchdocs complete PARTIAL` — list the references `PARTIAL` could be
  completed to, one per line: members of what it names so far (`List.m` →
  `List.map`, …; kind tags filter, e.g. `module-List.type-` → `module-List.type-t`),
  package/library names for a leading `/` (`/o` → `/odoc`, `/odoc.model`, …), or
  the units under a `/pkg/` path. The engine for shell completion.

## Shell completion (zsh)

A zsh completion is shipped in `completions/zsh/_switchdocs`. It completes the
subcommands and, for `show` and `complete`, the reference argument — by calling
`switchdocs complete`, so completion always matches the command's own resolver
(`Stdlib` open, package-qualified `/pkg/...` paths, kind tags like `type-`,
section labels, …). Type `.` or `/` and press TAB again to drill in.

`opam install` puts it under the package's share dir. That directory isn't on
zsh's `$fpath` by default, so add it (before `compinit`) in `~/.zshrc`:

```zsh
fpath=("$(opam var odoc-switchdocs:share)/zsh" $fpath)
autoload -U compinit && compinit
```

(Or point `$fpath` at `completions/zsh` in a source checkout.)

## Development

```
$ opam install . --deps-only --with-test
$ dune build
$ dune runtest
```
