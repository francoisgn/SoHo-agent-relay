#!/usr/bin/env bash
# PreToolUse hook (every MCP tool, managed-settings.json): the operator's mail rules (decisions of 2026-12-16).
#   - Nothing ever leaves the mailbox: no send, no reply, no forward. Drafts are allowed; the operator sends them.
#   - No mail is deleted: no trash, no delete, no spam (spam moves mail out of sight). Mail to get rid of gets the
#     label "À supprimer"; the operator reviews and deletes by hand.
# For any MCP server whose name contains "gmail", this is an allowlist: only the read, draft and label tools below
# pass, and a label tool never adds or removes TRASH or SPAM. Any other tool, a new one included, is refused.
# gcp-inbox-butler's own server (#64) has other tool names: same principle, by its name or by its tools' names
# (`gmail_*`), so the server registered under another name is covered too. gmail_filters_apply is confirmed.
# Fails closed: input that cannot be read is refused when it names a Gmail tool. Backs the managed deny rules.
set -uo pipefail

READ_TOOLS=" search_threads get_thread get_message list_labels get_draft list_drafts download_gmail_attachment "
DRAFT_TOOLS=" create_draft update_draft "
LABEL_TOOLS=" label_message label_thread unlabel_message unlabel_thread update_message_labels update_thread_labels create_label update_label "
INBOX_BUTLER_TOOLS=" gmail_search gmail_read_message gmail_read_thread gmail_get_attachment gmail_create_draft \
gmail_update_draft gmail_list_drafts gmail_list_labels gmail_create_label gmail_label gmail_filters_test \
gmail_filters_diff gmail_filters_export "

decide() { # <deny|ask> <reason>
  jq -cn --arg d "$1" --arg r "$2" '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: $d,
      permissionDecisionReason: $r
    }
  }'
  exit 0
}
deny() { decide deny "Blocked by claude-relay mail rules: $1."; }

# Every label the call names, in the given arguments: plain strings only (a nested array, an object or a number is
# refused), none containing TRASH or SPAM (any case, spaces trimmed).
labels_ok() { # <argument names, JSON array>; reads $input
  jq -e --argjson k "$1" '(.tool_input // {}) as $i
      | [$k[] | $i[.] | select(. != null) | if type == "array" then .[] else . end]
      | all(type == "string") and all(gsub("^\\s+|\\s+$"; "") | ascii_upcase | test("TRASH|SPAM") | not)' \
    <<<"$input" >/dev/null 2>&1
}
NO_TRASH="no mail goes to the trash or to spam, and labels are plain names. Add the label 'À supprimer' instead; the operator deletes by hand"

input=$(cat)
if ! tool=$(jq -er '.tool_name | strings' <<<"$input" 2>/dev/null); then
  # Unreadable: refuse if it may be a Gmail tool, let anything else through (other hooks and rules still apply).
  if grep -qi 'gmail' <<<"$input"; then deny "unreadable hook input for a Gmail tool"; fi
  exit 0
fi
[[ $tool == mcp__* ]] || exit 0
# mcp__<server>__<tool>: cut at the last `__`, since a server's name may hold some or end with `_`.
server=${tool#mcp__}
server=${server%__*}
# Lowercase with tr, not ${x,,}: the tests also run under macOS's bash 3.2.
server=$(tr '[:upper:]' '[:lower:]' <<<"$server")
name=${tool##*__}

if [[ $server != *gmail* ]]; then
  [[ $server =~ inbox[-_]*butler || $name == gmail_* ]] || exit 0
  [ "$name" != gmail_filters_apply ] \
    || decide ask "inbox-butler changes the Gmail filters and labels: check that this is the diff you were shown"
  [[ $INBOX_BUTLER_TOOLS == *" $name "* ]] \
    || deny "only the known tools of inbox-butler are allowed. Tool '$name' is not on the list"
  [ "$name" != gmail_label ] || labels_ok '["add","remove"]' || deny "$NO_TRASH"
  exit 0
fi

if [[ $READ_TOOLS == *" $name "* || $DRAFT_TOOLS == *" $name "* ]]; then
  exit 0
fi
if [[ $LABEL_TOOLS == *" $name "* ]]; then
  labels_ok '["labelIds","addLabelIds","removeLabelIds","labelOption"]' || deny "$NO_TRASH"
  exit 0
fi
deny "only reading, drafts and labels are allowed on Gmail: nothing leaves the mailbox (no send, reply or forward) and nothing is deleted (no trash or spam; label 'À supprimer' instead). Tool '$name' is not on the list"
