# odoc-switchdocs — design

Keep per-switch HTML documentation continuously up to date by hooking into
opam's session lifecycle and rebuilding only the packages each session
actually changed, using `odoc_driver_voodoo` as the per-package generator.

## Goals

- After any successful `opam install` / `opam upgrade` / `opam remove`, the
  switch's HTML docs reflect the new state, with no manual step.
- Incremental: only packages (re)built or removed in the session are
  reprocessed.
- Per-switch: all state and output live under the switch prefix and vanish
  with `opam switch remove`.
- Fail-safe: a documentation failure never causes the opam invocation to
  fail.

## Non-goals

- Multi-universe handling (docs.ocaml.org's problem). A switch is a single
  coherent universe: exactly one version of each package, all built
  together. Every package is "blessed".
- Parallel doc building across packages (possible later; see Open
  questions).

## Components

### 1. opam hooks (configured in `~/.opam/config`, shipped via opamrc)

Three wrapper fields drive everything. The two per-package hooks are dumb
recorders that must be near-instant; all real work happens once per session.

```
post-install-commands: [
  [ "%{hooks}%/switchdocs" "record" "install" "%{name}%" "%{version}%" ]
    { error-code = 0 }
]
post-remove-commands: [
  [ "%{hooks}%/switchdocs" "record" "remove" "%{name}%" "%{version}%" ]
    { error-code = 0 }
]
post-session-commands: [
  [ "%{hooks}%/switchdocs" "sync" ] { success }
]
```

Why a per-package recorder instead of just reading `%{new}%`/`%{removed}%`
in the session hook: reinstallations at the same version (dependency
triggered a rebuild) are invisible to the session-level variables, but a
rebuild can change the `.cmti`s the docs are generated from. The
post-install hook fires for every install action including same-version
rebuilds.

`record` appends one line (`install pkg version` / `remove pkg version`)
to the pending file with a single `O_APPEND` write, and exits 0
unconditionally. Opam runs package actions in parallel, so appends from
independent packages interleave; single-write lines keep the file
uncorrupted. **Line order carries no meaning** — the file is a set (see
Ordering below).

`sync` does everything else, once, and also always exits 0: doc failures
are logged, never propagated, because opam aborts the invocation with a
configuration error if a session hook fails (`opamSolution.ml`, post-session
handling).

### 2. State and layout (all under `$OPAM_SWITCH_PREFIX`)

```
var/cache/switchdocs/
  pending                  # set of stale/removed packages, appended by `record`
  prep/universes/s/<pkg>/<ver>/...   # voodoo-prep-shaped input tree
  odoc/                    # shared odoc dir (--odoc-dir), incl. lib/pkg markers
  log                      # sync output, since hooks must stay quiet
doc/html/                  # final HTML (--html-dir), served directly
```

A single fixed universe name (`s`) keeps the prep tree in the shape
`Voodoo.find_pkg` expects (`prep/universes/<u>/<p>/<v>/`) while every
package is built `--blessed`, so output lands under `p/<pkg>/<version>/`.

### 3. The `sync` step

Runs once at session end, under opam's switch lock (post-session executes
inside the opam invocation), so no extra locking is needed against
concurrent opam sessions. Take a private lock file anyway to guard against
a manually-invoked `sync` racing a hook-invoked one.

1. **Read and dedupe the pending file** into `stale : (pkg, ver) set` and
   `removed : (pkg, ver) set`. A package appearing in both (upgrade =
   remove old + install new) is a removal of the old version and an
   install of the new.
2. **Erase removed packages**: delete their `prep/`, `odoc/p/<pkg>/<old-ver>`
   and `doc/html/p/<pkg>/<old-ver>` trees.
3. **Compute dependency order** over `stale` (see Ordering).
4. **For each stale package, in order**:
   a. **Prep**: populate `prep/universes/s/<pkg>/<ver>/` from the switch.
      The file list comes from opam's own record of what the package
      installed: `$OPAM_SWITCH_PREFIX/.opam-switch/install/<pkg>.changes`.
      Copy (or hardlink) the `lib/`, `doc/` and META files into the prep
      tree. This is a minimal reimplementation of `voodoo-prep`; we don't
      need its universe hashing or opam-repository handling.
   b. **Build**: run
      `odoc_driver_voodoo <pkg> --blessed --actions all
         --odoc-dir var/cache/switchdocs/odoc --html-dir doc/html`
      with cwd `var/cache/switchdocs/` (the driver resolves `prep/`
      relative to cwd). It discovers previously built dependencies by
      scanning `--odoc-dir` for the `.odoc_pkg_marker`/`.odoc_lib_marker`
      files it wrote on earlier runs — this is what makes incremental,
      package-at-a-time building work.
   c. On success, remove the package's lines from the pending file
      (rewrite-and-rename). On failure, leave them: the next session
      retries automatically.
