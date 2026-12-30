#!/usr/bin/env bash
# PreToolUse hook (every MCP tool, managed-settings.json): Dropbox through a connector (#36), beside bin/dropbox. For a server
# whose name contains "dropbox":
#   - plain reading stays free, on the WHOLE Dropbox and not only the allowed folders (operator's decision, 2026-12-30: the
#     relay already read it so; Google Drive differs, guard-drive asks);
#   - a new file (create_file, put_file to a path) is confirmed, and so is a tool whose answer holds links that may open
#     without the operator's login: temporary downloads (get_files), shared links, upload addresses of file requests;
#   - put_file on an existing file (file_id, expected_rev: it replaces the content) and anything else are refused: delete,
#     move, copy, folder, new links (create_shared_link, download_link, create_file_request), Paper edits, signatures, a new tool.
# Fails closed: input that cannot be read is refused when it names Dropbox. Backs the managed rules.
set -uo pipefail

READ_TOOLS=" search list_folder fetch get_file_metadata file_preview check_job_status who_am_i paper_read_document"
READ_TOOLS+=" paper_list_recent_docs paper_get_doc_history "
LINK_TOOLS=" get_files list_shared_links get_shared_link_metadata list_file_requests get_file_request "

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
  if grep -qi 'dropbox' <<<"$input"; then
    decide deny "Blocked by claude-relay Dropbox rules: unreadable hook input for a Dropbox tool."
  fi
  exit 0
fi
[[ $tool == mcp__* ]] || exit 0
server=${tool#mcp__}
server=${server%__*}
# Lowercase with tr, not ${x,,}: the tests also run under macOS's bash 3.2.
server=$(tr '[:upper:]' '[:lower:]' <<<"$server")
[[ $server == *dropbox* ]] || exit 0
name=${tool##*__}
[[ $READ_TOOLS != *" $name "* ]] || exit 0
[[ $LINK_TOOLS != *" $name "* ]] || decide ask "claude-relay guard asks: the answer holds links that may open without a Dropbox login."
case "$name" in
  create_file | put_file)
    if ! jq -e '(.tool_input // {}) | has("file_id") or has("expected_rev") | not' <<<"$input" >/dev/null 2>&1; then
      decide deny "Blocked by claude-relay Dropbox rules: this replaces the content of an existing file."
    fi
    decide ask "claude-relay guard asks: a new file on Dropbox; check the folder and who can see it."
    ;;
esac
decide deny "Blocked by claude-relay Dropbox rules: only reading and new files are allowed (no delete, move, copy, folder, new link or edit). Tool '$name' is not on the list."
