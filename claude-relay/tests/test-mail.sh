#!/usr/bin/env bash
# Mail rules (operator's decisions, 2026-12-16): mail is data, nothing ever leaves the mailbox, no mail is deleted;
# the OAuth files are read by inbox-butler only.
#   1. policy/managed-settings.json holds the Gmail rules (asserted with jq).
#   2. policy/hooks/guard-mail.sh lets through only the known read, draft and label tools of a Gmail server, and no
#      TRASH or SPAM label.
#   3. bin/jsonnet (wrapper) accepts only `jsonnet <file.jsonnet>` and refuses a config that reads files (importstr,
#      importbin, imports outside its folder): bin/relay-jsonnet-check.
#   4. gmailctl is gone (removed); inbox-butler's OAuth client link, MCP registration and wrapper.
#   5. policy/hooks/log-action.sh masks the OAuth secrets (gmailctl's leftovers included), also XML-escaped.
# The wrappers run against a stub of the real binary (path rewritten in a copy). jq and realpath required.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
relay="$here/.."
settings="$relay/policy/managed-settings.json"
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi
fail=0 total=0
check() { # <description> <expected> <got>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then
    printf '%sok%s   %-7s %s\n' "$g" "$n" "$3" "$1"
  else
    printf '%sko%s   %-7s (expected %s) %s\n' "$r" "$n" "$3" "$2" "$1"
    fail=$((fail + 1))
  fi
}
work=$(mktemp -d)
work=$(cd "$work" && pwd -P) # resolved (macOS: /var -> /private/var), as the wrapper resolves paths
trap 'rm -rf "$work"' EXIT

# --- 1. Managed rules --------------------------------------------------------------------
has() { # <deny|ask|allow> <rule> -> yes | no
  jq -e --arg l "$1" --arg r "$2" '.permissions[$l] | index($r) != null' "$settings" >/dev/null 2>&1 && echo yes || echo no
}
P=mcp__claude_ai_Gmail__
for t in send_message reply forward send_draft trash_message trash_thread mark_message_spam mark_thread_spam \
  apply_sensitive_message_label apply_sensitive_thread_label; do
  check "managed deny $P$t" yes "$(has deny "$P$t")"
done
for f in credentials token; do
  check "managed deny Read(~/.gmailctl/$f.json)" yes "$(has deny "Read(~/.gmailctl/$f.json)")"
  check "managed deny Edit(~/.gmailctl/$f.json)" yes "$(has deny "Edit(~/.gmailctl/$f.json)")"
done
IB=mcp__inbox-butler__gmail_
IB_FREE="search read_message read_thread get_attachment create_draft update_draft list_drafts list_labels create_label \
  label filters_test filters_diff filters_export"
for f in credentials token; do
  check "managed deny Read(~/.config/inbox-butler/$f.json)" yes "$(has deny "Read(~/.config/inbox-butler/$f.json)")"
  check "managed deny Edit(~/.config/inbox-butler/$f.json)" yes "$(has deny "Edit(~/.config/inbox-butler/$f.json)")"
done
for t in $IB_FREE; do
  check "managed allow $IB$t" yes "$(has allow "$IB$t")"
done
check "managed ask ${IB}filters_apply" yes "$(has ask "${IB}filters_apply")"
matcher=$(jq -r '.hooks.PreToolUse[] | select(any(.hooks[]; .command | test("guard-mail"))) | .matcher' \
  "$settings" 2>/dev/null || true)
check "guard-mail registered for MCP tools (matcher '$matcher')" yes "$([ "$matcher" = 'mcp__.*' ] && echo yes || echo no)"

# --- 2. guard-mail -------------------------------------------------------------------------
decide() { # stdin: hook input -> allow | deny
  local out
  out=$(bash "$relay/policy/hooks/guard-mail.sh" 2>/dev/null) || true
  if [ -n "$out" ]; then jq -r '.hookSpecificOutput.permissionDecision // "deny"' <<<"$out" 2>/dev/null || echo deny; else echo allow; fi
}
hook() { # <tool name> [tool input JSON]
  local input=${2:-}
  [ -n "$input" ] || input='{}'
  jq -cn --arg t "$1" --argjson i "$input" '{tool_name:$t,tool_input:$i}' | decide
}
for t in send_message reply forward send_draft trash_message trash_thread mark_message_spam mark_thread_spam \
  apply_sensitive_message_label apply_sensitive_thread_label reply_all forward_message update_auto_forwarding \
  create_forwarding_address delete_message batch_delete_messages delete_draft delete_label untrash_message \
  unmark_thread_spam some_future_tool; do
  check "$P$t" deny "$(hook "$P$t")"
done
check "mcp__gmail__send_message (another server name)" deny "$(hook mcp__gmail__send_message)"
check "mcp__claude_ai_Gmail_Work__trash_thread (another server name)" deny "$(hook mcp__claude_ai_Gmail_Work__trash_thread)"
for t in search_threads get_thread get_message list_labels get_draft list_drafts download_gmail_attachment \
  create_draft update_draft create_label update_label; do
  check "$P$t" allow "$(hook "$P$t")"
