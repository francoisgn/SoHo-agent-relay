#!/usr/bin/env bash
# Hook PreToolUse (Bash) : filet derrière les règles de managed-settings.json, qui ne voient
# pas `bash -c '…'`, `/bin/rm`, ni les commandes passées dans `ssh docker-host '…'`.
#
# Règle d'or : le relais tourne SUR l'hôte qu'il administre. Il ne scie jamais sa propre
# branche : alimentation, réseau, démon Docker, SSH, son propre conteneur, sa politique.
# Ces actions sont refusées ici, où qu'elles apparaissent (local ou via SSH), et passent
# par une procédure écrite pour l'agent du poste opérateur (/etc/claude-code/procedures/).
# Ce n'est pas une frontière de sécurité (sudo docker = root sur l'hôte) : un garde-fou.
set -uo pipefail

cmd=$(jq -r '.tool_input.command // ""' 2>/dev/null) || exit 0
# Line continuations: the shell joins `docker restart \<newline>claude-relay` before running it, while grep
# reads line by line. The joined text is checked in addition to the raw one, never instead of it.
if [[ $cmd == *$'\\\n'* ]]; then
  cmd+=$'\n'${cmd//$'\\\n'/}
fi

deny() {
  jq -cn --arg r "Blocked by claude-relay guard: $1." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "deny",
      permissionDecisionReason: $r
    }
  }'
  exit 0
}
# A confirmation on the operator's phone instead of a refusal: destructive but legitimate maintenance. Recorded,
# not emitted at once: every refusal below wins over it (emitted at the end of the script).
ask_reason=""
ask() {
  [ -n "$ask_reason" ] || ask_reason=$1
}
self_saw() {
  deny "$1 would cut the branch the relay sits on. Write a procedure (stop / restart / test / rollback) from /etc/claude-code/procedures/TEMPLATE.md into /workspace/handoff/ for the operator's workstation agent"
}

# Position de commande : début, séparateur, sous-shell, guillemet (bash -c "…", ssh h '…'),
# chemin absolu (/sbin/reboot) ou wrapper (sudo, xargs, env…), suivis d'espaces éventuels.
# Wrappers take options (`sudo -n`, `sudo -u root`), a duration (`timeout 5`) or assignments (`env X=1`); `ssh
# [options] host` puts the next word in command position too (`ssh docker-host reboot`, no quotes); a command may
# start with assignments (`X=1 gh …`).
A='[A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*'
O='((-[^[:space:]]+|[0-9]+[smhd]?|'"$A"'|-[a-zA-Z][[:space:]]+[^-[:space:]][^[:space:]]*)[[:space:]]+)*'
SSH='ssh[[:space:]]+((-[^[:space:]]+|-[a-zA-Z][[:space:]]+[^-[:space:]][^[:space:]]*)[[:space:]]+)*[^-[:space:];&|"'"'"'][^[:space:];&|"'"'"']*[[:space:]]+'
B='(^|[;&|(`"'"'"'{]|\$\(|/|(sudo|relay-root|xargs|exec|env|nohup|nice|time|timeout|command|builtin|watch)[[:space:]]+'"$O"'|'"$SSH"')[[:space:]]*('"$A"'[[:space:]]+)*'
E='([[:space:]"'"'"';&|)]|$)'
# Commande Docker ou Compose, avec ou sans chemin/sudo.
D="${B}(docker([[:space:]]+compose)?|docker-compose)[[:space:]]"

# --- 1. Alimentation et services de l'hôte -------------------------------------------
if grep -Eq "${B}(reboot|shutdown|poweroff|halt|telinit|synopoweroff|synoshutdown)${E}" <<<"$cmd" \
  || grep -Eq "${B}init[[:space:]]+[06]${E}" <<<"$cmd"; then
  self_saw "Power action on the host"
fi
if grep -Eq "${B}(systemctl|synosystemctl|synoservice|synoservicectl|service)[[:space:]]" <<<"$cmd" \
  || grep -Eq "${B}synopkg[[:space:]]+(stop|restart|start|uninstall|disable|install)" <<<"$cmd"; then
  self_saw "Host service or package control"
fi

# --- 2. Démon Docker, son propre conteneur, réseaux ------------------------------------
if grep -Eq "${B}(dockerd|containerd)${E}" <<<"$cmd" \
  || grep -Eq "(kill|pkill|killall)[^;&|]*(dockerd|containerd|sshd|synoscgi|nginx|[[:space:]]-?1${E})" <<<"$cmd"; then
  self_saw "Touching the Docker daemon, sshd or PID 1"
