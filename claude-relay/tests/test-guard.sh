#!/usr/bin/env bash
# Rejoue tests/guard-cases.txt, puis tests/guard-cases.local s'il existe (cas propres à une installation, non
# versionnés), contre policy/hooks/guard-bash.sh (jq requis). Expected: allow | ask | deny.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
guard="$here/../policy/hooks/guard-bash.sh"
cases=("$here/guard-cases.txt")
[ -f "$here/guard-cases.local" ] && cases+=("$here/guard-cases.local")

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi

# Noms de secrets que relay-loop exporterait (le hook lit cette liste).
export RELAY_SECRET_NAMES="QBT_PASSWORD UNIFI_API_KEY"
# Protected host directories (section 7 of the hook).
# A case file may add its own with a line "#protect <absolute dir>" (e.g. the real path, in guard-cases.local).
RELAY_PROTECTED_DIRS="/srv/jobs /opt/other.d/ $(sed -n 's/^#protect[[:space:]]\{1,\}//p' "${cases[@]}" | tr '\n' ' ')"
export RELAY_PROTECTED_DIRS

fail=0 total=0
while IFS=$'\t' read -r expected command; do
  case "$expected" in ''|'#'*) continue ;; esac
  total=$((total + 1))
  command=${command//<NL>/$'\n'} # <NL> in a case: a newline in the command
  out=$(jq -cn --arg c "$command" '{tool_input:{command:$c}}' | bash "$guard")
  got=allow
  [ -n "$out" ] && got=$(jq -r '.hookSpecificOutput.permissionDecision // "deny"' <<<"$out")
  if [ "$got" = "$expected" ]; then
    printf '%sok%s   %-5s %s\n' "$g" "$n" "$got" "$command"
  else
    printf '%sko%s   %-5s (expected %s) %s\n' "$r" "$n" "$got" "$expected" "$command"
    fail=$((fail + 1))
  fi
done < <(cat "${cases[@]}")

# guard-git as the managed policy runs it: its configuration comes from /etc/claude-code, never from the project
# the relay works in (which it can write). A hostile .harness/config.json in the workspace changes nothing.
policy="$here/../policy"
hook_cmd=$(jq -r '.hooks.PreToolUse[].hooks[].command | select(test("guard-git"))' "$policy/managed-settings.json")
total=$((total + 1))
if [[ $hook_cmd == *"env CLAUDE_PROJECT_DIR=/etc/claude-code python3"* ]]; then
  printf '%sok%s   guard-git reads its configuration from /etc/claude-code\n' "$g" "$n"
else
  printf '%sko%s   guard-git must run with CLAUDE_PROJECT_DIR=/etc/claude-code\n' "$r" "$n"
  fail=$((fail + 1))
fi
if command -v python3 >/dev/null 2>&1 && command -v git >/dev/null 2>&1; then
  ws=$(mktemp -d)
  trap 'rm -rf "$ws"' EXIT
  mkdir -p "$ws/.harness"
  printf '{"protected_branches":["nothing"]}\n' >"$ws/.harness/config.json"
  git -C "$ws" init -q
  while IFS=$'\t' read -r expected command; do
    total=$((total + 1))
    rc=0
    jq -cn --arg c "$command" --arg d "$ws" '{tool_input:{command:$c},cwd:$d}' \
      | env CLAUDE_PROJECT_DIR="$policy" python3 "$policy/hooks/guard-git.py" >/dev/null 2>&1 || rc=$?
    got=allow
    [ "$rc" -eq 2 ] && got=deny
    if [ "$got" = "$expected" ]; then
      printf '%sok%s   %-5s guard-git: %s\n' "$g" "$n" "$got" "$command"
    else
      printf '%sko%s   %-5s (expected %s) guard-git: %s\n' "$r" "$n" "$got" "$expected" "$command"
      fail=$((fail + 1))
    fi
  done <<'CASES'
deny	git push origin main
deny	git push origin develop
deny	git push --force origin feat/x
allow	git push -u origin feat/x
allow	git commit -m "relay: one more case"
CASES
fi

# log-action: secrets masked by shape and by value (jq program checked on the host's jq; the image has its own).
total=$((total + 1))
logdir=$(mktemp -d)
fake_key=abcdef$((123456))XYZ fake_pw=hunter$((2))pass # built here: not a credential, and gitleaks stays on
for c in "curl -H \"Authorization: Apikey $fake_key\" https://example.org" "curl -u admin:$fake_pw https://example.org" 'echo zzTOPSECRETVALUEzz'; do
  jq -cn --arg c "$c" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},tool_response:"zzTOPSECRETVALUEzz"}' \
    | RELAY_LOG_DIR="$logdir" RELAY_SECRET_NAMES=" QBT_PASSWORD" QBT_PASSWORD=zzTOPSECRETVALUEzz \
      bash "$policy/hooks/log-action.sh" 2>/dev/null
done
if [ "$(wc -l <"$logdir/actions.jsonl" 2>/dev/null | tr -d ' ')" = 3 ] \
  && ! grep -Eq "$fake_key|$fake_pw|zzTOPSECRETVALUEzz" "$logdir/actions.jsonl"; then
  printf '%sok%s   log-action masks Authorization, -u user:password and secret values\n' "$g" "$n"
else
  printf '%sko%s   log-action leaked a secret or wrote nothing\n' "$r" "$n"
  fail=$((fail + 1))
fi
rm -rf "$logdir"

if [ "$fail" -gt 0 ]; then
  printf '%sko%s   %d/%d guard cases failed\n' "$r" "$n" "$fail" "$total"
  exit 1
fi
printf '%sok%s   %d guard cases passed\n' "$g" "$n" "$total"
