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
raw_cmd=$cmd   # as typed, for the strict GraphQL read form (gql_read_inline joins continuations itself)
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
  || grep -Eq "credential[[:space:]]+fill|git-credential|/proc/.*/environ" <<<"$cmd"; then
  deny "this would print or leak an integration token (GH_TOKEN, credentials). Use gh/git/unifi directly"
fi
# BSD's `e` in ps (`ps eww`, `ps auxe`, also through `docker top`) prints the environment of processes. `-e` (all processes)
# is fine: redirections, options with a dash and the values options take are left out before looking for the letter. A second
# layer: rclone's own environment is hidden by the kernel (its binary is not readable, Dockerfile).
noredir=$(sed -E "s/[\"'\\\\]/ /g; s/(&|[0-9]*)>>?&?[[:space:]]*[^[:space:];&|)]+/ /g" <<<"$cmd")
psargs=$(sed -E 's/docker(-compose)?([[:space:]]+compose)?[[:space:]]+ps/docker-ps/g' <<<"$noredir" \
  | grep -Eo '(^|[^A-Za-z0-9_.-])(ps|docker([[:space:]]+compose)?[[:space:]]+top[[:space:]]+[^[:space:]]+)[[:space:]][^;&|)]*' \
  | sed -E 's/^[^A-Za-z0-9_.-]?(ps|docker([[:space:]]+compose)?[[:space:]]+top[[:space:]]+[^[:space:]]+)[[:space:]]/ /
      s/[[:space:]]#.*//; s/\$\(.*//
      s/[[:space:]]--(user|User|sort|format|pid|ppid|group|Group|tty|sid|cols|columns|lines|rows|width|quick-pid)[[:space:]]+[^[:space:]]+/ /g
      s/[[:space:]]-[A-Za-z]*[CoOpqstuUgGn][[:space:]]+[^[:space:]]+/ /g
      s/[[:space:]]-[^[:space:]]*/ /g; s/[[:space:]]([A-Za-z]*)o[[:space:]]+[^[:space:]]+/ \1 /g')
if grep -Eq "(^|[[:space:]])[acefghjlmnrsuvwxSTX]*e[acefghjlmnrsuvwxSTX]*([[:space:]]|\$)" <<<"$psargs"; then
  deny "ps with the e option prints the environment of processes, secrets included. Use ps aux or ps -ef"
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
# gh api: reads are free; a write (method, fields, body, GraphQL mutation) is confirmed. Matched on the command with
# its quotes and backslashes removed ('gh', \gh, graph''ql, "graphql").
gql_read_inline() { # true only for: gh api graphql, one inline read query, plain fields and output options, nothing else
  local rest=$1 q=0 n v
  local re_q="^(-f|-F|--field|--raw-field)[[:space:]]+(query='([^']*)'|'query=([^']*)')([[:space:]]|\$)"
  local re_field="^(-f|-F|--field|--raw-field)[[:space:]]+([A-Za-z_][A-Za-z0-9_]*)=('[^']*'|[A-Za-z0-9_.:/-]+)([[:space:]]|\$)"
  local re_flag="^(--paginate|--slurp)([[:space:]]|\$)"
  local re_out="^(--jq|-q|--template|-t)[[:space:]]+'[^']*'([[:space:]]|\$)"
  local re_tail="^(2>[[:space:]]*/dev/null|\\|[[:space:]]*jq([[:space:]]+-[a-zA-Z]+)*[[:space:]]+'[^']*')[[:space:]]*\$"
  rest=${rest//$'\\\n'/ }
  [[ $rest =~ ^[[:space:]]*gh[[:space:]]+api[[:space:]]+graphql([[:space:]]|$) ]] || return 1
  rest=${rest#*graphql}
  while :; do
    rest=${rest#"${rest%%[![:space:]]*}"}
    [ -z "$rest" ] && break
    if [[ $rest =~ $re_q ]]; then
      n=${#BASH_REMATCH[0]} v=${BASH_REMATCH[3]}${BASH_REMATCH[4]}
      [[ $v =~ ^[[:space:]]*(query([^[:alnum:]_]|$)|\{) ]] || return 1
      q=$((q + 1))
    elif [[ $rest =~ $re_field ]]; then
      n=${#BASH_REMATCH[0]}
      [[ ${BASH_REMATCH[2]} == query || ${BASH_REMATCH[2]} == operationName ]] && return 1
    elif [[ $rest =~ $re_flag || $rest =~ $re_out ]]; then
      n=${#BASH_REMATCH[0]}
    elif [[ $rest =~ $re_tail ]]; then
      break
    else
      return 1
    fi
    rest=${rest:n}
  done
  [ "$q" -eq 1 ]
}
flat=${cmd//[\"\'\\]/}
# gh's own --jq / -q reads the environment as jq does (env, $ENV): refused like `jq env`.
if grep -Eq "(^|[^[:alnum:]_.-])gh[[:space:]]" <<<"$flat" \
  && grep -Eq "(--jq|[[:space:]]-q)[=[:space:]](.*[^[:alnum:]_.\$-])?(\\\$ENV|env([^[:alnum:]_-]|\$))" <<<"$flat"; then
  deny "gh --jq reading env / \$ENV would print the environment, secrets included"
fi
# gh api fed by xargs, or with an argument from an unquoted expansion: the flags it ends up with cannot be seen.
unquoted=$(sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g" <<<"$cmd")
if grep -Eq "(^|[^[:alnum:]_.-])xargs([[:space:]][^|;&]*)?[[:space:]]gh([[:space:]]|\$)" <<<"$flat" \
  || { grep -Eq "(^|[^[:alnum:]_.-])gh[[:space:]]+api([[:space:]]|\$)" <<<"$flat" \
    && grep -Eq '\$|`' <<<"$(grep -Eo "gh[[:space:]]+api([^;&|]*)" <<<"$unquoted")"; }; then
  ask "gh api whose arguments come from an expansion or xargs (the method and fields cannot be read)"
fi
if grep -Eq "(^|[^[:alnum:]_.-])gh[[:space:]]+api([[:space:]]|\$)" <<<"$flat"; then
  # A method that is not a literal GET or HEAD, however spelled (-X=, -iX, a variable), or an override header.
  while read -r m; do
    [[ $m =~ ^(GET|HEAD)$ ]] || ask "GitHub API write (gh api with a method other than GET)"
  done < <(grep -Eo "[[:space:]](-[a-zA-Z]*X|--method)([=[:space:]]+[^[:space:]]*)?" <<<"$flat" \
    | sed -E 's/^[[:space:]]*(-[a-zA-Z]*X|--method)[=[:space:]]*//' | tr '[:lower:]' '[:upper:]')
  grep -Eiq "method-override" <<<"$flat" && ask "GitHub API write (method override header)"
  if grep -Eiq "graphql" <<<"$flat"; then
    grep -Eiq "mutation" <<<"$flat" && ask "GitHub GraphQL mutation"
    # #50: a read is free only in one strict form; anything else (a query from a file, stdin, a variable or a
    # substitution, a body, a second query, another spelling) can hold a mutation the text cannot see.
    gql_read_inline "$raw_cmd" \
      || ask "GitHub GraphQL call that is not one inline read (gh api graphql -f query='query …' and plain fields)"
  elif grep -Eiq "[[:space:]](-X[[:space:]]*|--method[[:space:]=]+)(POST|PUT|PATCH|DELETE)|[[:space:]](-[a-zA-Z]*[fF][^[:space:]]*|--field|--raw-field|--input)([[:space:]=]|\$)" <<<"$flat"; then
    ask "GitHub API write (gh api with a method, fields or a body)"
  fi
fi
# Same refusals as the managed deny rules, which do not see `/usr/bin/gh …`, `bash -c 'gh …'` or `command gh …`.
# Merges: `gh pr merge` is decided by the wrapper (bin/relay-gh-merge, #60), which refuses these too; not on another host.
if grep -Eq "${B}gh[[:space:]]+pr[[:space:]]+merge${E}[^;&|]*--(admin|auto)" <<<"$cmd" \
  || { grep -Eq "${B}ssh${E}" <<<"$cmd" && grep -Eq "${B}gh[[:space:]]+pr[[:space:]]+merge${E}" <<<"$cmd"; }; then
  deny "a merge around the checks, or from another host. Use gh pr merge <n> -R <owner>/<repo> --match-head-commit <sha>"
fi
if grep -Eq "${B}gh[[:space:]]+(repo[[:space:]]+(delete|edit|rename|archive)|secret|variable|ruleset|workflow|release[[:space:]]+delete)${E}" <<<"$cmd"; then
  deny "repository settings, secrets, variables, rulesets, workflows and release deletion stay with the operator"
fi
# SSH keys and client config (managed rules deny Read/Edit of ~/.ssh, but not `cat`, `grep -r` or a `..` path).
if grep -Eq "(^|[[:space:]/~\"'=])\.ssh(/|[[:space:]\"';&|)]|\$)" <<<"$cmd"; then
  deny "access to SSH keys or SSH client configuration (~/.ssh)"
fi
if grep -Eq '/var/run/docker\.sock|/run/relay-secrets|\.credentials\.json|claude-relay/(app|logs|secrets)|/etc/claude-code/(hooks|managed)|\.claude/channels|\.acme-relay' <<<"$cmd"; then
  deny "access to the relay's own credentials, policy, audit log or deployed files"
fi
# gmailctl was removed from the image, but its OAuth client (a link to /run/relay-secrets) and its user token may remain
# in ~/.gmailctl, in the persistent home, until the operator deletes them. Allowed: a plain
# `.gmailctl/<name>.jsonnet` or `.libsonnet` path (the filters config); refused:
# any other mention of `.gmailctl` (the folder, `.`, braces, escapes, globs), a `.gmail…` glob, any `token.json`, a
# hidden-folder glob in a home, and a recursive search over a whole home.
gm=$(sed -E 's#\.gmailctl/+[A-Za-z0-9_-][A-Za-z0-9_.-]*\.(jsonnet|libsonnet)([[:space:]"'"'"';&|)]|$)#gm-config\2#g' <<<"$cmd") || gm=$cmd
# shellcheck disable=SC2016  # a regex: $HOME is matched literally
H='(~|\$HOME|\$\{HOME\}|/home/[^/[:space:]"'"'"']+|/home)'
if grep -Eq '\.gmailctl|\.gmail[^[:space:]/]*[][*?{}\\]|token\.json' <<<"$gm" \
  || grep -Eq "${H}/+\.[^/[:space:]]*[][*?{}\\\\]" <<<"$cmd"; then
  deny "access to an OAuth client or token (~/.gmailctl, token.json). Only ~/.gmailctl/<name>.jsonnet or .libsonnet may be named"
fi
# gcp-inbox-butler: its OAuth client (a link to /run/relay-secrets) and its user token live in ~/.config/inbox-butler.
# Only the tool reads them. Refused: any mention of that folder, a glob right under .config (it could reach it), and
# a command that names both `.config` and `inbox-butler` (`cd ~/.config && cat inbox-butler/…`, `tar -C ~/.config …`).
if grep -Eq '\.config/+inbox-butler|\.config/+[^/[:space:]]*[][*?{}\\]' <<<"$cmd" \
  || { grep -Eq '\.config([^A-Za-z0-9_.-]|$)' <<<"$cmd" && grep -Eq 'inbox-butler' <<<"$cmd"; }; then
  deny "access to inbox-butler's OAuth client or token (~/.config/inbox-butler). Only the tool reads them"
fi
if { grep -Eq "${B}(grep|egrep|fgrep)[[:space:]]+([^;&|]*[[:space:]])?(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive|--dereference-recursive)" <<<"$cmd" \
  || grep -Eq "${B}(rg|ag|find)${E}" <<<"$cmd"; } \
  && grep -Eq "[[:space:]\"'=]${H}/?([[:space:]\"';&|)]|\$)" <<<"$cmd"; then
  deny "a search over a whole home reads the relay's credentials. Search a subfolder"
fi
# jsonnet (#41): the real binary would evaluate importstr of any file; only the wrapper runs it. Also by a
# relative path (`cd /usr/local/lib && ./jsonnet/jsonnet`, `./jsonnet` inside its folder), review of #42. Limit:
# quoting or variables can still spell it (the 0711 folder and the classifier are the other layers).
if grep -Eq '/usr/local/lib/jsonnet|lib/+jsonnet|(^|[^A-Za-z0-9_.~-])(\./+)?jsonnet/|\./+jsonnet([^A-Za-z0-9_.-]|$)' <<<"$cmd"; then
  deny "the real jsonnet binary skips the relay's import check. Run 'jsonnet <file.jsonnet>'"
fi
# Same for gh (#47): the real binary skips the wrapper's refusals; only the wrapper (`gh`) runs it.
if grep -Eq '/usr/local/lib/gh|lib/+gh/|(^|[^A-Za-z0-9_.~-])(\./+)?gh/+gh([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_.~-])\./+gh([^A-Za-z0-9_.-]|$)' <<<"$cmd"; then
  deny "the real gh binary skips the relay's refusals. Run 'gh'"
fi
# Same for rclone (#73): the real binary takes any command (delete, sync, link); only the wrappers (`drive`, `dropbox`) run it.
if grep -Eq '/usr/local/lib/rclone|lib/+rclone|(^|[^A-Za-z0-9_.~-])(\./+)?rclone/+rclone([^A-Za-z0-9_.-]|$)|(^|[^A-Za-z0-9_.~-])\./+rclone([^A-Za-z0-9_.-]|$)' <<<"$cmd"; then
  deny "the real rclone binary skips the relay's Drive and Dropbox rules. Run 'drive' or 'dropbox' (ls|cat|get|put)"
fi
# gcp-inbox-butler (operator's decision B, 2026-12-17, first taken for gmailctl): only its writes are confirmed, when
# written plainly in command position (start of a simple command, after ; & | ( $( `, `{ `, `! `, then/do/else, a wrapper
# such as sudo/env/xargs/command, or inside `sh -c '…'`): `filters apply`, `auth`, and `mcp` (Claude Code starts that
# server itself; by hand it would take a filters_apply on stdin, #64). Its other commands (the tool itself refuses to
# send, delete, trash or forward) and any mention of it in text (notes, heredocs, grep, echo) run without confirmation.
# Known limit, accepted: an unusual spelling (quotes, a variable, an assignment, another path) is not recognised here.
# Layers and limits: README, « Gmail : couches de contrôle ».
CP0="(^|[;&|(\`]|[{!][[:space:]]|(then|do|else)[[:space:]]|(ba|da|z|k)?sh[[:space:]]+(-[a-z]+[[:space:]]+)*-[a-z]*c[[:space:]]+[\"']|(sudo|relay-root|xargs|exec|env|nohup|nice|time|timeout|command|builtin|watch)[[:space:]]+${O})[[:space:]]*"
# The body of a heredoc with a quoted delimiter written into a file by cat or tee (`cat > notes.md <<'EOF'`) is text,
# never run: left out of this check. A heredoc piped, substituted or given to anything else (a shell, python…) is read.
# Only in one strict form: the whole line is `cat > file <<'EOF'` (or `cat <<'EOF' > file`, `tee file <<'EOF'`), alone or after
# plain commands, a quoted file name holding no `<`, and every line before it is plain too (no quote, comment, substitution or
# other heredoc). At the first line that is anything else, nothing more is left out.
gmt=$(awk '
  BEGIN {
    plain = "[A-Za-z0-9_.\/=:,~ &;|-]*"
    file = "(\"[^\"$`\\\\<]*\"|\047[^\047<]*\047|[A-Za-z0-9_.\/~-]+)"
    eof = "<<-?[ ]*[\"\047][A-Za-z_][A-Za-z0-9_]*[\"\047]"
    out = "[ ]*>>?[ ]*" file
    form = "^(" plain "(&&|;))?[ ]*(cat" out "[ ]*" eof "|cat[ ]*" eof out "|tee([ ]+-a)?[ ]+" file "[ ]*" eof ")[ ]*$"
  }
  d != "" { if ($0 == d || (dash && sub(/^\t+/, "") && $0 == d)) d = ""; next }
  { print }
  off { next }
  $0 ~ form {
    match($0, eof); t = substr($0, RSTART, RLENGTH); dash = (t ~ /^<<-/)
    gsub(/[<" \047]/, "", t); if (dash) sub(/^-/, "", t); d = t; next
  }
  $0 !~ ("^" plain "$") { off = 1 }' <<<"$cmd") || gmt=$cmd
# Plain assignments before the command (`X=1 inbox-butler auth`) and a quoted subcommand are seen.
IBW="${CP0}([A-Za-z_][A-Za-z0-9_]*=[^[:space:];&|]*[[:space:]]+)*(/usr/local/bin/)?inbox-butler[[:space:]]+(--json[[:space:]]+)*[\"']?(auth|mcp|filters[\"']?[[:space:]]+(--json[[:space:]]+)*[\"']?apply)([[:space:];&|)\"'\`]|\$)"
if grep -Eq "$IBW" <<<"$gmt"; then
  ask "inbox-butler filters apply / auth / mcp can change the Gmail filters, labels or authorisation: check the diff first"
fi
# Storing a file on Google Drive (#73) is confirmed wherever the text has `drive put`, a mere mention included: a prompt too
# many costs less than a file sent unseen. Quotes, backslashes and redirections are removed first.
if grep -Eq '(^|[^A-Za-z0-9_-])drive[[:space:]]+put([^A-Za-z0-9_-]|$)' <<<"$flat"$'\n'"$noredir"; then
  ask "a new file on Google Drive: check the file, the folder and who can see it"
fi
# Same for Dropbox (#36). A missing folder is created, so a typo makes one: the question shows each line that
# stores a file, uncut, and a line whose path cannot be read (expansion, xargs, find's {}) is refused.
DBX='(^|[^A-Za-z0-9_-])dropbox[[:space:]]+put([^A-Za-z0-9_-]|$)'
if grep -Eq "$DBX" <<<"$flat"$'\n'"$noredir"; then
  joined=${raw_cmd//$'\\\n'/}
  shown=""
  while IFS= read -r line; do
    [[ ${line//[\"\'\\]/} == *put* ]] || continue # no process for the other lines: the hook has 10 s
    bare=$(sed -E "s/[\"'\\\\]//g; p; s/(&|[0-9]*)>>?&?[[:space:]]*[^[:space:];&|)]+/ /g" <<<"$line")
    ! grep -Eq "$DBX" <<<"$bare" || shown+="${shown:+ | }$line"
  done <<<"$joined"
  shown=${shown:-$joined}
  if grep -Eq '[$`]|\{\}' <<<"$shown" || grep -Eq "(^|[^A-Za-z0-9_-])xargs[[:space:]].*dropbox" <<<"$joined"; then
    deny "the operator must read the whole path to confirm it. Write 'dropbox put <file> <path>' in full, one file at a time, without variable, substitution, xargs or find -exec, on a line of its own"
  fi
  # Added to another question, never hidden by it.
  ask_reason="${ask_reason:+$ask_reason. Also: }a new file on Dropbox (a missing folder is created): check the path, letter by letter, and who can see it: $shown"
fi
# Both tools again, from the subcommand as the shell reads it (guard-store.py): anything but ls, cat and get asks, what cannot
# be read is refused. Only when the text may name a tool: python takes time on a small host.
if grep -Eq "(^|[^A-Za-z0-9_-])(drive|dropbox)([^A-Za-z0-9_-]|\$)|bin/[^[:space:]]*[]*?[]" <<<"$flat" || [[ $raw_cmd == *"\$'"* ]]; then
  store=$(python3 -I "${BASH_SOURCE[0]%/*}/guard-store.py" <<<"$raw_cmd" 2>/dev/null) || store=$'ask\tdrive or dropbox\t(the guard could not read this command)'
  while IFS=$'\t' read -r verdict name call; do
    [ "$verdict" != deny ] || deny "a $name command whose subcommand or path cannot be read. Write '$name ls|cat|get|put …' in full, without variable, substitution or xargs"
    [ "$verdict" = ask ] || continue
    [[ "${ask_reason//[\"\'\\]/} " != *"${call//[\"\'\\]/} "* ]] || continue # already in the question
    ask_reason="${ask_reason:+$ask_reason. Also: }a $name command other than ls, cat or get: check the file, the path and who can see it: $call"
  done <<<"$store"
fi
# The same call as a list, from a program: ['dropbox', 'put', …].
if grep -Eq "(drive|dropbox)[\"'][[:space:]]*,[[:space:]]*[\"']put[\"']" <<<"$raw_cmd"; then
  ask_reason="${ask_reason:+$ask_reason. Also: }a program that stores a new file on Google Drive or Dropbox: check the file, the path and who can see it: ${raw_cmd//$'\n'/ | }"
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
