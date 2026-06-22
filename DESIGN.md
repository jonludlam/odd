# odoc-switchdocs — design

Keep per-switch HTML documentation continuously up to date by hooking into
opam's session lifecycle and rebuilding only the packages each session
actually changed, using `odoc_driver_opam` (from the odoc driver, opam
mode) as the per-package generator.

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
  together — which is why opam mode drops voodoo mode's
  universe/blessed machinery and uses the flat `<package>/` layout.
- Parallel doc building across packages (possible later; see Open
  questions).

## The generator: `odoc_driver_opam`

A variant of `odoc_driver` (source: `~/devel/odoc-drivermod`,
`src/driver/bin/odoc_driver_opam.ml`) designed for exactly this job. Per
invocation it documents **one package installed in the current switch**:

- Package file lists come from opam's own record,
  `<prefix>/.opam-switch/install/<pkg>.changes` — no prepared input tree,
  no file copying; installed artifacts are read in place.
- The switch is discovered by shelling out to `opam switch show` /
  `opam var prefix` (both read-only operations).
- `--odoc-dir`, `--odocl-dir` and `--html-dir` all default to
  `<switch-prefix>/odoc`. Intermediate `.odoc`/`.odocl` files and HTML
  share that tree, with each package's output directly under
  `odoc/<package>/` (flat layout, same as plain `odoc_driver`). This is a
  switchdocs-owned tree, kept separate from opam's own `<prefix>/doc`, where
  packages install their own documentation.
- Previously built dependencies are discovered by scanning `--odoc-dir`
  for the `.odoc_pkg_marker` / `.odoc_lib_marker` files written on earlier
  runs — this is what makes incremental, package-at-a-time building work.
- Like the voodoo driver, it must be run package-by-package, **with each
  package's dependencies already compiled** in `--odoc-dir`. Ordering is
  our job (see Ordering).

So the wrapper tool's responsibilities reduce to: recording what changed,
ordering the work, invoking the driver once per stale package, and
cleaning up removals.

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
  pending          # set of stale/removed packages, appended by `record`
  log              # sync output, since hooks must stay quiet
odoc/
  <package>/...    # per-package odoc, odocl and HTML (driver defaults)
  index.html       # switch-wide landing page (ours)
  odoc-search/...  # driver support files, search assets
```

The driver's defaults are taken as-is: one `odoc/` tree per switch holding
both intermediates and HTML, separate from opam's own `<prefix>/doc`. Our own
state is just the pending file and a log.

### 3. The `sync` step

Runs once at session end, under opam's switch lock (post-session executes
inside the opam invocation), so no extra locking is needed against
concurrent opam sessions. Take a private lock file anyway to guard against
a manually-invoked `sync` racing a hook-invoked one. The hook environment
is the switch environment, so the driver's `opam switch show` resolves to
the right switch; being read-only, the nested opam calls don't contend
with the lock the surrounding session holds.

1. **Read and dedupe the pending file** into `stale : (pkg, ver) set` and
   `removed : (pkg, ver) set`. A package appearing in both (upgrade =
   remove old + install new) counts as stale.
2. **Erase**: for removed-and-not-reinstalled packages, delete
   `odoc/<pkg>/` outright. For stale packages, also delete `odoc/<pkg>/`
   before rebuilding — the flat layout has no version in the path, so an
   upgrade overwrites in place, and pre-deleting prevents files from
   modules that no longer exist surviving from the old version.
3. **Compute dependency order** over `stale` (see Ordering).
4. **For each stale package, in order**, run
   `odoc_driver_opam <pkg> --actions all`
   (all directory options left at their switch defaults). On success,
   remove the package's lines from the pending file (rewrite-and-rename).
   On failure, leave them: the next session retries automatically.
5. **Regenerate the top-level index**: a landing page listing all packages
   with built docs (directory listing of `odoc/`, filtered to package
   dirs). The per-package pages and redirects are the driver's job; only
   this one page is ours.

Empty pending file ⇒ `sync` exits immediately, so sessions that change
nothing cost nothing.

### 4. Ordering

`odoc_driver_opam` must see a package's dependencies already compiled in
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

### 5. The compiler / stdlib

The compiler's libraries (stdlib, compiler-libs, threads…) live under
`lib/ocaml` and everything depends on them, so they must be documented
first whenever they change. In our favour, they are installed by an
ordinary package (`ocaml-base-compiler` / `ocaml-variants` /
`ocaml-system`) whose `.changes` file covers `lib/ocaml`, so
`odoc_driver_opam`'s normal discovery path applies — no synthetic
package needed, just the ordinary ordering edge, and a compiler change
stales the whole world (correct: opam rebuilds the world anyway).
Needs verification early in implementation: that the driver's library
discovery (META-less lib-dir scanning) handles the `lib/ocaml` layout,
and how the `ocaml` wrapper package (which installs almost nothing
itself) behaves — possibly just a no-op build to skip.

## Tool shape

One OCaml executable, `switchdocs`, with subcommands:

- `switchdocs record {install|remove} <name> <version>` — the hook recorder.
- `switchdocs sync` — the session worker described above.
- `switchdocs rebuild [--all | <pkg>...]` — manual escape hatch: mark
  packages (or everything installed) stale and run sync. `--all` works on
  pre-existing switches because opam 2 always writes `.changes` files,
  whether or not hooks were configured at install time.
- `switchdocs setup` — write the three wrapper fields into `~/.opam/config`
  (or emit an opamrc fragment) and install the hook script into
  `%{hooks}%`.

Dependencies: `opam-format` (opam file parsing), `bos`, `fpath`,
`cmdliner`; `odoc_driver_opam` is invoked as an external binary so its
(large) dependency cone stays out of the hook tool. The recorder path must
not load any of this — `record` is argv parsing plus one `write()`.
`odoc_driver_opam` itself should be installed per-switch (it links
against the switch's odoc), found via the switch `PATH`.

Distribution: an opamrc using `init-scripts:` to place the `switchdocs`
shim in the hooks dir plus the three `*-commands` fields, for
`opam init --config`; `switchdocs setup` for retrofitting existing roots.

## Failure handling summary

| Failure | Behaviour |
|---|---|
| package build fails | hooks filtered on `error-code = 0` / `{ success }`; nothing recorded for that package, no sync |
| doc build fails for one package | logged; its pending entries survive; later packages still attempted (their deps' docs may be stale — accepted, fixed on retry) |
| sync interrupted | pending file intact (entries removed only after per-package success); next session resumes |
| `odoc_driver_opam` missing from switch | sync logs and exits 0; entries survive until the driver is installed |
| docs failure overall | `sync` exits 0 regardless; opam reports its own success untouched |

## Open questions

- **Parallelism**: stale-set topo order admits parallel builds of
  independent packages; `odoc_driver_opam` already parallelises units
  internally (`nb_workers`), which is probably enough for session-sized
  work lists.
- **Search/occurrences**: the driver emits per-package occurrence files
  and json search indexes; merging them into a switch-wide search index is
  a later `sync` step.
- **Driver self-staleness**: when the switch's odoc/driver itself is
  upgraded, every package's intermediates were produced by the old odoc.
  The closure property covers packages opam rebuilt, but odoc version
  changes may warrant a full `rebuild --all` — detectable by recording the
  driver version used per run.
