#!/usr/bin/env bash
# Runs tests/gh-wrapper-cases.txt against bin/gh (#47), with a stub in place of the real gh binary.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi

# The stub stands for the real binary; the wrapper copy points to it.
printf '#!/usr/bin/env bash\necho RAN "$@"\n' >"$tmp/real-gh"
mkdir "$tmp/conf"
chmod +x "$tmp/real-gh"
sed -e "s#^REAL=/usr/local/lib/gh/gh\$#REAL=$tmp/real-gh#" -e "s#^CONF=/usr/local/lib/gh-config\$#CONF=$tmp/conf#" \
  -e "s#^MERGE=/usr/local/bin/relay-gh-merge\$#MERGE=$tmp/merge#" "$here/../bin/gh" >"$tmp/gh"
grep -q "^REAL=$tmp/real-gh\$" "$tmp/gh" || { echo "ko   the wrapper has no REAL=/usr/local/lib/gh/gh line"; exit 1; }
chmod +x "$tmp/gh"
printf 'mutation { mergePullRequest(input:{pullRequestId:"x"}) { clientMutationId } }\n' >"$tmp/mutation.graphql"
printf 'query { viewer { login } }\n' >"$tmp/query.graphql"
printf '{"query":"mutation{mergePullRequest}","query":"query{__typename}"}\n' >"$tmp/duplicate.json"
printf '{"query":"query{viewer{login}}"}\n' >"$tmp/object.json"
printf '[{"query":"mutation{mergePullRequest(input:{pullRequestId:\\"x\\"}){clientMutationId}}"}]\n' >"$tmp/array.json"
printf '{"query":"mutation{m\\u0065rgePullRequest(input:{pullRequestId:\\"x\\"}){clientMutationId}}"}\n' >"$tmp/escaped.json"

# `gh pr merge` goes to relay-gh-merge (tested in test-gh-merge.py), with its arguments, never to the real gh.
printf 'import sys\nprint("MERGE", *sys.argv[1:])\n' >"$tmp/merge"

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
  line=${line//ESCAPED_FILE/$tmp/escaped.json}
  line=${line//ARRAY_FILE/$tmp/array.json}
  line=${line//DUPLICATE_FILE/$tmp/duplicate.json}
  line=${line//OBJECT_FILE/$tmp/object.json}
  args=()
  eval "args=($line)"
  check "$expected" "$line" "${args[@]}"
done <"$here/gh-wrapper-cases.txt"

for spec in "MERGE 3 -R example/repo --match-head-commit abc|pr merge 3 -R example/repo --match-head-commit abc" \
  "MERGE 3 --admin|pr merge 3 --admin" "MERGE|pr merge"; do
  total=$((total + 1))
  read -r -a words <<<"${spec#*|}"
  out=$("$tmp/gh" "${words[@]}" </dev/null 2>&1) || true
  if [ "$out" = "${spec%%|*}" ]; then
    printf '%sok%s   merge  %s\n' "$g" "$n" "${spec#*|}"
  else
    printf '%sko%s   gh %s must go to relay-gh-merge as it is: %s\n' "$r" "$n" "${spec#*|}" "$out"
    fail=$((fail + 1))
  fi
done

# stdin is read once and checked: a mutation sent on stdin is refused.
total=$((total + 1))
if [[ $("$tmp/gh" api graphql -F query=@- <"$tmp/mutation.graphql" 2>&1) != RAN* ]]; then
  printf '%sok%s   refuse mutation on stdin\n' "$g" "$n"
else
  printf '%sko%s   a mutation on stdin must be refused\n' "$r" "$n"
  fail=$((fail + 1))
fi
# gh fills its placeholders in a typed field: the query always goes to gh as a raw field.
total=$((total + 1))
out=$("$tmp/gh" api graphql -F 'query=mutation{ :repo(input:{a:1}){b} }' </dev/null 2>&1)
if [[ $out == *"--raw-field query="* && $out != *" -F "* ]]; then
  printf '%sok%s   run    typed query passed as a raw field\n' "$g" "$n"
else
  printf '%sko%s   a typed query must reach gh as a raw field: %s\n' "$r" "$n" "$out"
  fail=$((fail + 1))
fi
# gh's configuration is pinned: a caller's GH_CONFIG_DIR (aliases under any group) is not used.
# shellcheck disable=SC2016 # the stub's own variable
printf '#!/usr/bin/env bash\necho RAN "$GH_CONFIG_DIR"\n' >"$tmp/real-gh"
total=$((total + 1))
if [[ $(GH_CONFIG_DIR=/tmp/elsewhere "$tmp/gh" pr list </dev/null 2>&1) == "RAN $tmp/conf" ]]; then
  printf '%sok%s   run    gh configuration pinned\n' "$g" "$n"
else
  printf '%sko%s   GH_CONFIG_DIR must be the pinned directory\n' "$r" "$n"
  fail=$((fail + 1))
fi
# A file is read once into a private snapshot: gh gets the snapshot (bytes unchanged), not the caller's path.
# shellcheck disable=SC2016 # the stub's own variables
printf '#!/usr/bin/env bash\nfor a in "$@"; do case $a in *=@*) printf "RAN "; od -An -c "${a#*=@}" | tr -s " "; esac; done\n' >"$tmp/real-gh"
printf 'hello\n' >"$tmp/body.txt"
total=$((total + 1))
out=$("$tmp/gh" api repos/example/repo/issues/3/comments -F body=@"$tmp/body.txt" </dev/null 2>&1)
if [[ $out == RAN*"h e l l o \\n"* ]]; then
  printf '%sok%s   run    file snapshot passed, trailing newline kept\n' "$g" "$n"
else
  printf '%sko%s   the snapshot must keep the file bytes: %s\n' "$r" "$n" "$out"
  fail=$((fail + 1))
fi
printf '#!/usr/bin/env bash\necho RAN "$@"\n' >"$tmp/real-gh"
# A checked query read from a file goes to gh as content, never as a path gh would read after the check.
total=$((total + 1))
out=$("$tmp/gh" api graphql -F query=@"$tmp/query.graphql" </dev/null 2>&1)
if [[ $out == RAN* && $out == *"--raw-field query="*viewer* && $out != *@* ]]; then
  printf '%sok%s   run    checked query file passed as content\n' "$g" "$n"
else
  printf '%sko%s   the checked query must reach gh as content: %s\n' "$r" "$n" "$out"
  fail=$((fail + 1))
fi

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