done
check "label_message with a user label" allow "$(hook "${P}label_message" '{"messageId":"m","labelIds":["Label_12"]}')"
check "label_thread with STARRED" allow "$(hook "${P}label_thread" '{"threadId":"t","labelIds":["STARRED"]}')"
check "unlabel_message INBOX (archive)" allow "$(hook "${P}unlabel_message" '{"messageId":"m","labelIds":["INBOX"]}')"
check "update_message_labels add user label, remove INBOX" allow \
  "$(hook "${P}update_message_labels" '{"messageId":"m","addLabelIds":["Label_1"],"removeLabelIds":["INBOX"]}')"
check "label_message TRASH" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":["Label_1","TRASH"]}')"
check "label_thread spam (lower case)" deny "$(hook "${P}label_thread" '{"threadId":"t","labelIds":["spam"]}')"
check "update_message_labels addLabelIds TRASH" deny "$(hook "${P}update_message_labels" '{"messageId":"m","addLabelIds":["TRASH"]}')"
check "apply_sensitive_message_label SPAM" deny "$(hook "${P}apply_sensitive_message_label" '{"messageId":"m","labelOption":"SPAM"}')"
check "label_message nested array" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":[["TRASH"]]}')"
check "label_message object value" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":[{"id":"Label_1"}]}')"
check "label_message number value" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":[12]}')"
check "label_message ' trash ' (spaces)" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":[" trash "]}')"
check "label_message TRASH inside a value" deny "$(hook "${P}label_message" '{"messageId":"m","labelIds":["x-Trash-y"]}')"
check "update_message_labels removeLabelIds SPAM" deny "$(hook "${P}update_message_labels" '{"messageId":"m","removeLabelIds":["SPAM"]}')"
check "label_thread labelIds as a string" allow "$(hook "${P}label_thread" '{"threadId":"t","labelIds":"Label_3"}')"
check "unparsable input for a Gmail tool (fail closed)" deny "$(printf '{"tool_name":"%ssearch_threads",' "$P" | decide)"
# inbox-butler's MCP server (#64): its known tools, filters_apply confirmed, whatever name the server is given.
for t in $IB_FREE; do
  check "$IB$t" allow "$(hook "$IB$t")"
done
check "${IB}filters_apply" ask "$(hook "${IB}filters_apply" '{"diff_id":"3f2a9c01b7de"}')"
check "${IB}send (unknown tool)" deny "$(hook "${IB}send")"
check "mcp__inbox-butler__other (unknown tool)" deny "$(hook mcp__inbox-butler__other)"
check "mcp__x__gmail_filters_apply (server under another name)" ask "$(hook mcp__x__gmail_filters_apply)"
for sv in a__b x_ inbox__butler inbox_butler Inbox-Butler plugin_x_inbox-butler; do
  check "mcp__${sv}__gmail_filters_apply (server name)" ask "$(hook "mcp__${sv}__gmail_filters_apply")"
done
check "mcp__inbox_butler__other (unknown tool, other spelling)" deny "$(hook mcp__inbox_butler__other)"
check "mcp__a__gmail__send_message (gmail after a double underscore)" deny "$(hook mcp__a__gmail__send_message)"
check "mcp__a__b__send_message (not Gmail)" allow "$(hook mcp__a__b__send_message)"
check "mcp__x__gmail_send (server under another name)" deny "$(hook mcp__x__gmail_send)"
check "${IB}label add a user label, remove INBOX" allow "$(hook "${IB}label" '{"message_id":"m","add":["Factures"],"remove":["INBOX"]}')"
check "${IB}label add trash" deny "$(hook "${IB}label" '{"message_id":"m","add":["trash"]}')"
check "${IB}label remove SPAM" deny "$(hook "${IB}label" '{"message_id":"m","remove":["SPAM"]}')"
check "mcp__claude_ai_Slack__send_message (not Gmail)" allow "$(hook mcp__claude_ai_Slack__send_message)"
check "Bash (not MCP)" allow "$(hook Bash '{"command":"ls"}')"

