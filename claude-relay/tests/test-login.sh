#!/usr/bin/env bash
# claude.ai login of the relay (issue #23): the refresh token has a hard lifetime (~30 days), then only a new
# `claude auth login` restores the relay.
#   1. bin/relay-login-status reads the expiry from .credentials.json (timestamps only) and says ok / expiring /
#      ended / missing.
#   2. bin/relay-login-watch --once sends one alert per threshold (3 days, 1 day, ended), never twice.
#   3. bin/relay-alert logs the alert and posts it to Slack only with a bot token, never on a command line.
# jq required. RELAY_NOW_MS fixes the clock.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
bin="$here/../bin"
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then g=$'\e[32m'; r=$'\e[31m'; n=$'\e[0m'; else g=; r=; n=; fi
fail=0 total=0
check() { # <description> <expected> <got>
  total=$((total + 1))
  if [ "$2" = "$3" ]; then
    printf '%sok%s   %s\n' "$g" "$n" "$1"
  else
    printf '%sko%s   %s: expected [%s], got [%s]\n' "$r" "$n" "$1" "$2" "$3"
    fail=$((fail + 1))
  fi
}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

day=86400000
now=1800000000000
export RELAY_NOW_MS=$now
creds() { # <file> <jq filter building the file>
  jq -n "$2" >"$1"
}
status() { # <file> -> "<output> rc=<rc>"
  local out rc=0
  out=$("$bin/relay-login-status" "$1" 2>&1) || rc=$?
  printf '%s rc=%s' "$out" "$rc"
}

# --- 1. relay-login-status ---------------------------------------------------------------------
creds "$work/ok.json" "{claudeAiOauth: {accessToken: \"SECRET-A\", refreshToken: \"SECRET-R\", expiresAt: $now, refreshTokenExpiresAt: $((now + 20 * day + 5))}}"
check "20 days left" "ok 20 rc=0" "$(status "$work/ok.json")"
creds "$work/e3.json" "{claudeAiOauth: {refreshToken: \"SECRET-R\", refreshTokenExpiresAt: $((now + 3 * day - 1))}}"
check "under 3 days: expiring 2" "expiring 2 rc=0" "$(status "$work/e3.json")"
creds "$work/e3b.json" "{claudeAiOauth: {refreshToken: \"SECRET-R\", refreshTokenExpiresAt: $((now + 3 * day))}}"
check "exactly 3 days: expiring 3" "expiring 3 rc=0" "$(status "$work/e3b.json")"
creds "$work/e0.json" "{claudeAiOauth: {refreshToken: \"SECRET-R\", refreshTokenExpiresAt: $((now + 1000))}}"
check "minutes left: expiring 0" "expiring 0 rc=0" "$(status "$work/e0.json")"
creds "$work/past.json" "{claudeAiOauth: {refreshToken: \"SECRET-R\", refreshTokenExpiresAt: $((now - 1))}}"
check "refresh token past: ended" "ended expired rc=1" "$(status "$work/past.json")"
creds "$work/le.json" "{claudeAiOauth: {refreshTokenExpiresAt: 0, expiresAt: 0, loginEnded: \"time_limit\"}}"
check "loginEnded in claudeAiOauth: ended" "ended time_limit rc=1" "$(status "$work/le.json")"
creds "$work/le2.json" "{loginEnded: \"revoked\", claudeAiOauth: {refreshToken: \"SECRET-R\", refreshTokenExpiresAt: $((now + 20 * day))}}"
check "loginEnded at top level wins over a future expiry" "ended revoked rc=1" "$(status "$work/le2.json")"
creds "$work/nofield.json" "{claudeAiOauth: {accessToken: \"SECRET-A\"}}"
creds "$work/cleared.json" "{claudeAiOauth: {accessToken: \"\", refreshToken: \"\", expiresAt: 0, refreshTokenExpiresAt: $((now + 20 * day))}}"
check "tokens cleared by a failed refresh (revoked), future expiry kept: ended" "ended cleared rc=1" "$(status "$work/cleared.json")"
creds "$work/cleared2.json" "{claudeAiOauth: {expiresAt: 0, refreshTokenExpiresAt: $((now + 20 * day))}}"
check "tokens removed, future expiry kept: ended" "ended cleared rc=1" "$(status "$work/cleared2.json")"
check "no expiry field: unknown, not an error" "ok unknown rc=0" "$(status "$work/nofield.json")"
check "no file: missing" "missing rc=1" "$(status "$work/none.json")"
printf 'not json' >"$work/bad.json"
check "unreadable JSON: missing" "missing rc=1" "$(status "$work/bad.json")"
out=$("$bin/relay-login-status" "$work/ok.json" 2>&1; "$bin/relay-login-status" "$work/le.json" 2>&1 || true)
check "never prints a token" "0" "$(grep -c SECRET <<<"$out" || true)"

