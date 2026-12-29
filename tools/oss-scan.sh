#!/bin/sh
# Leak scan: personal names, private hosts, home paths. Exit 1 when something matches.
#
#   tools/oss-scan.sh [path]        tracked files (all, or under path)
#   tools/oss-scan.sh --staged      what's staged for commit (the pre-commit hook)
#   tools/oss-scan.sh --dir DIR     every file in DIR, tracked or not (cp0-app promote)
#
# Patterns (extended regex, one per line, '#' comments):
#   tools/leak-patterns.txt         generic, public: home-directory paths, tailnet names
#   your private list               your own names and hosts; it never goes in this repo.
#     Found at $CP0_PRIVATE_PATTERNS, else `git config cp0.privatePatterns`,
#     else ~/.config/cp0/private-patterns.
#     `git config cp0.requirePrivatePatterns true` makes a missing list an error
#     (set it in your own clones so the scan can't silently run without it).
# A line ENDING in an "oss-scan: ok" comment is allowed (# oss-scan: ok, <!-- oss-scan: ok -->). third_party/ is skipped.
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 2

priv=${CP0_PRIVATE_PATTERNS:-$(git config cp0.privatePatterns 2>/dev/null)}
priv=${priv:-$HOME/.config/cp0/private-patterns}
case "$priv" in "~/"*) priv="$HOME/${priv#\~/}";; esac
if [ ! -r "$priv" ]; then
  if [ "$(git config --bool cp0.requirePrivatePatterns 2>/dev/null)" = true ]; then
    echo "oss-scan: private pattern list not found ($priv); refusing to scan without it" >&2
    exit 2
  fi
  priv=
fi

pat=$(cat tools/leak-patterns.txt ${priv:+"$priv"} | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' | paste -sd'|' -)
[ -n "$pat" ] || { echo "oss-scan: no patterns" >&2; exit 2; }
# A broken pattern must fail the scan, never pass it as "clean".
printf 'x\n' | grep -qE "$pat" 2>/dev/null; [ $? -le 1 ] || { echo "oss-scan: a pattern is not a valid regex" >&2; exit 2; }
err=$(mktemp) || exit 2
trap 'rm -f "$err"' EXIT

case "$1" in
  --staged)
    hits=$(git diff --cached --name-only -z --diff-filter=ACMR \
      | xargs -0 -r git grep --cached -nIE "$pat" -- 2>>"$err") ;;
  --dir)
    [ -d "$2" ] || { echo "oss-scan: no such folder $2" >&2; exit 2; }
    hits=$(grep -rnIE "$pat" "$2" 2>>"$err" | grep -v '/__pycache__/') ;;
  *)
    hits=$(git ls-files -z ${1:+"$1"} 2>>"$err" | xargs -0 -r grep -nIE "$pat" 2>>"$err") ;;
esac
# grep says "no match" with exit 1, so errors are judged by what reached stderr.
if [ -s "$err" ]; then
  sed 's/^/oss-scan: /' "$err" >&2; echo "oss-scan: the scan itself failed; not reporting clean" >&2; exit 2
fi
hits=$(printf '%s\n' "$hits" | grep -vE 'oss-scan: ok[[:space:]]*(-->|\*/)?[[:space:]]*$' | grep -v '^tools/leak-patterns.txt:' \
  | grep -v '/third_party/' | grep -v '^$')

[ -z "$hits" ] && { echo "oss-scan: clean${priv:+ (with your private list)}"; exit 0; }
printf '%s\n' "$hits"
echo "oss-scan: $(printf '%s\n' "$hits" | wc -l | tr -d ' ') hit(s)" >&2
exit 1
