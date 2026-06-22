# odoc-switchdocs — `show`: print the docs for a reference

A CLI subcommand that takes an odoc reference and prints the docstring of the
item it names, as Markdown:

```
$ switchdocs show Odoc_model.Paths.Identifier
```

The job is essentially the reference-resolution half of `odoc link`, run
standalone against every `.odoc` file in the switch, followed by rendering the
resolved item's doc comment to Markdown. odoc already does almost all of this
in `src/odoc/url.ml` (the `odoc html-url` command), which resolves a reference
to an identifier; we extend that path to fetch and render the full docstring
rather than compute a URL.

## How `odoc link` resolves references (the part we reuse)

`odoc link` (`src/odoc/odoc_link.ml`) loads an `.odoc`, builds an
`Odoc_xref2.Env.t` from a `Resolver.t`, and calls into `Odoc_xref2.Link`. Link
in turn uses `Odoc_xref2.Ref_tools.resolve_reference` for every `{!...}` it
encounters. The environment is what gives the resolver access to other units:
`Resolver.create` scans a list of `-I` directories into an
`Accessible_paths` table (capitalised module name → `.odoc` file), and
`Resolver.build_env_for_reference` wraps that into an `Env.t` whose `lookup_unit`
loads units by name on demand. This is the *most permissive* env builder
(`important_digests = false`, no current unit), which is exactly right for
resolving an arbitrary reference from the command line — see `url.ml`, which
already uses it.

So our resolution code is, almost verbatim, `Url.resolve`:

```ocaml
let resolver =
  Resolver.create ~important_digests:false ~directories ~open_modules:[] ~roots:None
in
let reference =
  Odoc_model.Semantics.parse_reference s            (* string -> Reference.t *)
  |> Odoc_model.Error.handle_errors_and_warnings ~warnings_options
in
let env = Resolver.build_env_for_reference resolver in
Odoc_xref2.Ref_tools.resolve_reference env reference
  |> Odoc_model.Error.raise_warnings
(* -> (Reference.Resolved.t * Comment.paragraph option, _) result *)
```

`Reference.Resolved.identifier resolved` then yields the canonical
`Identifier.t` of the target (the same step `url.ml` feeds to
`Document.Url.from_identifier`).

Note the second element of the result is only a *synopsis* paragraph (the
first paragraph, used when expanding `{!ref}` inline). We want the whole doc
comment, so we ignore it and fetch the docs separately.

## Building `directories` — always the whole switch

Unlike `odoc html-url`, which is handed an explicit `-I` set, `show` always
searches across *every package installed in the switch*: the include set is
derived, not configured.

`Resolver.create`'s `Accessible_paths` looks up units by capitalised base name,
scanning the directories it is given for `*.odoc` files. In a switch the driver
writes these under `$OPAM_SWITCH_PREFIX/doc/<pkg>/<lib>/<Module>.odoc` (verified
on the dev switch: e.g. `doc/astring/astring/astring.odoc`). So:

- discover the switch prefix exactly as the existing commands do
  (`Switchdocs.Switch.detect`, `--prefix`);
- recursively collect every directory under `<prefix>/doc` that contains a
  `.odoc` file, and pass them all as `directories` (`Show.scan`).

Only *top-level unit* files need to be reachable by name; sub-modules
(`.Paths`, `.Identifier`) are resolved by walking into the parent unit's
signature in memory, not from files. Cross-package module-name clashes are
handled by odoc already (it warns and picks the first match).

We resolve against `.odoc` (compiled) files, not `.odocl` — `Accessible_paths`
only loads the `.odoc` extension, and compiled units already carry their
docstrings. (References *inside* a docstring are unresolved in `.odoc`; that
only matters if we want to turn doc-comment cross-references into links — see
Open questions.)

## From resolved identifier to docstring

This is the one piece `odoc link`/`url.ml` doesn't already hand us — and the
chosen approach is to **load the target unit's linked `.odocl` and walk its
`Lang` tree to the item** (an env `lookup_by_id`-based shortcut was considered
and rejected: `lookup_by_id` only finds ids already registered in `env.ids`,
which is not guaranteed for an arbitrary deep reference after resolution).

The resolved identifier names a root compilation unit (`Odoc_model`) and a path
of sub-modules down to the item. So:

1. `Identifier.fullname id` gives the dotted path; its head is the root unit.
2. Load that unit's `.odocl` and walk `cu.content`'s `Lang.Signature`,
   recursing through module / module-type expansions and `include` expansions,
   comparing each item's identifier to the target with `Identifier.equal`.
   `search_*` in `lib/show.ml` is that walk; expansions are reached via the
   `simple_expansion`/`p_expansion`/`w_expansion`/… fields, always populated in
   a linked file.