# --- 2. relay-login-watch --once ---------------------------------------------------------------
export RELAY_ALERT_CMD="$work/alert-stub"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/alerts"\n' "$work" >"$RELAY_ALERT_CMD"
chmod +x "$RELAY_ALERT_CMD"
export RELAY_LOGIN_ALERT_DIR="$work/state"
watch() { # <creds> <clock ms> -> number of alerts so far
  RELAY_CREDS="$1" RELAY_NOW_MS="$2" "$bin/relay-login-watch" --once >/dev/null 2>&1 || true
  if [ -f "$work/alerts" ]; then wc -l <"$work/alerts" | tr -d ' '; else echo 0; fi
}
x=$((now + 20 * day + 5)) # end of the login in ok.json
check "20 days left: no alert" "0" "$(watch "$work/ok.json" "$now")"
check "missing file: no alert (no login yet is relay-loop's message)" "0" "$(watch "$work/none.json" "$now")"
check "3 days left: one alert" "1" "$(watch "$work/ok.json" $((x - 3 * day)))"
check "2 days left, same login: still one" "1" "$(watch "$work/ok.json" $((x - 2 * day)))"
check "the alert names the re-login command" "1" "$(grep -c 'claude auth login' "$work/alerts" || true)"
check "under 1 day: a second alert" "2" "$(watch "$work/ok.json" $((x - 1000)))"
check "under 1 day again: still two" "2" "$(watch "$work/ok.json" $((x - 500)))"
check "past the end: a third alert" "3" "$(watch "$work/ok.json" $((x + 1)))"
check "past the end again: still three" "3" "$(watch "$work/ok.json" $((x + day)))"
y=$((x + 30 * day))
creds "$work/l2.json" "{claudeAiOauth: {accessToken: \"SECRET-A\", refreshToken: \"SECRET-R2\", refreshTokenExpiresAt: $y}}"
check "re-login (30 days left): no alert" "3" "$(watch "$work/l2.json" $((x + 1)))"
check "new login, 3 days left: alerts again" "4" "$(watch "$work/l2.json" $((y - 3 * day)))"
z=$((y + 30 * day))
creds "$work/l3.json" "{claudeAiOauth: {refreshToken: \"SECRET-R3\", refreshTokenExpiresAt: $z}}"
check "a new login seen first under 3 days (no ok check between): alerts again" "5" "$(watch "$work/l3.json" $((z - 2 * day)))"
check "same login again: still five" "5" "$(watch "$work/l3.json" $((z - 2 * day + 1000)))"
creds "$work/l3r.json" "{claudeAiOauth: {accessToken: \"\", refreshToken: \"\", expiresAt: 0, refreshTokenExpiresAt: $z}}"
check "same login revoked (tokens cleared): ended alert" "6" "$(watch "$work/l3r.json" $((z - 2 * day + 2000)))"

unset RELAY_ALERT_CMD
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s/alerts2"\nexit 2\n' "$work" >"$work/alert-logonly"
chmod +x "$work/alert-logonly"
rm -rf "$work/state"
RELAY_ALERT_CMD="$work/alert-logonly" RELAY_CREDS="$work/e3b.json" "$bin/relay-login-watch" --once >/dev/null 2>&1 || true
RELAY_ALERT_CMD="$work/alert-logonly" RELAY_CREDS="$work/e3b.json" "$bin/relay-login-watch" --once >/dev/null 2>&1 || true
check "alert logged only (no Slack): not marked sent, retried next check" "2" "$(wc -l <"$work/alerts2" | tr -d ' ')"

# --- 3. relay-alert ----------------------------------------------------------------------------
unset RELAY_ALERT_CMD
mkdir -p "$work/fakebin"
cat >"$work/fakebin/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$work/curl-args"
cat >>"$work/curl-stdin"
printf '{"ok":true}'
EOF
chmod +x "$work/fakebin/curl"
out=$(env -u SLACK_AGENTS_BOT_TOKEN PATH="$work/fakebin:$PATH" "$bin/relay-alert" "test message" 2>&1) || true
check "no token: logged, nothing posted" "0" "$([ -f "$work/curl-args" ] && wc -l <"$work/curl-args" | tr -d ' ' || echo 0)"
check "no token: says so" "1" "$(grep -c 'no Slack bot token' <<<"$out" || true)"
out=$(env -u SLACK_AGENTS_BOT_TOKEN PATH="$work/fakebin:$PATH" "$bin/relay-alert" "test message" 2>&1) || rc=$?
check "no token: exit 2 (logged only, not delivered)" "2" "${rc:-0}"
out=$(SLACK_AGENTS_BOT_TOKEN=xoxb-SECRET-T PATH="$work/fakebin:$PATH" "$bin/relay-alert" "test message" 2>&1)
check "token: posted once" "1" "$(wc -l <"$work/curl-args" | tr -d ' ')"
check "token never on curl's command line" "0" "$(grep -c SECRET "$work/curl-args" || true)"
check "token given on stdin config" "1" "$(grep -c 'Authorization: Bearer xoxb-SECRET-T' "$work/curl-stdin" || true)"
check "posted to #alerts as syno-butler" "1" "$(grep -c 'alerts.*syno-butler' "$work/curl-stdin" || true)"
check "token never in relay-alert's output" "0" "$(grep -c SECRET <<<"$out" || true)"

echo
if [ "$fail" -eq 0 ]; then
  printf '%sok%s   %d login cases passed\n' "$g" "$n" "$total"
else
  printf '%sko%s   %d/%d login cases failed\n' "$r" "$n" "$fail" "$total"
  exit 1
fi