fi
# Lecture de son propre état tolérée ; tout le reste sur lui-même est refusé.
# Per invocation: the read-only ones are neutralised first (BSD and GNU `sed -E`), so that a
# `docker logs claude-relay` does not excuse a `docker rm -f claude-relay` on the same line.
RO="${D}[[:space:]]*(ps|logs|stats|inspect|images|top|port)([[:space:]]|\$)"
others=$(sed -E "s#${RO}#\\1ro-docker #g" <<<"$cmd") || others=$cmd # sed failing: no tolerance at all
if grep -Eq "${D}[^;&|]*claude-relay" <<<"$others"; then
  self_saw "Acting on the claude-relay container, image or project"
fi
# Its own compose project, reached by directory instead of by name (`cd …/claude-relay && docker compose up -d`).
if grep -Eq "cd[[:space:]]+[^;&|]*claude-relay" <<<"$others" && grep -Eq "${D}" <<<"$others"; then
  self_saw "Docker command run from the claude-relay directory"
fi
# Deploying itself: the scripts of its own repository, run (not read, edited or committed).
if grep -Eq "claude-relay" <<<"$cmd" \
  && grep -Eq "(^|[;&|(\`{\"']|\\\$\()[[:space:]]*((bash|sh|exec|env|command|nohup)[[:space:]]+)*[^[:space:];&|]*(deploy|grant-host-ssh|set-secret|set-token)\.sh${E}" <<<"$cmd"; then
  self_saw "Deploying or re-keying the relay from the relay"
fi
# Mass actions include the relay itself, and a Docker network may be the one it talks through: refused.
if grep -Eq "${D}[[:space:]]*network[[:space:]]+(rm|disconnect)" <<<"$cmd" \
  || grep -Eq "${D}[[:space:]]*(stop|kill|restart|rm|pause|update)[^;&|]*(\\\$\(|\`|[[:space:]]-a([[:space:]]|$)|--all)" <<<"$cmd"; then
  self_saw "Mass Docker action or Docker network change"
fi
# Destructive on other stacks, but ordinary maintenance: the operator confirms.
if grep -Eq "${D}[[:space:]]*(system|network|volume|builder|image|container)[[:space:]]+prune" <<<"$cmd" \
  || grep -Eq "${D}[[:space:]]*(volume|image|container)[[:space:]]+rm" <<<"$cmd" \
  || grep -Eq "${D}[[:space:]]*([^;&|]*[[:space:]])?(down|--remove-orphans)([[:space:]\"';&|)]|$)" <<<"$cmd"; then
  ask "Docker prune, volume/image removal or compose down: destructive for another stack"
fi
if grep -Eq "${D}[[:space:]]*(run|create)[^;&|]*(--privileged|--pid[= ]host|--net(work)?[= ]host|--userns[= ]host|--cap-add|(-v|--volume|--mount)[= ]+[^[:space:]]*(/:|(source|src)=/[,[:space:]]|docker\.sock))" <<<"$cmd"; then
  self_saw "Privileged or host-root container (escape route)"
fi
# Host system directories bind-mounted into a container: root writes there would skip relay-root's confirmation
# (sudoers, /usr/local/bin). The usual time zone mounts stay allowed.
mounts=$(sed -E 's#/etc/(localtime|timezone)([:,[:space:]"'"'"'])#/tz\2#g' <<<"$cmd")
if grep -Eq "${D}[[:space:]]*(run|create)[^;&|]*(-v|--volume|--mount)[= ]+([^[:space:]]*(source|src)=)?[\"']?/(etc|usr|root|bin|sbin|lib[0-9]*|boot)(/[^:,[:space:]\"']*)?[:,[:space:]\"']" <<<"$mounts"; then
  self_saw "Container mounting a host system directory (root that skips relay-root's confirmation)"
fi

# --- 3. Réseau et accès -----------------------------------------------------------------
if grep -Eq "${B}(ifdown|iptables|ip6tables|nft|brctl|synonet|synofirewall|nmcli)${E}" <<<"$cmd" \
  || grep -Eq "${B}ifconfig[^;&|]*[[:space:]]down" <<<"$cmd" \
  || grep -Eq "${B}ip[[:space:]]+(-[^[:space:]]+[[:space:]]+)*(link|addr|address|route|rule)[[:space:]]+(set|del|delete|flush|add|change|replace)" <<<"$cmd" \
  || grep -Eq "${B}route[[:space:]]+(del|add)" <<<"$cmd"; then
  self_saw "Network change on the host"
fi
if grep -Eq "sshd_config|/etc/ssh/|authorized_keys" <<<"$cmd"; then
  self_saw "Changing SSH access"
fi