5. **Regenerate the top-level index**: a landing page listing all packages
   with built docs (directory listing of `doc/html/p/`). The per-package
   pages and redirects are the driver's job; only this one page is ours.
6. Refresh odoc support files (CSS/JS) — `odoc_driver_voodoo` already does
   this per run.

Empty pending file ⇒ `sync` exits immediately, so sessions that change
nothing cost nothing.

### 4. Ordering

`odoc_driver_voodoo` must see a package's dependencies already compiled in
`--odoc-dir`, so stale packages are processed in dependency order. Two
facts make this tractable:

- **The stale set is closed under reverse dependencies.** If A's rebuild
  could affect B's docs, opam rebuilt B too (that is what triggers
  recompilation), so B was recorded by the post-install hook. We never
  need to add packages to the work list ourselves.
- **Order is computed at sync time, never trusted from the pending file.**
  Within one session append order happens to be topological (a dependency's
  install action — including its post-install hook — completes before any
  dependent's action starts), but the property does not survive
  retry-across-sessions: a leftover entry for B can precede a freshly
  appended entry for its dependency A.

The graph is built from opam's installed-package metadata:
`$OPAM_SWITCH_PREFIX/.opam-switch/packages/<pkg>.<ver>/opam` — the opam
file *as installed*, correct for pins and local packages. Parse with the
`opam-format` library (never by hand):

- collect every package name in `depends:` via `OpamFormula.fold_left`,
  ignoring version constraints and disjunction structure;
- **exclude** dependencies marked `{post}` — they are allowed to be
  circular and opam itself excludes them from build order;
- **include** `depopts:` — an installed optional dependency influenced the
  build, hence the docs;
- intersect the collected names with the installed set (the directory
  listing of `.opam-switch/packages/` is that set). Whichever disjunct or
  optional dep is installed is the one that was used. Spurious edges from
  installed `with-test`/`with-doc` deps only constrain order; they cannot
  make it wrong.

Topologically sort `stale` against this graph (edges to non-stale packages
are dropped — their docs are already current in `--odoc-dir`). A cycle
(shouldn't happen with `{post}` excluded) is logged and broken arbitrarily
rather than failing the run.

### 5. The `ocaml` package / stdlib

The compiler's own libraries (stdlib, compiler-libs, threads…) live under
`lib/ocaml`, not under a normal package dir, and everything depends on
them. Treat the compiler as a synthetic package prepped from
`lib/ocaml` and built first whenever it changes (which, per the closure
property, forces every package stale — correct, since a compiler switch
rebuild recompiles the world anyway).

## Tool shape

One OCaml executable, `switchdocs`, with subcommands:

- `switchdocs record {install|remove} <name> <version>` — the hook recorder.
- `switchdocs sync` — the session worker described above.
- `switchdocs rebuild [--all | <pkg>...]` — manual escape hatch: mark
  packages (or everything installed) stale and run sync.
- `switchdocs setup` — write the three wrapper fields into `~/.opam/config`
  (or emit an opamrc fragment) and install the hook script into
  `%{hooks}%`.

Dependencies: `opam-format` (opam file parsing), `bos`, `fpath`,
`cmdliner`; `odoc_driver_voodoo` is invoked as an external binary so its
(large) dependency cone stays out of the hook tool. The recorder path must
not load any of this — `record` is argv parsing plus one `write()`.

Distribution: an opamrc using `init-scripts:` to place the `switchdocs`
shim in the hooks dir plus the three `*-commands` fields, for
`opam init --config`; `switchdocs setup` for retrofitting existing roots.

## Failure handling summary

| Failure | Behaviour |
|---|---|
| package build fails | hooks filtered on `error-code = 0` / `{ success }`; nothing recorded for that package, no sync |
| doc build fails for one package | logged; its pending entries survive; later packages still attempted (their deps' docs may be stale — accepted, fixed on retry) |
| sync interrupted | pending file intact (entries removed only after per-package success); next session resumes |
| docs failure overall | `sync` exits 0 regardless; opam reports its own success untouched |

## Open questions

- **Parallelism**: stale-set topo order admits parallel builds of
  independent packages; `odoc_driver_voodoo` already parallelises units
  internally (`nb_workers`), which is probably enough for session-sized
  work lists.
- **Search/occurrences**: the driver emits per-package occurrence files
  and json search indexes; merging them into a switch-wide search index is
  a later `sync` step.
- **Prep vs. building directly from the switch**: prep copies files the
  switch already has. A future driver mode reading `lib/` in place (as
  plain `odoc_driver` does) would remove the copy, but voodoo mode's
  marker-file discovery of prebuilt deps is what we need today.
- **`.changes` availability**: packages installed before the hooks were
  set up have `.changes` files (opam 2 always writes them), so
  `rebuild --all` works on existing switches.