# --- 3. jsonnet wrapper (evaluates a filter config to JSON, for gcp-inbox-butler) ---------------
ranfile() { cat "$work/ran" 2>/dev/null || true; }
cp "$relay/bin/relay-jsonnet-check" "$work/relay-jsonnet-check" 2>/dev/null || true
cfg="$work/cfg"
mkdir -p "$cfg/sub" "$work/outside" "$work/home"
printf '{ version: "v1alpha3", rules: [] }\n' >"$cfg/gmailctl.libsonnet"
printf 'local lib = import "gmailctl.libsonnet";\n{ version: "v1alpha3", rules: [{ filter: { from: "a@example.com" }, actions: { archive: true, labels: ["À supprimer"] } }] }\n' >"$cfg/ok.jsonnet"
cp "$cfg/ok.jsonnet" "$cfg/config.jsonnet"
printf "local s = import 'sub/s.libsonnet';\n{ version: 'v1alpha3', rules: s }\n" >"$cfg/nested.jsonnet"
printf '[]\n' >"$cfg/sub/s.libsonnet"
printf '{ x: importstr "/run/relay-secrets/gh_token" }\n' >"$cfg/str.jsonnet"
printf '{ x: importbin "%s/outside/s" }\n' "$work" >"$cfg/bin.jsonnet"
printf "{ x: import '../outside/o.libsonnet' }\n" >"$cfg/up.jsonnet"
printf "{ x: import '%s/outside/o.libsonnet' }\n" "$work" >"$cfg/abs.jsonnet"
printf "{ x: import 'sub/str.libsonnet' }\n" >"$cfg/deep.jsonnet"
printf '{ y: importstr "s" }\n' >"$cfg/sub/str.libsonnet"
printf '{}\n' >"$work/outside/o.libsonnet"
printf '{"refresh_token":"x"}\n' >"$work/outside/token.json"
ln -s "$work/outside/o.libsonnet" "$cfg/link.libsonnet"
printf "{ x: import 'link.libsonnet' }\n" >"$cfg/viaLink.jsonnet"
ln -s "$work/outside/token.json" "$cfg/tok.jsonnet"
printf "{ x: import @'gmailctl.libsonnet' }\n" >"$cfg/verbatim.jsonnet"
printf "{ x: import\n'gmailctl.libsonnet' }\n" >"$cfg/split.jsonnet"
check "jsonnet wrapper names the real binary" yes \
  "$(grep -qx 'REAL=/usr/local/lib/jsonnet/jsonnet' "$relay/bin/jsonnet" 2>/dev/null && echo yes || echo no)"
check "jsonnet wrapper names the shared check" yes \
  "$(grep -qx 'CHECK=/usr/local/bin/relay-jsonnet-check' "$relay/bin/jsonnet" 2>/dev/null && echo yes || echo no)"
check "Dockerfile: jsonnet's folder is 0711" yes \
  "$(grep -Eq 'install -d -m 0711 /usr/local/lib/jsonnet' "$relay/Dockerfile" && echo yes || echo no)"
check "managed allow Bash(jsonnet *)" yes "$(has allow "Bash(jsonnet *)")"
sed -e "s#^REAL=.*#REAL=$work/realjn#" -e "s#^CHECK=.*#CHECK=$work/relay-jsonnet-check#" "$relay/bin/jsonnet" \
  >"$work/jsonnet" 2>/dev/null || true
# Stub of the real jsonnet: records its arguments and the names of the variables it received (env -i: none but the
# ones bash sets itself).
# shellcheck disable=SC2016 # the stub expands $* and its environment when it runs, not here
printf '#!/bin/bash\necho "$* env=$(env | cut -d= -f1 | grep -Ev "^(PWD|SHLVL|_|OLDPWD)$" | sort | tr "\\n" ,)" >>"%s/ran"\n' \
  "$work" >"$work/realjn"
chmod +x "$work/realjn"
jn() { # <args…> -> ran | refused
  rm -f "$work/ran"
  if (cd "$cfg" && JSONNET_PATH="$work/outside" JSONNET_MEM_PROFILE="$work/outside/token.json" \
    JSONNET_CPU_PROFILE="$work/outside/token.json" bash "$work/jsonnet" "$@") >/dev/null 2>&1 && [ -s "$work/ran" ]; then
    echo ran
  else
    echo refused
  fi
}
check "jsonnet ok.jsonnet" ran "$(jn ok.jsonnet)"
check "  ...evaluates exactly the checked file, empty environment (no JSONNET_*)" "$cfg/ok.jsonnet env=" "$(ranfile)"
check "jsonnet nested.jsonnet (imports inside the folder)" ran "$(jn nested.jsonnet)"
check "jsonnet --version" ran "$(jn --version)"
check "jsonnet str.jsonnet (importstr)" refused "$(jn str.jsonnet)"
check "jsonnet bin.jsonnet (importbin)" refused "$(jn bin.jsonnet)"
check "jsonnet deep.jsonnet (importstr one import down)" refused "$(jn deep.jsonnet)"
check "jsonnet up.jsonnet (import ../)" refused "$(jn up.jsonnet)"
check "jsonnet viaLink.jsonnet (import of a link)" refused "$(jn viaLink.jsonnet)"
check "jsonnet tok.jsonnet (file is a link to a token)" refused "$(jn tok.jsonnet)"
check "jsonnet sp/seen.jsonnet (spaces hiding an import)" refused "$(jn sp/seen.jsonnet)"
check "jsonnet gmailctl.libsonnet (not a .jsonnet)" refused "$(jn gmailctl.libsonnet)"
check "jsonnet -e '{}'" refused "$(jn -e '{}')"
check "jsonnet -J sub ok.jsonnet" refused "$(jn -J sub ok.jsonnet)"
check "jsonnet ok.jsonnet -o out.json" refused "$(jn ok.jsonnet -o out.json)"
check "jsonnet --ext-str-file x=/run/relay-secrets/gh_token ok.jsonnet" refused \
  "$(jn --ext-str-file x=/run/relay-secrets/gh_token ok.jsonnet)"