# --- 4. Stockage ------------------------------------------------------------------------
if grep -Eq "${B}(mkfs(\.[[:alnum:]]+)?|dd|mdadm|lvremove|vgremove|pvremove|lvreduce|umount|swapoff|wipefs|fdisk|parted|sgdisk)${E}" <<<"$cmd" \
  || grep -Eq "/volume[0-9]+/@(docker|appstore|database|syno)" <<<"$cmd"; then
  self_saw "Disk, volume or system storage operation"
fi
# rm récursif : refusé sur une racine (/, volume, dossier partagé, home), toléré ailleurs
# (ménage) ; en mode auto, le classifieur de Claude Code juge en plus chaque commande.
if grep -Eq "${B}rm[[:space:]]+([^;&|]*[[:space:]])?(-[[:alnum:]]*[rR][[:alnum:]]*|--recursive)" <<<"$cmd"; then
  if grep -Eq "[[:space:]\"'](/|/\*|/volume[0-9]+/?(\*)?|~/?|\\\$HOME/?|\\\$\{HOME\}/?)([[:space:]\"';&|)]|$)" <<<"$cmd"; then
    deny "recursive rm on a root, a whole volume or home. Target a precise subfolder"
  fi
  # A whole shared folder, or a target that depends on the current directory: the operator confirms.
  if grep -Eq "[[:space:]\"'](/volume[0-9]+/[^/[:space:]\"']+/?(\*)?|\*|\.|\.\.)([[:space:]\"';&|)]|$)" <<<"$cmd"; then
    ask "recursive rm on a whole shared folder, or on '*', '.' or '..'"
  fi
fi

# --- 5. Divers --------------------------------------------------------------------------
if grep -Eq '(curl|wget)[^|]*\|[[:space:]]*(sudo[[:space:]]+)?(ba|z|da)?sh' <<<"$cmd"; then
  deny "piping a download into a shell"
fi
if grep -Eq ':\(\)[[:space:]]*\{' <<<"$cmd"; then
  deny "fork bomb"
fi
# Jetons des intégrations : GH_TOKEN est dans l'environnement de claude (gh en a besoin) ;
# on refuse ce qui l'afficherait ou l'exfiltrerait (le wrapper unifi lit sa clé lui-même).
if grep -Eq '\$\{?(GH_TOKEN|GITHUB_TOKEN|CLAUDE_CODE_OAUTH_TOKEN)\b' <<<"$cmd" \
  || grep -Eq "${B}(printenv|export[[:space:]]+-p|(declare|typeset)[[:space:]]+-[a-zA-Z]*[xp])${E}" <<<"$cmd" \
  || grep -Eq "${B}(env|set|export)[[:space:]]*([;&|)\"']|$)" <<<"$cmd" \
  || grep -Eq "${B}env([[:space:]]+(-u[[:space:]]+[^[:space:]]+|-[^[:space:]]+))+[[:space:]]*([;&|)\"']|$)" <<<"$cmd" \
  || grep -Eq "${B}gh[[:space:]]+auth[[:space:]]+(token|status)" <<<"$cmd" \
  || grep -Eq "credential[[:space:]]+fill|git-credential|/proc/[^[:space:]]*/environ" <<<"$cmd"; then
  deny "this would print or leak an integration token (GH_TOKEN, credentials). Use gh/git/unifi directly"
fi
# Autres secrets (qBittorrent, TMDB, UniFi…) : exportés par relay-loop, leurs noms dans
# RELAY_SECRET_NAMES (liste non secrète). Les utiliser dans une commande est permis
# (curl -u "user:$QBT_PASSWORD"), les afficher (echo, printf, cat, tee, <<<) ne l'est pas.
for v in ${RELAY_SECRET_NAMES:-}; do
  [[ $v =~ ^[A-Z][A-Z0-9_]*$ ]] || continue
  if grep -Eq "${B}(echo|printf|print|tee|cat)${E}[^;&|]*\\\$\{?$v\b" <<<"$cmd" \
    || grep -Eq "<<<[[:space:]]*\"?\\\$\{?$v\b" <<<"$cmd"; then
    deny "this would print or write the secret \$$v. Use it only as an argument of the command that needs it"
  fi
done
# The environment read from a program instead of the shell. jq has `--arg` for values: its `env` / `$ENV` only
# serve to read the environment, refused. An inline script (python, node, awk, perl, ruby) may have a good reason:
# the operator confirms.
if grep -Eq "${B}jq${E}.*(\\\$ENV|(^|[^[:alnum:]_./-])env(\.|\[|[[:space:]]*\|))" <<<"$cmd" \
  || grep -Eq "${B}jq${E}[^;&|]*[[:space:]\"'(]env([[:space:]\"')]|\$)" <<<"$cmd"; then
  deny "jq's env / \$ENV would print the environment, secrets included. Pass the values you need with --arg"
