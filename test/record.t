The recorder appends one line per package action to the pending file,
creating the state directory as needed.

  $ switchdocs record install --prefix prefix foo 1.0
  $ switchdocs record install --prefix prefix bar 2.0+dev
  $ switchdocs record remove --prefix prefix baz 0.3
  $ cat prefix/var/cache/switchdocs/pending
  install foo 1.0
  install bar 2.0+dev
  remove baz 0.3

It is hook-facing, so it reports errors on stderr but still exits 0 — a
recording failure must never fail the surrounding opam action. Here the
state directory path is occupied by a file:

  $ mkdir -p broken/var/cache && touch broken/var/cache/switchdocs
  $ switchdocs record install --prefix broken foo 1.0 2>&1 | head -1 | sed 's/:.*//'
  switchdocs record
  $ switchdocs record install --prefix broken foo 1.0 2>/dev/null