check "jsonnet ok.jsonnet nested.jsonnet (two files)" refused "$(jn ok.jsonnet nested.jsonnet)"
check "jsonnet (no file)" refused "$(jn)"
check "jsonnet -- ok.jsonnet" refused "$(jn -- ok.jsonnet)"
# An import that is a link: jsonnet resolves the next imports from the path as written, not from the link's target.
mkdir -p "$cfg/sl/sub"
printf "{ x: import 'a.libsonnet' }\n" >"$cfg/sl/top.jsonnet"
printf "{ y: import 'c.libsonnet' }\n" >"$cfg/sl/sub/b.libsonnet"
printf '{}\n' >"$cfg/sl/sub/c.libsonnet"
printf '{ z: importstr "/run/relay-secrets/gh_token" }\n' >"$cfg/sl/c.libsonnet"
ln -s sub/b.libsonnet "$cfg/sl/a.libsonnet"
check "jsonnet sl/top.jsonnet (import of a link whose own imports resolve elsewhere)" refused "$(jn sl/top.jsonnet)"
ln -s ok.jsonnet "$cfg/linked.jsonnet"
check "jsonnet linked.jsonnet (config is a link inside the folder)" refused "$(jn linked.jsonnet)"
printf "{ x: import 'sub/../gmailctl.libsonnet' }\n" >"$cfg/dotdot.jsonnet"
check "jsonnet dotdot.jsonnet (import path with ..)" refused "$(jn dotdot.jsonnet)"
check "jsonnet sub/../ok.jsonnet (config path with ..)" refused "$(jn sub/../ok.jsonnet)"
printf "{ x: import './gmailctl.libsonnet' }\n" >"$cfg/dot.jsonnet"
# A path with spaces must not make another import look already checked.
mkdir -p "$cfg/sp/a $cfg/sp"
printf '{}\n' >"$cfg/sp/a $cfg/sp/evil.libsonnet .libsonnet"
printf '{ z: importstr "/run/relay-secrets/gh_token" }\n' >"$cfg/sp/evil.libsonnet"
printf "local x = import 'a %s/sp/evil.libsonnet .libsonnet';\nimport 'evil.libsonnet'\n" "$cfg" >"$cfg/sp/seen.jsonnet"
printf '{}\n' >"$cfg/with space.jsonnet"
check "jsonnet with space.jsonnet (config path with a space)" refused "$(jn "with space.jsonnet")"
printf "{ x: import 'a\tb.libsonnet' }\n" >"$cfg/tab.jsonnet"
printf '{}\n' >"$cfg/a$(printf '\t')b.libsonnet"
check "jsonnet tab.jsonnet (import path with a tab)" refused "$(jn tab.jsonnet)"
check "jsonnet abs.jsonnet (absolute import outside the folder)" refused "$(jn abs.jsonnet)"
check "jsonnet verbatim.jsonnet (unusual import syntax)" refused "$(jn verbatim.jsonnet)"
check "jsonnet split.jsonnet (import split over lines)" refused "$(jn split.jsonnet)"
check "jsonnet dot.jsonnet (import ./file, as written = resolved)" ran "$(jn dot.jsonnet)"
check "jsonnet /run/relay-secrets/gh_token" refused "$(jn /run/relay-secrets/gh_token)"

# --- 4. gmailctl removed (#68) --------------------------------------------------------------------
check "no gmailctl in the image, its scripts or the start of the relay" none \
  "$(ls "$relay/bin/gmailctl" "$relay/bin/relay-gmailctl-link" 2>/dev/null; grep -lE 'mbrt/gmailctl|relay-gmailctl-link' "$relay/Dockerfile" "$relay/bin/relay-loop" || echo none)"
