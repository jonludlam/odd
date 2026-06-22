End-to-end sync against a fake switch and a fake driver. The driver stands
in for odoc_driver_opam: it logs the order it was called in and creates the
package's doc directory.

  $ mkpkg() { mkdir -p "prefix/.opam-switch/packages/$1.$2"; cat > "prefix/.opam-switch/packages/$1.$2/opam"; }
  $ mkpkg a 1 <<EOF
  > opam-version: "2.0"
  > EOF
  $ mkpkg b 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "a" ]
  > EOF
  $ cat > driver.sh <<'EOF'
  > #!/bin/sh
  > pkg="$1"
  > [ "$pkg" = "bad" ] && { echo "boom" >&2; exit 1; }
  > echo "$pkg" >> "$OPAM_SWITCH_PREFIX/build-order"
  > mkdir -p "$OPAM_SWITCH_PREFIX/odoc/$pkg"
  > echo ok > "$OPAM_SWITCH_PREFIX/odoc/$pkg/index.html"
  > EOF
  $ chmod +x driver.sh

An empty pending set is a no-op with no output:

  $ switchdocs sync --prefix prefix --driver ./driver.sh

Recorded packages are rebuilt in dependency order, regardless of the order
they were recorded in (b was recorded first but depends on a):

  $ switchdocs record install --prefix prefix b 1
  $ switchdocs record install --prefix prefix a 1
  $ switchdocs sync --prefix prefix --driver ./driver.sh
  switchdocs: 2 built, 0 failed, 0 removed
  $ cat prefix/build-order
  a
  b

The pending file is consumed, and a landing page lists the documented
packages:

  $ test -e prefix/var/cache/switchdocs/pending || echo consumed
  consumed
  $ grep -o '<li>.*</li>' prefix/odoc/index.html | sed 's/<[^>]*>//g'
  a 1
  b 1

A failing package stays pending for the next session; others still build:

  $ mkpkg bad 1 <<EOF
  > opam-version: "2.0"
  > EOF
  $ switchdocs record install --prefix prefix bad 1
  $ switchdocs record install --prefix prefix a 1
  $ switchdocs sync --prefix prefix --driver ./driver.sh
  switchdocs: 1 built, 1 failed, 0 removed
  switchdocs: see $TESTCASE_ROOT/prefix/var/cache/switchdocs/log
  $ cat prefix/var/cache/switchdocs/pending
  install bad 1

A recorded removal (package no longer installed) deletes its docs and its
landing-page entry. Note that bad, still pending from the previous run, is
retried (and fails again) — that is the designed retry-on-next-session
behaviour:

  $ test -d prefix/odoc/b && echo present
  present
  $ rm -r prefix/.opam-switch/packages/b.1
  $ switchdocs record remove --prefix prefix b 1
  $ switchdocs sync --prefix prefix --driver ./driver.sh
  switchdocs: 0 built, 1 failed, 1 removed
  switchdocs: see $TESTCASE_ROOT/prefix/var/cache/switchdocs/log
  $ test -d prefix/odoc/b || echo gone
  gone
  $ grep -o '<li>.*</li>' prefix/odoc/index.html | sed 's/<[^>]*>//g'
  a 1

A missing driver leaves everything pending and is reported via the summary
(sync still exits 0 — it is hook-facing):

  $ switchdocs record install --prefix prefix a 1
  $ switchdocs sync --prefix prefix --driver ./no-such-driver
  switchdocs: 0 built, 2 failed, 0 removed
  switchdocs: see $TESTCASE_ROOT/prefix/var/cache/switchdocs/log
  $ cat prefix/var/cache/switchdocs/pending
  install bad 1
  install a 1

rebuild is the user-facing equivalent: it marks packages stale itself and
fails loudly:

  $ switchdocs rebuild --prefix prefix --driver ./driver.sh a bad
  switchdocs: 1 built, 1 failed, 0 removed
  switchdocs: see $TESTCASE_ROOT/prefix/var/cache/switchdocs/log
  [1]
  $ switchdocs rebuild --prefix prefix --driver ./driver.sh nosuchpkg
  switchdocs: not installed in this switch: nosuchpkg
  [124]
