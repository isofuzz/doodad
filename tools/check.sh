#!/bin/sh
# Offline-ish checks for the whole repo; CI runs this on every push.
#
#   tools/check.sh            leak scan, shell + python syntax, shellcheck (errors only)
#   tools/check.sh --patches  also clone Gh0st at shell/UPSTREAM_BASE and git am the patch stack
#
# Exit 1 when anything fails. Nothing here touches a device.
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root" || exit 2
fail=

step() { printf '\n--- %s\n' "$1"; }
bad() { fail="$fail $1"; }

step "leak scan"
sh tools/oss-scan.sh || bad leak-scan

# Scripts: every tracked file with a shell shebang, plus *.sh.
scripts=$(git ls-files | while read -r f; do
  [ -f "$f" ] || continue
  case "$f" in (*.sh) echo "$f"; continue;; esac
  head -c 64 "$f" 2>/dev/null | head -n1 | grep -qE '^#!.*(/|env )(ba|da)?sh( |$)' && echo "$f"
done)

step "shell syntax"
for f in $scripts; do
  if head -n1 "$f" | grep -q bash; then bash -n "$f"; else sh -n "$f"; fi || { echo "syntax: $f"; bad "syntax:$f"; }
done
echo "$(echo "$scripts" | wc -l | tr -d ' ') scripts"

step "shellcheck (errors only)"
if command -v shellcheck >/dev/null 2>&1; then
  # shellcheck disable=SC2086
  shellcheck -S error $scripts || bad shellcheck
else
  echo "shellcheck not installed; skipped"
fi

step "python compile"
py=$(git ls-files '*.py')
if [ -n "$py" ]; then
  tmp=$(mktemp -d)
  # shellcheck disable=SC2086
  PYTHONPYCACHEPREFIX="$tmp" python3 -m py_compile $py || bad python
  rm -rf "$tmp"
  echo "$(echo "$py" | wc -l | tr -d ' ') files"
fi

if [ "$1" = --patches ]; then
  step "patch stack applies on upstream Gh0st"
  work=$(mktemp -d)
  WORK="$work" sh shell/build.sh apply || bad patches
  rm -rf "$work"
fi

if [ -n "$fail" ]; then printf '\nFAILED:%s\n' "$fail"; exit 1; fi
printf '\nall checks passed\n'