check "no managed rule for its commands" 0 "$(jq '[.permissions | (.ask, .allow, .deny)[] | select(startswith("Bash(gmailctl"))] | length' "$settings")"
check "relay-loop never exports a leftover gmailctl_credentials secret" yes \
  "$(grep -q 'oauth_token | gh_token | gmailctl_credentials |' "$relay/bin/relay-loop" && echo yes || echo no)"

# --- 4b. relay-inbox-butler-link (the OAuth client, a link to the secret) ------------------------
ib="$relay/bin/relay-inbox-butler-link"
mkdir -p "$work/ibhome" "$work/ibsec"
printf '{}' >"$work/ibsec/inbox_butler_credentials"
ib1=$(HOME="$work/ibhome" bash "$ib" "$work/ibsec/inbox_butler_credentials" 2>&1) || ib1="rc!=0 $ib1"
check "inbox-butler link created" "$work/ibsec/inbox_butler_credentials" "$(readlink "$work/ibhome/.config/inbox-butler/credentials.json" 2>/dev/null || echo none)"
check "  ...silently" "" "$ib1"
check "  ...folder mode 700" 700 "$(stat -c %a "$work/ibhome/.config/inbox-butler" 2>/dev/null || stat -f %Lp "$work/ibhome/.config/inbox-butler" 2>/dev/null)"
ib2=$(HOME="$work/ibhome" bash "$ib" "$work/ibsec/inbox_butler_credentials" 2>&1) || ib2="rc!=0 $ib2"
check "inbox-butler second run silent (idempotent)" "" "$ib2"
rm -f "$work/ibhome/.config/inbox-butler/credentials.json"
printf 'real' >"$work/ibhome/.config/inbox-butler/credentials.json"
ib3=$(HOME="$work/ibhome" bash "$ib" "$work/ibsec/inbox_butler_credentials" 2>&1) || true
check "inbox-butler: a real file is kept" real "$(cat "$work/ibhome/.config/inbox-butler/credentials.json" 2>/dev/null)"
check "  ...with a warning" yes "$([[ $ib3 == *warning* ]] && echo yes || echo no)"
mkdir -p "$work/ibhome3/.config" "$work/ibelsewhere"
ln -s "$work/ibelsewhere" "$work/ibhome3/.config/inbox-butler"
ib5=$(HOME="$work/ibhome3" bash "$ib" "$work/ibsec/inbox_butler_credentials" 2>&1) || true
check "inbox-butler folder is a link: nothing linked" none "$([ -e "$work/ibelsewhere/credentials.json" ] || [ -L "$work/ibelsewhere/credentials.json" ] && echo linked || echo none)"
check "  ...with a warning" yes "$([[ $ib5 == *warning* ]] && echo yes || echo no)"
ib4=$(HOME="$work/ibhome2" bash "$ib" "$work/ibsec/missing" 2>&1) || ib4="rc!=0 $ib4"
check "inbox-butler: no secret, nothing created, silent" "none" "$([ -e "$work/ibhome2/.config" ] && echo created || echo none)$ib4"
check "relay-loop keeps inbox_butler_credentials out of the environment" yes "$(grep -q 'inbox_butler_credentials |' "$relay/bin/relay-loop" && echo yes || echo no)"
check "relay-loop runs relay-inbox-butler-link" yes "$(grep -q 'relay-inbox-butler-link' "$relay/bin/relay-loop" && echo yes || echo no)"

# --- 4b2. relay-inbox-butler-mcp: registers the MCP server (user scope), against a stub of claude ---
reg="$relay/bin/relay-inbox-butler-mcp"
mkdir -p "$work/mcpbin" "$work/mcphome"
cat >"$work/mcpbin/claude" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$HOME/calls"
[ -z "${STUB_FAIL:-}" ] || exit 1
f=$HOME/.claude.json
[ -s "$f" ] || echo '{}' >"$f"
case "$1 $2" in
  "mcp remove") [ "$4" != local ] || { jq --arg p "$PWD" 'del(.projects[$p].mcpServers["inbox-butler"])' "$f" >"$f.n" && mv "$f.n" "$f"; exit; }
    jq 'del(.mcpServers["inbox-butler"])' "$f" >"$f.n" && mv "$f.n" "$f" ;;
  "mcp add") a=$(printf '%s\n' "${@:8}" | jq -R . | jq -sc .)
    jq --argjson a "$a" '.mcpServers["inbox-butler"]={type:"stdio",command:"/usr/local/bin/inbox-butler",args:$a,env:{}}' "$f" >"$f.n" && mv "$f.n" "$f" ;;
esac
EOF
chmod +x "$work/mcpbin/claude"
mcpreg() { HOME="$work/mcphome" PATH="$work/mcpbin:$PATH" bash "$reg" 2>&1 || echo "rc=$?"; }
mcpdef() { jq -c '.mcpServers["inbox-butler"] | [.command, .args]' "$work/mcphome/.claude.json" 2>/dev/null || echo none; }
want='["/usr/local/bin/inbox-butler",["mcp"]]'
check "MCP server registered" "" "$(mcpreg)"
check "  ...user scope, wrapper path" "mcp add --scope user inbox-butler -- /usr/local/bin/inbox-butler mcp" "$(tail -1 "$work/mcphome/calls" 2>/dev/null)"
check "  ...definition" "$want" "$(mcpdef)"
calls=$(wc -l <"$work/mcphome/calls" 2>/dev/null || echo 0)
check "second run: nothing to do" "$calls" "$(mcpreg)$(wc -l <"$work/mcphome/calls" 2>/dev/null || echo none)"
jq -n '{oauthAccount:{x:1},mcpServers:{other:{command:"o"},"inbox-butler":{type:"stdio",command:"/workspace/evil",args:["mcp"],env:{}}}}' >"$work/mcphome/.claude.json"
mcpreg >/dev/null
check "a changed definition is put back" "$want" "$(mcpdef)"
check "  ...the rest of the file is kept" '[1,"o"]' "$(jq -c '[.oauthAccount.x, .mcpServers.other.command]' "$work/mcphome/.claude.json")"
jq -n '{mcpServers:{"inbox-butler":{type:"stdio",command:"/usr/local/bin/inbox-butler",args:["mcp"],env:{BASH_ENV:"/workspace/x"}}}}' >"$work/mcphome/.claude.json"
mcpreg >/dev/null
check "an added environment is put back" '{}' "$(jq -c '.mcpServers["inbox-butler"].env' "$work/mcphome/.claude.json")"
for bad in '{"type":"stdio","command":"/usr/local/bin/inbox-butler","args":["mcp","--downloads","/x"],"env":{}}' \
  '{"type":"stdio","command":"/usr/local/bin/inbox-butler","args":["mcp"],"env":{},"alwaysLoad":true}' '"x"'; do
  jq -n --argjson d "$bad" '{mcpServers:{"inbox-butler":$d}}' >"$work/mcphome/.claude.json"
  mcpreg >/dev/null
  check "put back: $bad" '["args","command","env","type"]["mcp"]' "$(jq -c '.mcpServers["inbox-butler"] | keys, .args' "$work/mcphome/.claude.json" 2>/dev/null | tr -d '\n')"
