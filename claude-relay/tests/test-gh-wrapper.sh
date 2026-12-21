#!/usr/bin/env bash
# Runs tests/gh-wrapper-cases.txt against bin/gh (#47), with a stub in place of the real gh binary.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi

# The stub stands for the real binary; the wrapper copy points to it.
printf '#!/usr/bin/env bash\necho RAN "$@"\n' >"$tmp/real-gh"
chmod +x "$tmp/real-gh"
sed "s#^REAL=/usr/local/lib/gh/gh\$#REAL=$tmp/real-gh#" "$here/../bin/gh" >"$tmp/gh"
grep -q "^REAL=$tmp/real-gh\$" "$tmp/gh" || { echo "ko   the wrapper has no REAL=/usr/local/lib/gh/gh line"; exit 1; }
chmod +x "$tmp/gh"
printf 'mutation { mergePullRequest(input:{pullRequestId:"x"}) { clientMutationId } }\n' >"$tmp/mutation.graphql"
printf 'query { viewer { login } }\n' >"$tmp/query.graphql"

fail=0 total=0
check() { # expected, label, then the arguments
  local expected=$1 label=$2 out got
  shift 2
  total=$((total + 1))
  out=$(cd "$tmp" && "$tmp/gh" "$@" </dev/null 2>&1) || true
  if [[ $out == RAN* ]]; then got=run; else got=refuse; fi
  if [ "$got" = "$expected" ]; then
    printf '%sok%s   %-6s %s\n' "$g" "$n" "$got" "$label"
  else
    printf '%sko%s   %-6s (expected %s) %s: %s\n' "$r" "$n" "$got" "$expected" "$label" "$out"
    fail=$((fail + 1))
  fi
}
while IFS=$'\t' read -r expected line; do
  case "$expected" in '' | '#'*) continue ;; esac
  line=${line//MUTATION_FILE/$tmp/mutation.graphql}
  line=${line//QUERY_FILE/$tmp/query.graphql}
  args=()
  eval "args=($line)"
  check "$expected" "$line" "${args[@]}"
done <"$here/gh-wrapper-cases.txt"

# git's credential helper (`!gh auth git-credential`) runs the wrapper with git as an ancestor: allowed there only.
# The wrapper reads /proc (the relay's Linux container); on a Mac this case is skipped.
if [ -r /proc/self/comm ]; then
  mkdir "$tmp/bin"
  printf '#!/bin/bash\n"%s" auth git-credential get\n' "$tmp/gh" >"$tmp/bin/git"
  chmod +x "$tmp/bin/git"
  total=$((total + 1))
  if [[ $("$tmp/bin/git" </dev/null 2>&1) == RAN* ]]; then
    printf '%sok%s   run    auth git-credential under git\n' "$g" "$n"
  else
    printf '%sko%s   auth git-credential under git should run\n' "$r" "$n"
    fail=$((fail + 1))
  fi
fi

if [ "$fail" -eq 0 ]; then
  printf '%sok%s   %d gh wrapper cases passed\n' "$g" "$n" "$total"
else
  printf '%sko%s   %d/%d gh wrapper cases failed\n' "$r" "$n" "$fail" "$total"
  exit 1
fi
