#!/usr/bin/env bash
# PreToolUse hook (every MCP tool, managed-settings.json): Google Drive through a connector (#73), the fallback of bin/drive.
# A connector reaches the operator's whole Drive, not one folder: nothing passes without the operator.
#   - server whose name contains "drive": reading and create_file are confirmed; a new folder (it inherits the sharing of its
#     parent) and anything else (sharing, trash, update, copy, a new tool) are refused;
#   - Google Docs, Sheets or Slides, which edit documents of the Drive in place: every tool is confirmed.
# Fails closed: input that cannot be read is refused when it names Drive. Backs the managed rules.
set -uo pipefail

READ_TOOLS=" search_files get_file_metadata read_file_content download_file_content list_recent_files get_file_permissions "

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

input=$(cat)
if ! tool=$(jq -er '.tool_name | strings' <<<"$input" 2>/dev/null); then
  if grep -qi 'drive' <<<"$input"; then
    decide deny "Blocked by claude-relay Drive rules: unreadable hook input for a Drive tool."
  fi
  exit 0
fi
[[ $tool == mcp__* ]] || exit 0
server=${tool#mcp__}
server=${server%__*}
# Lowercase with tr, not ${x,,}: the tests also run under macOS's bash 3.2.
server=$(tr '[:upper:]' '[:lower:]' <<<"$server")
if [[ $server =~ google[^a-z]*(docs|sheets|slides) ]]; then
  decide ask "claude-relay guard asks: a connector that reads and edits any document of the Google Drive."
fi
[[ $server == *drive* ]] || exit 0
name=${tool##*__}
[[ $READ_TOOLS != *" $name "* ]] || decide ask "claude-relay guard asks: this connector reads the whole Google Drive, not one folder."
if [ "$name" = create_file ]; then
  ! grep -q 'google-apps\.folder' <<<"$input" || decide deny "Blocked by claude-relay Drive rules: the operator creates the folders, with their sharing."
  decide ask "claude-relay guard asks: a new file on Google Drive; check the folder and who can see it."
fi
decide deny "Blocked by claude-relay Drive rules: only reading and new files are allowed (no sharing, trash, update or copy). Tool '$name' is not on the list."
