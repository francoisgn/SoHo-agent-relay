#!/usr/bin/env bash
# PreToolUse hook (every MCP tool, managed-settings.json): the operator's mail rules (decisions of 2026-12-16).
#   - Nothing ever leaves the mailbox: no send, no reply, no forward (nor sending a draft, nor auto-forwarding).
#     Drafts are allowed; the operator sends them.
#   - No mail is deleted: no trash, no delete, no spam (spam moves mail out of sight). Mail to get rid of gets the
#     label "À supprimer"; the operator reviews and deletes by hand.
# Backs the exact managed deny rules for the claude.ai Gmail connector (mcp__claude_ai_Gmail__*), whatever the
# server is called (any MCP server whose name contains "gmail") and whatever the tool is named (send_draft,
# reply_all…).
set -uo pipefail

tool=$(jq -r '.tool_name // ""' 2>/dev/null) || exit 0
[[ $tool == mcp__* ]] || exit 0
server=${tool#mcp__}
server=${server%%__*}
# Lowercase with tr, not ${x,,}: the tests also run under macOS's bash 3.2.
server=$(tr '[:upper:]' '[:lower:]' <<<"$server")
[[ $server == *gmail* ]] || exit 0
name=$(tr '[:upper:]' '[:lower:]' <<<"${tool##*__}")

deny() {
  jq -cn --arg r "Blocked by claude-relay mail rules: $1." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}

# Undoing a trash or a spam mark brings mail back: allowed.
case "$name" in untrash* | unmark*) exit 0 ;; esac
if [[ $name =~ send|reply|forward ]]; then
  deny "nothing leaves the mailbox (no send, reply or forward, no auto-forwarding). Write a draft (create_draft) for the operator to send"
fi
if [[ $name =~ trash|spam ]] || [[ $name =~ (^|_)delete_?(message|thread|mail)s? ]] || [[ $name =~ batch_?delete ]]; then
  deny "no mail is deleted, trashed or marked as spam. Add the label 'À supprimer' instead; the operator deletes by hand"
fi
exit 0