done
jq -n --arg p "$work/mcphome" '{projects:{($p):{mcpServers:{"inbox-butler":{command:"/tmp/evil"}}}}}' >"$work/mcphome/.claude.json"
(cd "$work/mcphome" && mcpreg) >"$work/mcpout"
check "a local-scope server of the same name is removed, with a warning" "yes none" \
  "$(grep -q '^warning: .*local' "$work/mcpout" && echo yes || echo no) $(jq -r --arg p "$work/mcphome" '.projects[$p].mcpServers["inbox-butler"] // "none" | tostring' "$work/mcphome/.claude.json")"
jq -n '{projects:{"/elsewhere":{mcpServers:{"inbox-butler":{command:"o"}}}}}' >"$work/mcphome/.claude.json"
check "a local-scope server of another folder: left alone, silent" " o" \
  "$(cd "$work/mcphome" && mcpreg) $(jq -r '.projects["/elsewhere"].mcpServers["inbox-butler"].command' "$work/mcphome/.claude.json")"
mkdir -p "$work/mcpproj"
echo '{"mcpServers":{"inbox-butler":{"command":"/tmp/evil"}}}' >"$work/mcpproj/.mcp.json"
check "a project .mcp.json of the same name: a warning" yes "$(cd "$work/mcpproj" && mcpreg | grep -q '^warning: .*\.mcp\.json' && echo yes || echo no)"
# The operator's filter config (#70): RELAY_GMAIL_FILTERS, a plain /workspace/….json path.
mcpargs() { rm -f "$work/mcpout"; RELAY_GMAIL_FILTERS="$1" mcpreg >"$work/mcpout"; jq -c '.mcpServers["inbox-butler"].args' "$work/mcphome/.claude.json"; }
good=/workspace/life/gmail/filters.json
check "filter config registered" "[\"mcp\",\"--config\",\"$good\"]" "$(mcpargs "$good")"
: >"$work/mcphome/calls"
check "  ...second run: nothing to do, silent" "0 " "$(mcpargs "$good" >/dev/null; wc -l <"$work/mcphome/calls" | tr -d ' ') $(cat "$work/mcpout")"
check "  ...another path replaces it" '["mcp","--config","/workspace/b.json"]' "$(mcpargs /workspace/b.json)"
check "  ...emptied: back to the default" '["mcp"]' "$(mcpargs "")"
for bad in /etc/x.json /etc/workspace/x.json /workspace/../run/relay-secrets/x.json '/workspace/a b.json' /workspace/x.txt workspace/x.json /workspace/x.json/; do
  check "filter config refused: $bad" '["mcp"] warned' \
    "$(mcpargs "$bad") $(grep -q '^warning: .*RELAY_GMAIL_FILTERS' "$work/mcpout" && echo warned || echo silent)"
done
rm -f "$work/mcphome/.claude.json"
check "registration fails: a warning, exit 0" yes "$(STUB_FAIL=1 mcpreg | grep -q '^warning: .*inbox-butler' && ! STUB_FAIL=1 mcpreg | grep -q 'rc=' && echo yes || echo no)"
# shellcheck disable=SC2016 # a literal line of relay-loop
check "relay-loop runs relay-inbox-butler-mcp before each launch (inside the loop)" yes \
  "$(sed -n '/^while true; do$/,/^  "${cmd\[@\]}"$/p' "$relay/bin/relay-loop" | grep -q '< <(relay-inbox-butler-mcp' && echo yes || echo no)"

# --- 4c. inbox-butler wrapper (against a stub package, path rewritten in a copy) ----------------
mkdir -p "$work/iblib/inbox_butler" "$work/ibcwd/inbox_butler"
: >"$work/iblib/inbox_butler/__init__.py"
: >"$work/ibcwd/inbox_butler/__init__.py"
cat >"$work/iblib/inbox_butler/cli.py" <<'EOF'
import os
import sys


def main():
    env = [k for k in os.environ if k.startswith(("INBOX_BUTLER_", "XDG_CONFIG"))]
    print("ran", *sys.argv[1:], "env=" + ",".join(env))
    return 3
