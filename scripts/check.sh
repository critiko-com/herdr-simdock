#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
bad=0
IFS='
'
fail() { echo "FAIL $1"; bad=1; }

for f in $(git ls-files '*.json'); do python3 -m json.tool "$f" >/dev/null || fail "$f is not valid JSON"; done
for f in $(git ls-files '*.js'); do node --check --input-type=module <"$f" || fail "$f has a syntax error"; done
for f in mods/simdock/simdock mods/simdock/helper/build.sh scripts/check.sh; do sh -n "$f" || fail "$f has a syntax error"; done

node --input-type=module -e '
import { readFileSync } from "fs";
const { table } = await import("data:text/javascript," + encodeURIComponent(readFileSync("mods/simdock/strings.js", "utf8")));
const [en, ko] = ["en", "ko"].map((l) => Object.keys(table(l)).sort().join());
if (en !== ko) process.exit(1);
' || fail "strings.js: English and Korean differ"

if git grep -nE '(^|[[:space:];{}])(//|/\*)' -- 'mods/*.js' 'mods/*.swift' 'mods/*.m' ':!mods/simdock/helper/guest.m'; then fail "comments in code belong in docs/how-it-works.md"; fi
[ "$(grep -cE '^[[:space:]]*//' mods/simdock/helper/guest.m)" = 2 ] || fail "guest.m keeps only its two-line notice"

for page in README.md RECIPE.md AGENTS.md; do
  for link in $(grep -oE '\]\([^)]+\)|src="[^"]+"' "$page" | sed -E 's/^\]\(//; s/\)$//; s/^src="//; s/"$//' | grep -vE '^(https?:|#)'); do
    [ -e "$link" ] || fail "$page links to $link, which doesn't exist"
  done
done

out=$(sh mods/simdock/helper/build.sh) || fail "the helper did not build"
[ -x "$out/simdockd" ] || fail "simdockd did not build"
[ -x "$out/guest" ] || fail "guest did not build"
sh mods/simdock/simdock help | grep -q '^simdock - ' || fail "simdock help does not run"

if command -v herdr-app >/dev/null; then
  for mod in simdock simdock-frames; do herdr-app check "$PWD/mods/$mod" || fail "herdr-app check $mod"; done
fi

[ "$bad" = 0 ] && echo "all checks passed"
exit "$bad"
