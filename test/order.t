Dependency ordering is computed from the opam files of installed packages,
under <prefix>/.opam-switch/packages/<name>.<version>/opam.

  $ mkpkg() { mkdir -p "prefix/.opam-switch/packages/$1.$2"; cat > "prefix/.opam-switch/packages/$1.$2/opam"; }
  $ mkpkg a 1 <<EOF
  > opam-version: "2.0"
  > EOF
  $ mkpkg b 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "a" {>= "1"} ]
  > EOF
  $ mkpkg c 2 <<EOF
  > opam-version: "2.0"
  > depends: [ "b" "a" ]
  > EOF

Dependencies come before dependents, whatever order the names are given in:

  $ switchdocs order --prefix prefix c b a
  a
  b
  c
  $ switchdocs order --prefix prefix a c
  a
  c

With no arguments, every installed package is ordered:

  $ switchdocs order --prefix prefix
  a
  b
  c

Names that are not installed are ignored, as sync ignores them (they are
removals, not builds):

  $ switchdocs order --prefix prefix c nosuchpkg a
  a
  c

Dependencies marked {post} are excluded: they may legitimately be circular
and do not constrain build order. Here x depends on y, and y post-depends
on x; without the exclusion this would be a cycle.

  $ mkpkg x 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "y" ]
  > EOF
  $ mkpkg y 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "x" {post} ]
  > EOF
  $ switchdocs order --prefix prefix x y
  y
  x

Optional dependencies (depopts) are included — an installed depopt
influenced the build, hence the docs. z has no hard deps but depopts on c:

  $ mkpkg z 1 <<EOF
  > opam-version: "2.0"
  > depopts: [ "c" ]
  > EOF
  $ switchdocs order --prefix prefix z c b
  b
  c
  z

A genuine dependency cycle is reported and broken rather than fatal:

  $ mkpkg p 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "q" ]
  > EOF
  $ mkpkg q 1 <<EOF
  > opam-version: "2.0"
  > depends: [ "p" ]
  > EOF
  $ switchdocs order --prefix prefix p q
  q
  p
  warning: dependency cycle through p; breaking it