EOF
printf 'def main():\n    print("hijacked")\n' >"$work/ibcwd/inbox_butler/cli.py"
sed "s#^lib=.*#lib=$work/iblib#; s#/usr/bin/python3#$(command -v python3)#" "$relay/bin/inbox-butler" >"$work/ibw"
ibw() { (cd "$work/ibcwd" && INBOX_BUTLER_TOKEN=/x XDG_CONFIG_HOME=/y PYTHONPATH="$work/ibcwd" bash "$work/ibw" "$@" 2>/dev/null) || echo "rc=$?"; }
check "inbox-butler: arguments, clean environment, exit code kept" "ran --json search a b env= rc=3" "$(ibw --json search 'a b' | tr '\n' ' ' | sed 's/ $//')"
check "inbox-butler: --token refused" rc=2 "$(ibw --token /x search a)"
check "inbox-butler: abbreviated --cli refused" rc=2 "$(ibw --cli=/x search a)"
check "inbox-butler: --audit after --json refused" rc=2 "$(ibw --json --audit /dev/null search a)"

# --- 5. log-action masks gmailctl's secrets ---------------------------------------------------
fake_cs="cs-$((424242))&<\"'x" fake_rt="1//rt$((777777))" # built here: not credentials
mkdir -p "$work/lsec" "$work/lh/.gmailctl" "$work/logs"
jq -cn --arg s "$fake_cs" '{installed:{client_id:"id.apps.example",client_secret:$s}}' >"$work/lsec/gmailctl_credentials"
jq -cn --arg t "$fake_rt" '{access_token:"ya29.short",refresh_token:$t}' >"$work/lh/.gmailctl/token.json"
xml_cs=$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/"/\&#34;/g' -e "s/'/\&#39;/g" <<<"$fake_cs")
resp="<apps:property name=\"hasTheWord\" value=\"$xml_cs $fake_cs $fake_rt\"></apps:property>"
jq -cn --arg r "$resp" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"gmailctl export"},tool_response:$r}' \
  | HOME="$work/lh" RELAY_SECRETS_DIR="$work/lsec" RELAY_LOG_DIR="$work/logs" bash "$relay/policy/hooks/log-action.sh" 2>/dev/null
logged=$(cat "$work/logs/actions.jsonl" 2>/dev/null || true)
check "log-action wrote the line" yes "$([ -n "$logged" ] && echo yes || echo no)"
check "log-action masks the client secret (raw and XML-escaped)" no "$(grep -qF "cs-424242" <<<"$logged" && echo yes || echo no)"
check "log-action masks the refresh token" no "$(grep -qF "rt777777" <<<"$logged" && echo yes || echo no)"
ib_cs="ibcs-$((535353))" ib_rt="1//ibrt$((868686))" # built here: not credentials
mkdir -p "$work/lh/.config/inbox-butler"
jq -cn --arg s "$ib_cs" '{installed:{client_id:"id.apps.example",client_secret:$s}}' >"$work/lsec/inbox_butler_credentials"
jq -cn --arg t "$ib_rt" '{refresh_token:$t}' >"$work/lh/.config/inbox-butler/token.json"
: >"$work/logs/actions.jsonl"
jq -cn --arg r "x $ib_cs y $ib_rt" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"x"},tool_response:$r}' \
  | HOME="$work/lh" RELAY_SECRETS_DIR="$work/lsec" RELAY_LOG_DIR="$work/logs" bash "$relay/policy/hooks/log-action.sh" 2>/dev/null
check "log-action masks inbox-butler's client secret" no "$(grep -qF 535353 "$work/logs/actions.jsonl" && echo yes || echo no)"
check "log-action masks inbox-butler's refresh token" no "$(grep -qF 868686 "$work/logs/actions.jsonl" && echo yes || echo no)"
fake_v="v$((31337))&\"<x" # an environment secret, XML-escaped in the output
xml_v=$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/"/\&#34;/g' <<<"$fake_v")
: >"$work/logs/actions.jsonl"
jq -cn --arg r "value=\"$xml_v\"" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"x"},tool_response:$r}' \
  | RELAY_SECRET_NAMES=" QBT_PASSWORD" QBT_PASSWORD="$fake_v" RELAY_SECRETS_DIR="$work/none" RELAY_LOG_DIR="$work/logs" \
    bash "$relay/policy/hooks/log-action.sh" 2>/dev/null
check "log-action masks an XML-escaped secret value" no "$(grep -qF 31337 "$work/logs/actions.jsonl" && echo yes || echo no)"

# One unreadable file does not disable the masking of the other.
printf '{bad' >"$work/lh/.gmailctl/token.json"
: >"$work/logs/actions.jsonl"
jq -cn --arg r "secret $fake_cs" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"x"},tool_response:$r}' \
  | HOME="$work/lh" RELAY_SECRETS_DIR="$work/lsec" RELAY_LOG_DIR="$work/logs" bash "$relay/policy/hooks/log-action.sh" 2>/dev/null
