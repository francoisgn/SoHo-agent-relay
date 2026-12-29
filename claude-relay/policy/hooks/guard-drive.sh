#!/usr/bin/env bash
# PreToolUse hook (every MCP tool, managed-settings.json): Google Drive through a connector (#73), the fallback of bin/drive.
# For any MCP server whose name contains "drive", an allowlist: reading passes, create_file is confirmed by the operator,
# anything else (sharing, trash, update, copy, a new tool) is refused.
# Fails closed: input that cannot be read is refused when it names Drive. Backs the managed deny rules.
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
[[ $server == *drive* ]] || exit 0
name=${tool##*__}
[[ $READ_TOOLS != *" $name "* ]] || exit 0
[ "$name" != create_file ] || decide ask "claude-relay guard asks: a new file on Google Drive; check the folder and who can see it."
decide deny "Blocked by claude-relay Drive rules: only reading and new files are allowed (no sharing, trash, update or copy). Tool '$name' is not on the list."