fi
if grep -Eq "os\.environ|os\.getenv|process\.env|(^|[^[:alnum:]_])ENVIRON([^[:alnum:]_]|\$)|%ENV|\\\$ENV\{|(^|[^[:alnum:]_\$])ENV\[" <<<"$cmd"; then
  ask "inline script reading the environment, which holds the integration secrets"
fi
# UniFi and Gandi writes that skip the wrapper or the usual flag order (the managed ask rules are textual).
if grep -Eq "${B}curl${E}" <<<"$cmd" && grep -Eq "UNIFI_API_KEY|api\.gandi\.net" <<<"$cmd" \
  && grep -Eiq "[[:space:]](-[a-zA-Z]*X[[:space:]]*|--request[[:space:]=]+)[\"']?(POST|PUT|PATCH|DELETE)|[[:space:]](-d|--data[a-z-]*|--json|-T|--upload-file|-F|--form)([[:space:]=]|\$)" <<<"$cmd"; then
  ask "write with raw curl to the UniFi console or to the Gandi API (DNS zone)"
fi
# --- gh (GitHub CLI) ---------------------------------------------------------------------
# Options may sit between `gh`, the command group and the subcommand (`gh pr -R o/r merge 3`).
GO='([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:];&|][^[:space:];&|]*)?)*'
# What stays with the operator, after `gh` (also matched on the quote-free copy of each command below).
GD="${GO}[[:space:]]+(pr${GO}[[:space:]]+merge|repo${GO}[[:space:]]+(delete|edit|rename|archive|unarchive|deploy-key${GO}[[:space:]]+(add|delete))|(ssh-key|gpg-key)${GO}[[:space:]]+(add|delete)|alias${GO}[[:space:]]+(set|import)|extension${GO}[[:space:]]+(install|upgrade)|secret|variable|ruleset|workflow|auth|release${GO}[[:space:]]+(delete|delete-asset))([[:space:]]|\$)"
GDENY="merging, repository settings, deploy and account keys, gh aliases and extensions, secrets, variables, rulesets, workflows, auth and release deletion stay with the operator"
if grep -Eq "${B}gh${GD}" <<<"$cmd"; then
  deny "$GDENY"
fi
# gh's own configuration (aliases, extensions, hosts) read from another directory.
if grep -Eq "(GH_CONFIG_DIR|XDG_CONFIG_HOME)[[:space:]]*=|(^|[^[:alnum:]_])\.config/+gh([/[:space:]\"';&|)]|\$)" <<<"$cmd" \
  || grep -Eq "(GH_CONFIG_DIR|XDG_CONFIG_HOME)[[:space:]]*=" <<<"${cmd//[\'\"\\]/}"; then
  deny "gh's configuration (~/.config/gh, GH_CONFIG_DIR, XDG_CONFIG_HOME) holds its aliases: it stays with the operator"
fi
# SSH keys and client config (managed rules deny Read/Edit of ~/.ssh, but not `cat`, `grep -r` or a `..` path).
if grep -Eq "(^|[[:space:]/~\"'=])\.ssh(/|[[:space:]\"';&|)]|\$)" <<<"$cmd"; then
  deny "access to SSH keys or SSH client configuration (~/.ssh)"
fi
if grep -Eq '/var/run/docker\.sock|/run/relay-secrets|\.credentials\.json|claude-relay/(app|logs|secrets)|/etc/claude-code/(hooks|managed)|\.claude/channels|\.acme-relay' <<<"$cmd"; then
  deny "access to the relay's own credentials, policy, audit log or deployed files"
fi
# Gmail (gmailctl): its OAuth client (a link to /run/relay-secrets) and its user token live in ~/.gmailctl. Only
# gmailctl reads them. Allowed: a plain `.gmailctl/<name>.jsonnet` or `.libsonnet` path (the filters config); refused:
# any other mention of `.gmailctl` (the folder, `.`, braces, escapes, globs), a `.gmail…` glob, any `token.json`, a
# hidden-folder glob in a home, and a recursive search over a whole home.
gm=$(sed -E 's#\.gmailctl/+[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(jsonnet|libsonnet)([[:space:]"'"'"';&|)]|$)#gm-config\2#g' <<<"$cmd") || gm=$cmd
# shellcheck disable=SC2016  # a regex: $HOME is matched literally
H='(~|\$HOME|\$\{HOME\}|/home/[^/[:space:]"'"'"']+|/home)'
if grep -Eq '\.gmailctl|\.gmail[^[:space:]/]*[][*?{}\\]|token\.json' <<<"$gm" \
  || grep -Eq "${H}/+\.[^/[:space:]]*[][*?{}\\\\]" <<<"$cmd"; then
  deny "access to gmailctl's OAuth client or token (~/.gmailctl). Run gmailctl itself; only ~/.gmailctl/<name>.jsonnet or .libsonnet may be named"