3. Return the matched item's `doc : Comment.docs`. Because it comes from the
   **linked** file, cross-references inside the comment are already resolved, so
   they render as proper links rather than bare text.

**Disambiguating the unit (the subtle bit).** A switch routinely contains the
same module name in several packages — e.g. both `ocaml-compiler` and
`ocamlfind` ship a `Stdlib.odocl`. Looking the unit up by *name* alone can load
a different `Stdlib` than the one the reference resolved into, and then
`Identifier.equal` never matches. odoc identifiers are keyed by a dotted string
(`ikey`) that runs from the leaf up through the root module to its container
*page* (the package): e.g. `t_result.r_Stdlib.p_stdlib.p_ocamlfind`. The owning
unit is therefore the candidate whose own `ikey` is a **suffix** of the
target's. `Show.owns` uses exactly this test to pick the correct `.odocl` among
same-named candidates, keeping the loaded unit consistent with the resolved
identifier.

**Module top-comments.** A module/module-type declaration is often itself
undocumented, the prose living in the top-comment of its signature (the
`(** … *)` just inside `sig`). When the target *is* a module, `show` prefers the
attached doc and falls back to the expansion signature's `doc`. (A bare section
heading such as `{2 …}` is *not* a top-comment — it is a floating comment item —
so a module whose signature opens with only a heading correctly reports "no
documentation found".)

## Rendering to Markdown

odoc's rendering pipeline is Lang → `Odoc_document` IR → backend. The doc
comment's `elements` go into the IR via `Odoc_document.Comment.standalone`, and
the Markdown backend (`src/markdown2`, library `odoc.markdown`) serialises it.
`Renderer.to_string` takes a single block, so the item list is wrapped in
`Renderer.Block.Blocks`:

```ocaml
let blocks =
  Odoc_document.Comment.standalone docs.elements
  |> Odoc_markdown.Generator.items ~config ~resolve:(Odoc_markdown.Link.Base "")
in
Odoc_markdown.Renderer.to_string (Odoc_markdown.Renderer.Block.Blocks blocks)
```

`Base ""` is fine: we are not producing a browsable tree, so cross-reference
links render as relative-ish paths/text, acceptable for terminal output.

## Tool shape (as built)

A user-facing subcommand alongside `search`, `rebuild`, etc. in `bin/main.ml`,
backed by `lib/show.ml` (mirroring how `lib/search.ml` backs `search`):

```
switchdocs show [--prefix DIR] REFERENCE
```

- `REFERENCE` is an odoc reference string (`Odoc_model.Paths.Identifier`,
  `Stdlib.List.map`, optionally tagged like `val:`/`type:`), parsed with
  `Odoc_model.Semantics.parse_reference`.
- Exit codes: `0` on success; `1` (the shared `exit_doc_failure`) on a parse,
  resolution, load, or no-docs failure, with the message on stderr; cmdliner's
  CLI-error code only for switch-detection problems.
- Resolution failures surface odoc's own
  `Errors.Tools_error.pp_reference_lookup_error`, as `url.ml` does.
- The resolver emits unavoidable "ambiguous lookup" notices straight to stderr
  when a name occurs in several packages; `show` follows the resolved
  identifier (so the choice is correct) and suppresses that stderr around the
  resolve call (`with_suppressed_stderr`) to keep output clean. Errors are
  returned as values, so none are lost.

### Dependencies

`lib/dune` gains the odoc internal libraries `odoc.model`, `odoc.xref2`,
`odoc.odoc` (for `Resolver`/`Semantics`), `odoc.document`, `odoc.markdown`.
These must be the *same* odoc that produced the switch's `.odoc`/`.odocl` (the
formats are version-coupled). In this repo's dev switch odoc is pinned to the
driver's source, so they match; in general `switchdocs` should be built against
the switch's odoc.

## Open questions / future work

- **Choosing among multiple matches.** A bare module name ambiguous across
  packages currently resolves to whichever odoc lists first. A `--package`
  filter (as `search` has) would let the user disambiguate deliberately.
- **Whole-item rendering.** `show` prints only the doc *comment*. Rendering the
  item's signature (the `type`/`val` declaration) above it is a different
  `Odoc_document` entry point (`Generator.Make`) and a larger job; out of scope
  for the first cut.
- **Cross-reference link targets.** With `Base ""` the in-comment links are not
  meaningfully clickable from a terminal; a future mode could rewrite them to
  `switchdocs show` invocations or to the switch's HTML.