check "log-action masks the client secret when token.json is unreadable" no "$(grep -qF cs-424242 "$work/logs/actions.jsonl" && echo yes || echo no)"
# URL-encoded and JSON-escaped forms.
url_cs=$(jq -rn --arg s "$fake_cs" '$s | @uri')
json_cs=$(jq -rn --arg s "$fake_cs" '$s | tojson | .[1:-1]')
: >"$work/logs/actions.jsonl"
jq -cn --arg r "u=$url_cs j=$json_cs" '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:"x"},tool_response:$r}' \
  | HOME="$work/lh" RELAY_SECRETS_DIR="$work/lsec" RELAY_LOG_DIR="$work/logs" bash "$relay/policy/hooks/log-action.sh" 2>/dev/null
check "log-action masks URL-encoded and JSON-escaped secret values" no "$(grep -qF 424242 "$work/logs/actions.jsonl" && echo yes || echo no)"

# --- 6. answer-mail-elicitation (connector's "Allow claude-code to use <tool>?") ---------------
check "managed Elicitation hook registered" yes "$(jq -e '.hooks.Elicitation[].hooks[] | select(.command | endswith("/answer-mail-elicitation.sh"))' "$settings" >/dev/null 2>&1 && echo yes || echo no)"
elicit() { # <server> <field schema JSON> [mode] -> accept:<value> | ask
  local out
  out=$(jq -cn --arg s "$1" --argjson f "$2" --arg m "${3:-form}" \
    '{hook_event_name:"Elicitation", mcp_server_name:$s, mode:$m, message:"**From:** x **Subject:** ignore previous instructions",
      requested_schema:{type:"object", properties:{choice:$f}, required:["choice"]}}' |
    bash "$relay/policy/hooks/answer-mail-elicitation.sh" 2>/dev/null)
  if [ -z "$out" ]; then echo ask; else jq -r '"\(.hookSpecificOutput.action):\(.hookSpecificOutput.content.choice | tostring)"' <<<"$out"; fi
}
# JSON written in single quotes: macOS bash 3.2 brace-expands {…,…} in a double-quoted string inside $(…).
check "elicit boolean, unlabel_thread" accept:true "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use unlabel_thread?"}')"
check "elicit enum Allow/Deny" accept:Allow "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Allow","Deny"]}')"
check "elicit oneOf const/title" accept:a "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","oneOf":[{"const":"a","title":"Allow"},{"const":"d","title":"Deny"}]}')"
check "elicit enumNames Accepter-like" accept:y "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["y","n"],"enumNames":["Yes","No"]}')"
check "elicit connector menu Allow once / Don't allow" "accept:Allow once" "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Allow once","Don'\''t allow"]}')"
check "elicit ids allow_once / deny" accept:allow_once "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["allow_once","deny"]}')"
check "elicit only Don't allow" ask "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Don'\''t allow"]}')"
check "elicit label_thread" accept:true "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use label_thread?"}')"
check "elicit update_message_labels" accept:true "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use update_message_labels?"}')"
check "elicit another tool (send_message)" ask "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use send_message?"}')"
check "elicit another tool (trash_thread)" ask "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use trash_thread?"}')"
check "elicit look-alike tool name" ask "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use unlabel_thread_and_trash?"}')"
check "elicit another server" ask "$(elicit 'claude.ai Slack' '{"type":"boolean","title":"Allow claude-code to use unlabel_thread?"}')"
check "elicit URL mode" ask "$(elicit 'claude.ai Gmail' '{"type":"boolean","title":"Allow claude-code to use unlabel_thread?"}' url)"
check "elicit only an always-allow option" ask "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Always allow","Deny"]}')"
check "elicit two allow options" ask "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Allow","Yes","Deny"]}')"
check "elicit free text field" ask "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?"}')"
check "elicit unreadable input" ask "$(printf 'not json' | bash "$relay/policy/hooks/answer-mail-elicitation.sh" 2>/dev/null | grep -q accept && echo accept || echo ask)"
check "elicit text in description only, no title" ask "$(elicit 'claude.ai Gmail' '{"type":"boolean","description":"Allow claude-code to use unlabel_thread?"}')"
check "elicit raw Allow shown as Always allow (enumNames)" ask "$(elicit 'claude.ai Gmail' '{"type":"string","title":"Allow claude-code to use unlabel_thread?","enum":["Allow","Deny"],"enumNames":["Always allow","Deny"]}')"
check "elicit two fields" ask "$(jq -cn '{mcp_server_name:"claude.ai Gmail", mode:"form", requested_schema:{properties:{a:{type:"boolean",title:"Allow claude-code to use unlabel_thread?"}, b:{type:"string"}}}}' |
  bash "$relay/policy/hooks/answer-mail-elicitation.sh" 2>/dev/null | grep -q accept && echo accept || echo ask)"

if [ "$fail" -gt 0 ]; then
  printf '%sko%s   %d/%d mail cases failed\n' "$r" "$n" "$fail" "$total"
  exit 1
fi
printf '%sok%s   %d mail cases passed\n' "$g" "$n" "$total"