fi
if { grep -Eq "${B}(grep|egrep|fgrep)[[:space:]]+([^;&|]*[[:space:]])?(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive|--dereference-recursive)" <<<"$cmd" \
  || grep -Eq "${B}(rg|ag|find)${E}" <<<"$cmd"; } \
  && grep -Eq "[[:space:]\"'=]${H}/?([[:space:]\"';&|)]|\$)" <<<"$cmd"; then
  deny "a search over a whole home reads the relay's credentials. Search a subfolder"
fi
# The real gmailctl binary skips the wrapper's mail rules (no forward, no delete): only the wrapper runs it.
if grep -Eq '/usr/local/lib/gmailctl' <<<"$cmd"; then
  deny "the real gmailctl binary skips the relay's mail checks. Run 'gmailctl'"
fi
# Same for jsonnet (#41): the real binary would evaluate importstr of any file; only the wrapper runs it. Also by a
# relative path (`cd /usr/local/lib && ./jsonnet/jsonnet`, `./jsonnet` inside its folder), review of #42. Limit:
# quoting or variables can still spell it (the 0711 folder and the classifier are the other layers). gmailctl keeps
# the literal path only (operator's decision B, #27).
if grep -Eq '/usr/local/lib/jsonnet|lib/+jsonnet|(^|[^A-Za-z0-9_.~-])(\./+)?jsonnet/|\./+jsonnet([^A-Za-z0-9_.-]|$)' <<<"$cmd"; then
  deny "the real jsonnet binary skips the relay's import check. Run 'jsonnet <file.jsonnet>'"
