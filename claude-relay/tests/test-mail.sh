#!/usr/bin/env bash
# Mail rules (operator's decisions, 2026-12-16): nothing ever leaves the mailbox, no mail is deleted.
#   1. policy/hooks/guard-mail.sh refuses the Gmail connector tools that send, reply, forward, trash or mark as spam.
#   2. bin/gmailctl (wrapper) refuses `gmailctl apply` when the config forwards or deletes, and `gmailctl edit`.
# The wrapper runs against a stub of the real binary (path rewritten in a copy). jq required.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
relay="$here/.."
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi
fail=0 total=0
check() { # <description> <expected> <got>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then
    printf '%sok%s   %-5s %s\n' "$g" "$n" "$3" "$1"
  else
    printf '%sko%s   %-5s (expected %s) %s\n' "$r" "$n" "$3" "$2" "$1"
    fail=$((fail + 1))
  fi
}

# --- 1. Connector tools ------------------------------------------------------------------
# The hook is registered in managed-settings.json for every MCP tool: check that first.
matcher=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | test("guard-mail"))) | .matcher' \
  "$relay/policy/managed-settings.json" 2>/dev/null || true)
check "guard-mail registered for MCP tools (matcher '$matcher')" yes "$([ "$matcher" = 'mcp__.*' ] && echo yes || echo no)"

hook() { # <tool name> -> allow | deny
  local out
  out=$(jq -cn --arg t "$1" '{tool_name:$t,tool_input:{}}' | bash "$relay/policy/hooks/guard-mail.sh" 2>/dev/null) || true
  if [ -n "$out" ]; then jq -r '.hookSpecificOutput.permissionDecision // "deny"' <<<"$out"; else echo allow; fi
}
P=mcp__claude_ai_Gmail__
for t in send_message reply forward send_draft trash_message trash_thread mark_message_spam mark_thread_spam \
  reply_all forward_message update_auto_forwarding create_forwarding_address delete_message batch_delete_messages; do
  check "$P$t" deny "$(hook "$P$t")"
done
check "mcp__gmail__send_message (another server name)" deny "$(hook mcp__gmail__send_message)"
check "mcp__claude_ai_Gmail_Work__trash_thread (another server name)" deny "$(hook mcp__claude_ai_Gmail_Work__trash_thread)"
for t in search_threads get_thread get_message create_draft update_draft get_draft list_drafts delete_draft \
  label_message label_thread unlabel_message create_label list_labels untrash_message unmark_thread_spam; do
  check "$P$t" allow "$(hook "$P$t")"
done
check "mcp__claude_ai_Slack__send_message (not Gmail)" allow "$(hook mcp__claude_ai_Slack__send_message)"

# --- 2. gmailctl wrapper -----------------------------------------------------------------
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
real=$(sed -n 's/^REAL=//p' "$relay/bin/gmailctl" 2>/dev/null || true)
check "wrapper names the real binary (REAL=$real)" yes "$([ "$real" = /usr/local/lib/gmailctl/gmailctl ] && echo yes || echo no)"
sed "s#^REAL=.*#REAL=$work/real#" "$relay/bin/gmailctl" >"$work/gmailctl" 2>/dev/null || true
# Stub: `export` prints $work/xml (or fails if absent), anything else is recorded as run.
cat >"$work/real" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\$a" = export ]; then [ -f "$work/xml" ] && exec cat "$work/xml"; echo "parse error" >&2; exit 1; fi
done
echo "\$*" >>"$work/ran"
EOF
chmod +x "$work/real"
prop() { printf '<apps:property name="%s" value="%s"></apps:property>\n' "$1" "$2"; }
wrap() { # <xml or -> <args…> -> applied | refused (applied = the real binary ran the command)
  local xml=$1
  shift
  rm -f "$work/ran" "$work/xml"
  [ "$xml" = - ] || printf '<feed><entry>%s</entry></feed>\n' "$xml" >"$work/xml"
  if bash "$work/gmailctl" "$@" >/dev/null 2>&1 && [ -s "$work/ran" ]; then echo applied; else echo refused; fi
}
clean="$(prop label 'À supprimer')$(prop shouldArchive true)"
check "apply, labels and archive only" applied "$(wrap "$clean" apply -y)"
check "apply -f file, labels only" applied "$(wrap "$clean" apply -y -f /workspace/gmail/config.jsonnet)"
check "apply with a forward action" refused "$(wrap "$clean$(prop forwardTo x@example.com)" apply -y)"
check "apply with a delete action" refused "$(wrap "$(prop shouldTrash true)" apply -y -f c.jsonnet)"
check "--config dir apply with a delete action" refused "$(wrap "$(prop shouldTrash true)" --config /workspace/g apply --yes)"
check "apply when the config does not export (fail closed)" refused "$(wrap - apply -y)"
check "edit (applies without the check)" refused "$(wrap "$clean" edit)"
check "diff passes through" applied "$(wrap "$(prop forwardTo x@example.com)" diff)"
check "version passes through (--color=never first)" applied "$(wrap - --color=never version)"

if [ "$fail" -gt 0 ]; then
  printf '%sko%s   %d/%d mail cases failed\n' "$r" "$n" "$fail" "$total"
  exit 1
fi
printf '%sok%s   %d mail cases passed\n' "$g" "$n" "$total"
