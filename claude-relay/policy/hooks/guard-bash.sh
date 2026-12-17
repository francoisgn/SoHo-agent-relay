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
# gh api: reads are free; a write (method, fields, body, GraphQL mutation) is confirmed.
if grep -Eq "${B}gh[[:space:]]+api${E}" <<<"$cmd"; then
  if grep -Eq "gh[[:space:]]+api[[:space:]]+([^;&|]*[[:space:]])?graphql${E}" <<<"$cmd"; then
    grep -Eq "mutation" <<<"$cmd" && ask "GitHub GraphQL mutation"
  elif grep -Eiq "[[:space:]](-X[[:space:]]*|--method[[:space:]=]+)[\"']?(POST|PUT|PATCH|DELETE)|[[:space:]](-f|-F|--field|--raw-field|--input)([[:space:]=]|\$)" <<<"$cmd"; then
    ask "GitHub API write (gh api with a method, fields or a body)"
  fi
fi
# Same refusals as the managed deny rules, which do not see `/usr/bin/gh …`, `bash -c 'gh …'` or `command gh …`.
if grep -Eq "${B}gh[[:space:]]+(pr[[:space:]]+merge|repo[[:space:]]+(delete|edit|rename|archive)|secret|variable|ruleset|workflow|release[[:space:]]+delete)${E}" <<<"$cmd"; then
  deny "merging, repository settings, secrets, variables, rulesets, workflows and release deletion stay with the operator"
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
# gmailctl, in command position only (start of a simple command, after ; & | ( $( `, `{ `, `! `, then/do/else, a wrapper
# such as sudo/env/xargs/command/exec, or inside `sh -c '…'`), so that a mere mention (grep, a URL, a title) is free.
# Only a bare `gmailctl` or /usr/local/bin/gmailctl (the wrapper) followed by a literal read subcommand (diff, test,
# export, download, debug, version, help, after the literal global flags) runs without confirmation; anything else,
# whatever its spelling (quotes, escapes, a variable), is confirmed: apply, edit, init write to the filters, labels or
# authorisation. Any other path to a gmailctl binary (relative, glob, another folder) skips the wrapper: refused.
# CP0: command position with no assignment before the command. CP: the same, after assignments with any value,
# quoted or not (`X=$Y`, `PATH=$PWD:$PATH`, `X="a b"`), to find a command word hidden behind them.
CP0="(^|[;&|(\`]|[{!][[:space:]]|(then|do|else)[[:space:]]|(ba|da|z|k)?sh[[:space:]]+(-[a-z]+[[:space:]]+)*-[a-z]*c[[:space:]]+[\"']|(sudo|relay-root|xargs|exec|env|nohup|nice|time|timeout|command|builtin|watch)[[:space:]]+${O})[[:space:]]*"
CP="${CP0}([A-Za-z_][A-Za-z0-9_]*=([^[:space:]\"']|\"[^\"]*\"|'[^']*')*[[:space:]]+)*"
GMX='(/usr/local/bin/)?gmailctl'
# A `$` right after the name (`gmailctl${IFS}apply`) ends it too: the expansion is a word separator.
GMEND="([[:space:];&|)\"'\`\$]|\$)"
GMR="${CP0}${GMX}[[:space:]]+((--config[[:space:]]+[A-Za-z0-9_./~-]+|--config=[A-Za-z0-9_./~-]+|--color(=(always|never|auto))?)[[:space:]]+)*(diff|test|export|download|debug|version|help)${GMEND}"
# Each replacement ends with `;`, so whatever followed (`;`, `&&`, `|`…) still starts a new command, and the scan is
# repeated until nothing changes, so chained literal reads are all recognised. sed failing: every gmailctl confirmed.
gm_neutralise() { # <regex> <replacement> <text>
  local t=$3 n i=0
  while [ "$i" -lt 50 ]; do
    n=$(sed -E "s#$1#$2#" <<<"$t") || return 1
    [ "$n" = "$t" ] && break
    t=$n
    i=$((i + 1))
  done
  printf '%s\n' "$t"
}
gmw=$(gm_neutralise "$GMR" '; ro-gm ;' "$cmd") || gmw=$cmd
# An assignment anywhere before a gmailctl word (`PATH=. gmailctl export`, `X=a\\ b gmailctl apply`, `a[0]+=1 …`,
# `export PATH=…; gmailctl …`) can change which binary runs: always confirmed, reads included. Only the literal
# reads above, with nothing assigned on the line, run without confirmation.
if grep -Eq "(^|[[:space:];&|(\`{])[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=.*(^|[^A-Za-z0-9_./-])gmailctl([^A-Za-z0-9_.-]|\$)" <<<"$cmd"; then
  ask "gmailctl after a variable assignment (PATH or another one can change which binary runs): check the exact command"
fi
if grep -Eq "${CP}${GMX}${GMEND}" <<<"$gmw"; then
  ask "gmailctl other than a literal diff/test/export/download/debug/version/help (apply, edit, init change the Gmail filters, labels or authorisation): check the diff first"
fi
gmx=$(gm_neutralise "${CP}${GMX}${GMEND}" '; ok-gm ;' "$gmw") || gmx=$cmd
# What is left in command position must not reach a gmailctl binary another way. Refused command words:
#   - gmailctl spelled with a path, quotes or backslashes (./gmailctl, /opt/x/gmailctl, "gmailctl", \gmailctl, gm""ailctl);
#   - a word holding gmail and a glob character;
#   - a function named gmailctl.
# A glob that does not spell gmail cannot reach the real binary: its folder is 0711 (unlistable) in the image.
# Words inside quotes are not command words, but the hook reads text: `"a|gmailctl"` would be refused too.
GW='[^[:space:];&|()]*'
Q="[\"'\\\\]*"
QW="${Q}g${Q}m${Q}a${Q}i${Q}l${Q}c${Q}t${Q}l${Q}"
WEND='([[:space:];&|)$]|$)'
if grep -Eq "${CP}${GW}${QW}${WEND}|${CP}${GW}(gmail${GW}[][*?]|[][*?]${GW}gmail)" <<<"$gmx" \
  || grep -Eq "${CP}(function[[:space:]]+)?${QW}[[:space:]]*(\(|\{)|(^|[[:space:];&|(])function[[:space:]]+${QW}" <<<"$cmd"; then
  deny "a command word that reaches a gmailctl binary by another path, a glob, quotes or a function skips the wrapper's mail checks. Run 'gmailctl'"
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