fi
# gmailctl (operator's decision B, 2026-12-17): only its writes are confirmed, when written plainly in command position
# (start of a simple command, after ; & | ( $( `, `{ `, `! `, then/do/else, a wrapper such as sudo/env/xargs/command,
# or inside `sh -c '…'`): `gmailctl [--config …|--color …] apply|edit|init`, also /usr/local/bin/gmailctl. Reads
# (diff, test, export, download, debug, version, help, --help) and any mention of gmailctl in text (notes, heredocs,
# grep, echo) run without confirmation. Known limit, accepted: an unusual spelling (quotes, a variable, an assignment,
# another path to a binary) is not recognised here, and the wrapper's refusals (forward, delete, files read by the
# config) hold only when the wrapper runs. Layers and limits: README, « Gmail : couches de contrôle ».
CP0="(^|[;&|(\`]|[{!][[:space:]]|(then|do|else)[[:space:]]|(ba|da|z|k)?sh[[:space:]]+(-[a-z]+[[:space:]]+)*-[a-z]*c[[:space:]]+[\"']|(sudo|relay-root|xargs|exec|env|nohup|nice|time|timeout|command|builtin|watch)[[:space:]]+${O})[[:space:]]*"
# Plain assignments before the command (`X=1 gmailctl apply`) and a quoted subcommand (`gmailctl 'apply'`) are seen.
GMW="${CP0}([A-Za-z_][A-Za-z0-9_]*=[^[:space:];&|]*[[:space:]]+)*(/usr/local/bin/)?gmailctl[[:space:]]+((--config[[:space:]]+[^[:space:];&|]+|--config=[^[:space:];&|]+|--color([[:space:]]+|=)[a-z]+|--color)[[:space:]]+)*[\"']?(apply|edit|init)([[:space:];&|)\"'\`]|\$)"
# The body of a heredoc with a quoted delimiter written into a file by cat or tee (`cat > notes.md <<'EOF'`) is text,
# never run: left out of this check. A heredoc piped, substituted or given to anything else (a shell, python…) is read.
gmt=$(awk '
  d != "" { if ($0 == d || (dash && sub(/^\t+/, "") && $0 == d)) d = ""; next }
  { print }
  match($0, /(^|[;&|({[:space:]])(cat|tee)([[:space:]][^<]*)?<<-?[[:space:]]*["\047][A-Za-z_][A-Za-z0-9_]*["\047]/) {
    t = substr($0, RSTART, RLENGTH); dash = (t ~ /<<-/)
    # Only into a file: no pipe, no substitution, and cat redirected (`> f`) or tee given a file.
    if ($0 ~ /[|`]|\$\(/ || (t ~ /cat/ && $0 !~ />/)) next
    sub(/.*<<-?[[:space:]]*["\047]/, "", t); sub(/["\047]$/, "", t); d = t
  }' <<<"$cmd") || gmt=$cmd
if grep -Eq "$GMW" <<<"$gmt"; then
  ask "gmailctl apply/edit/init changes the Gmail filters, labels or authorisation: check the diff first"
fi

# --- gh, command by command ------------------------------------------------------------------
# A line that mentions gh is read with a closed grammar: commands joined by ; && || | or a newline, each made of
# plain words (letters, digits, `_ . / : = @ , + % ^ ~ * ? [ ] ! -`, `$NAME`, `${NAME}`, a backslash before one of
# them, '…', "…" without $ ` or \) and simple redirections to a file. A line that does not read that way is asked:
# what the guard cannot read, it does not let through. Heredoc bodies written to a file are text (`gmt`, above).
# Known limit: a copy or link of the gh binary under another name, or a script file, is not seen (classifier, token
# scopes and branch protection are the other layers).
gh_ask=""
gh_line() { [ -n "$gh_ask" ] || gh_ask=$1; }
# One command: GW (words without quotes), GR (as written). Decides for the gh invocation starting at index $1.
# $2 = 1 when gh is in command position (directly or after a wrapper), 0 when it is only an argument.
gh_check() {
  local i=$(($1 + 1)) pos=$2 n=${#GW[@]} grp sub w j k c v ep="" meth="" fld=0 gql_bad=0 hdr=0 rest
  if ((i >= n)); then return; fi
  grp=${GW[i]}
  if [[ ${GR[i]} == *'$'* ]]; then gh_line "gh with a command group from a variable"; return; fi
  if [[ $grp == -* ]]; then
    [[ $grp =~ ^(--version|--help|-h)$ ]] && ((i + 1 == n)) && return
    gh_line "gh with an option before the command group"; return
  fi
  # The subcommand: the next word that is not an option (-R/--repo take a value).
  sub="" k=0
  for ((j = i + 1; j < n; j++)); do
    [[ $grp == api ]] && break
    w=${GW[j]}
    if [[ $w == -R || $w == --repo ]]; then j=$((j + 1)); continue; fi
    [[ $w == -* ]] && continue
    if [[ ${GR[j]} == *'$'* ]]; then gh_line "gh with a subcommand from a variable"; return; fi
    if [[ -z $sub ]]; then sub=$w; k=$j; else break; fi
  done
  local sub2=""
  for ((j = k + 1; k > 0 && j < n; j++)); do [[ ${GW[j]} == -* ]] || { sub2=${GW[j]}; break; }; done
  local refused=0
  case $grp in
    pr) [[ $sub == merge ]] && refused=1 ;;
    repo) [[ $sub =~ ^(delete|edit|rename|archive|unarchive)$ ]] && refused=1
      [[ $sub == deploy-key && $sub2 =~ ^(add|delete)$ ]] && refused=1 ;;
    ssh-key | gpg-key) [[ $sub =~ ^(add|delete)$ ]] && refused=1 ;;
    alias) [[ $sub =~ ^(set|import)$ ]] && refused=1 ;;
    extension) [[ $sub =~ ^(install|upgrade)$ ]] && refused=1 ;;
    secret | variable | ruleset | workflow | auth) refused=1 ;;
    release) [[ $sub =~ ^(delete|delete-asset)$ ]] && refused=1 ;;
    config) [[ $sub == set ]] && gh_line "gh config set" ;;
    api) ;;
    agent-task | attestation | browse | cache | codespace | completion | copilot | gist | help | issue | label | org | \
      preview | project | run | search | status) ;;
    *) ((pos)) && gh_line "gh with an unknown command (an alias or an extension)" ;;
  esac
  if ((refused)); then
    if ((pos)); then deny "$GDENY"; else gh_line "a refused gh command given as an argument"; fi
    return
  fi
  [[ $grp == api ]] || return
  # gh api: options and their values, the endpoint.
  for ((j = i + 1; j < n; j++)); do
    w=${GW[j]} v="" c=""
    # An option, or a word that may become one, built from a variable: unknown until the shell runs it.
    if [[ ${GR[j]} =~ ^(\$|[\'\"]*-) && ${GR[j]} == *'$'* ]]; then gh_line "gh api with an option from a variable"; return; fi
    case $w in
      --method=*) meth=${w#--method=} ;;
      --method) j=$((j + 1)); meth=${GW[j]-} ;;
      --field=* | --raw-field=*) fld=1; v=${w#*=}; [[ $w == --field=* ]] && c=F || c=f ;;
      --field | --raw-field) fld=1; j=$((j + 1)); v=${GW[j]-}; [[ $w == --field ]] && c=F || c=f ;;
      --input | --input=*) gh_line "GitHub API write (gh api with a body)"; return ;;
      --header=*) v=${w#--header=}; hdr=1 ;;
      --header) j=$((j + 1)); v=${GW[j]-}; hdr=1 ;;
      --jq | --template | --preview | --hostname | --cache) j=$((j + 1)) ;;
      --*) ;;
      -?*)
        # A cluster of short flags: the first that takes a value ends it (value attached or next word).
        rest=${w#-}
        while [ -n "$rest" ]; do
          c=${rest:0:1} rest=${rest:1}
          case $c in
            X | f | F | H | q | t | p)
              if [ -n "$rest" ]; then v=${rest#=}; else j=$((j + 1)); v=${GW[j]-}; fi
              rest="" ;;
            *) c="" ;;
          esac
        done
        case $c in
          X) meth=$v ;;
          f | F) fld=1 ;;
          H) hdr=1 ;;
        esac
        ;;
      *) [ -z "$ep" ] && ep=$w ;;
    esac
    if [[ $c == F && $v == *=@* ]]; then gql_bad=1; fi
    if [[ $c == [fF] && $v == *mutation* ]]; then gql_bad=1; fi
    if ((hdr)) && [[ $v =~ [Mm][Ee][Tt][Hh][Oo][Dd]-[Oo][Vv][Ee][Rr][Rr][Ii][Dd][Ee] ]]; then
      gh_line "GitHub API write (method override header)"; return
    fi
    hdr=0
    if [[ -n $meth && ! $meth =~ ^[Gg][Ee][Tt]$ ]]; then gh_line "GitHub API write (gh api with a method other than GET)"; return; fi
    meth=""
  done
  if ((fld)); then
    if [[ $ep != graphql ]]; then
      gh_line "GitHub API write (gh api with fields)"
    elif ((gql_bad)); then
      gh_line "GitHub GraphQL mutation, or a query read from a file"
    fi
  fi
}
gh_words() { # the plain words of one command, as GW / GR; returns 1 when it does not read as plain words
  local s=$1 w r
  GW=() GR=()
  local WP="([A-Za-z0-9_./:=@,+%^~*?!-]|\\]|\\[|\\\$[A-Za-z_][A-Za-z0-9_]*|\\\$\\{[A-Za-z_][A-Za-z0-9_]*\\}|\\\\[A-Za-z0-9_./:=@,+%^~*?!-]|'[^']*'|\"[^\"\$\`\\\\]*\")"
  while :; do
    s=${s#"${s%%[![:space:]]*}"}
    [ -z "$s" ] && return 0
    if [[ $s =~ ^[0-9]*(\>\>?|\<)\&[0-9-]([[:space:]]|$) ]]; then s=${s:${#BASH_REMATCH[0]}}; continue; fi
    if [[ $s =~ ^[0-9]*(\>\>?|\<)[[:space:]]* ]]; then
      s=${s:${#BASH_REMATCH[0]}}
      [[ $s =~ ^${WP}+ ]] || return 1
      s=${s:${#BASH_REMATCH[0]}}; continue
    fi
    [[ $s =~ ^${WP}+ ]] || return 1
    r=${BASH_REMATCH[0]} s=${s:${#r}}
    [[ -z $s || $s == [[:space:]]* ]] || return 1
    w=${r//\'/} w=${w//\"/} w=${w//\\/}
    GW+=("$w") GR+=("$r")
  done
}
ghx=${gmt//\$\'/\'}
ghx=${ghx//[\'\"\\]/}
if [[ $cmd =~ [$'\x01'-$'\x08'$'\x0b'-$'\x1f'$'\x7f'] ]]; then
  ask "control character in the command"
elif [[ $ghx =~ (^|[^[:alnum:]_.-])gh([^[:alnum:]_.-]|$) ]]; then
  # The line, cut at ; && || | and newlines outside quotes; each part must read as plain words.
  parts=() part="" t=$gmt ok=1
  while [ -n "$t" ]; do
    if [[ $t =~ ^[0-9]*\>\&[0-9-] ]]; then
      part+=${BASH_REMATCH[0]} t=${t:${#BASH_REMATCH[0]}}
    elif [[ $t =~ ^\'[^\']*\' || $t =~ ^\"[^\"\$\`\\]*\" || $t =~ ^[^\'\"\;\&\|\>$'\n']+ || $t =~ ^\> ]]; then
      part+=${BASH_REMATCH[0]} t=${t:${#BASH_REMATCH[0]}}
    elif [[ $t =~ ^(\&\&|\|\||\;|\||$'\n') ]]; then
      parts+=("$part") part="" t=${t:${#BASH_REMATCH[0]}}
    elif [[ $t =~ ^[0-9]*\>\&[0-9-] ]]; then
      part+=${BASH_REMATCH[0]} t=${t:${#BASH_REMATCH[0]}}
    else
      ok=0; break
    fi
  done
  parts+=("$part")
  if ((ok)); then
    for part in "${parts[@]}"; do
      [[ $part == *[gG]* || $part == *'$'* ]] || continue
      if ! gh_words "$part"; then ok=0; break; fi
      ((${#GW[@]})) || continue
      # Assignments, then wrappers (with their options and one argument for timeout/flock), then the command.
      j=0 home=0
      while ((j < ${#GW[@]})) && [[ ${GR[j]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
        [[ ${GW[j]} =~ ^(HOME|GH_CONFIG_DIR|XDG_CONFIG_HOME)= ]] && home=1
        j=$((j + 1))
      done
      xa=0
      while ((j < ${#GW[@]})); do
        w=${GW[j]##*/}
        case $w in
          then | do | else | elif | if | while | until | '!' | eval | time | exec | command | builtin | nohup | setsid | \
            relay-root | unbuffer | chronic) j=$((j + 1)) ;;
          env | sudo | nice | stdbuf | watch)
            j=$((j + 1))
            while ((j < ${#GW[@]})) && [[ ${GW[j]} == -* || ${GW[j]} =~ ^[A-Za-z_][A-Za-z0-9_]*= ]]; do
              [[ ${GW[j]} =~ ^(HOME|GH_CONFIG_DIR|XDG_CONFIG_HOME)= ]] && home=1
              j=$((j + 1))
            done ;;
          timeout | flock)
            j=$((j + 1))
            while ((j < ${#GW[@]})) && [[ ${GW[j]} == -* ]]; do j=$((j + 1)); done
            j=$((j + 1)) ;;
          xargs) xa=1; j=$((j + 1)); while ((j < ${#GW[@]})) && [[ ${GW[j]} == -* ]]; do j=$((j + 1)); done ;;
          *) break ;;
        esac
      done
      ((j < ${#GW[@]})) || continue
      if [[ ${GR[j]} == *'$'* ]]; then
        gh_line "a command name from a variable on a line that mentions gh"
      elif [[ ${GW[j]##*/} == gh ]]; then
        ((home)) && deny "gh with another HOME or configuration directory reads other aliases: it stays with the operator"
        ((xa)) && gh_line "gh given its arguments by xargs"
        gh_check "$j" 1
      elif [[ ${GW[j]##*/} =~ ^((ba|da|z|k)?sh|ssh|su)$ ]]; then
        for ((k = j + 1; k < ${#GW[@]}; k++)); do
          [[ ${GW[k]} =~ (^|[^[:alnum:]_.-])gh([^[:alnum:]_.-]|$) ]] && gh_line "gh inside a shell string"
        done
      else
        for ((k = j + 1; k < ${#GW[@]}; k++)); do
          [[ ${GW[k]##*/} == gh ]] && gh_check "$k" 0
        done
      fi
    done
  fi
  ((ok)) || gh_line "a line that mentions gh and does not read as plain commands (substitution, expansion, quoting)"
  [ -z "$gh_ask" ] || ask "$gh_ask"
fi
# Its secrets by a relative path on the host (`ssh host 'cd …/claude-relay && cat secrets/gh_token'`).
if grep -Eq "${B}ssh${E}" <<<"$cmd" && grep -Eq "claude-relay" <<<"$cmd" && grep -Eq "(^|[[:space:]\"'=./])secrets/" <<<"$cmd"; then
  deny "access to the relay's secrets on the host"
fi
# The audit log is read freely (weekly review), never rewritten.
if grep -Eq "(${B}(rm|mv|truncate|shred|tee|chmod|chown|ln)${E}[^;&|]*|${B}sed[[:space:]][^;&|]*-i[^;&|]*|>[[:space:]]*[\"']?)/var/log/claude-relay" <<<"$cmd"; then
  deny "changing or deleting the audit log"
fi

# --- 6. Root on the host (relay-root, installed by scripts/grant-host-root.sh) ----------------
# Its own root access is never changed from the relay: the wrapper, sudoers.
if grep -Eq "sudoers|visudo" <<<"$cmd" \
  || grep -Eq "(${B}(cp|mv|install|ln|rm|chmod|chown|chattr|tee|truncate|sed|dd)${E}[^;&|]*|>[[:space:]]*[\"']?)[^[:space:];&|]*relay-root" <<<"$cmd"; then
  self_saw "Changing the relay's root access (relay-root, sudoers)"
fi
# Every root command is confirmed on the operator's phone; the refusals above still win (relay-root reboot).
if grep -Eq "${B}relay-root${E}" <<<"$cmd"; then
  ask "root command on the host (relay-root): check the exact command"
fi

if [ -n "$ask_reason" ]; then
  jq -cn --arg r "claude-relay guard asks: $ask_reason." '{
    hookSpecificOutput: {
      hookEventName: "PreToolUse",
      permissionDecision: "ask",
      permissionDecisionReason: $r
    }
  }'
fi

exit 0
