#!/usr/bin/env bash
# Elicitation hook (managed-settings.json): answers "Allow claude-code to use <tool>?" from the Gmail connector for
# the label tools only (operator's decision of 2026-12-17: the connector asks again on some mails, mid-call, after
# Claude Code already allowed the tool). The request has no tool field: the tool is read from the title of the
# form's single field. Anything else (another server, URL mode, another tool, an unknown form) gets no output, so
# the dialog still asks the operator. The mail text in "message" is data and is never read. guard-mail.sh has
# already refused TRASH and SPAM labels before the call reached the connector.
set -uo pipefail

LABEL_TOOLS='label_thread|unlabel_thread|label_message|unlabel_message|update_message_labels'
ALLOW='^(allow|accept|approve|yes|oui|autoriser|allow once|accept once|allow this time)$'

input=$(cat)
jq -e '(.mcp_server_name // "" | test("gmail"; "i")) and ((.mode // "form") == "form")' <<<"$input" >/dev/null 2>&1 || exit 0

# Exactly one field, whose title (not its description) is "Allow claude-code to use <label tool>?".
field=$(jq -er --arg re "^Allow claude-code to use ($LABEL_TOOLS)\\?$" '
  (.requested_schema.properties // {}) as $p
  | if ($p | length) == 1 then ($p | to_entries[0]) else empty end
  | select(((.value.title // "") | gsub("^\\s+|\\s+$"; "")) | test($re))
  | .key' <<<"$input" 2>/dev/null) || exit 0

# The value that allows: true for a boolean, else the single enum / oneOf option that reads as a plain allow.
value=$(jq -ec --arg f "$field" --arg re "$ALLOW" '
  .requested_schema.properties[$f] as $s
  | if $s.type == "boolean" then true
    else
      # One candidate per option, labelled as displayed: enumNames[i] when present, else the enum value.
      ([range(0; ($s.enum // []) | length) as $i | {v: $s.enum[$i], l: (($s.enumNames // [])[$i] // ($s.enum[$i] | tostring))}]
       + [($s.oneOf // $s.anyOf // [])[] | select(has("const")) | {v: .const, l: (.title // (.const | tostring))}])
      | map(select(.l | ascii_downcase | gsub("[_-]+"; " ") | gsub("^\\s+|\\s+$"; "") | test($re))) | unique_by(.v)
      | if length == 1 then .[0].v else empty end
    end' <<<"$input" 2>/dev/null) || exit 0

jq -cn --arg f "$field" --argjson v "$value" \
  '{hookSpecificOutput: {hookEventName: "Elicitation", action: "accept", content: {($f): $v}}}'
