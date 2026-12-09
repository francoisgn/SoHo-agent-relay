# claude-relay

Claude Code headless, disponible 24/7 sur un hôte Docker du LAN (testé sur un vieux
Synology : kernel 3.10, Docker 20.10, compose v1), piloté depuis l'app Claude mobile
(**Remote Control**) et, en option, Telegram (**Channels**). Objectif : la disponibilité,
pas la réactivité.

## Arborescence

| Chemin | Versionné | Rôle |
|---|---|---|
| `Dockerfile` | oui | `node:22-bookworm-slim` épinglé par digest, Claude Code épinglé, utilisateur `relay` non-root, tmux + tini, healthcheck |
| `docker-compose.yml` | oui | service unique, `mem_limit`, rootfs en lecture seule, `cap_drop: ALL`, pas de socket Docker, aucun port |
| `bin/` | oui | `relay-entrypoint` (PID 1 → tmux), `relay-loop` (supervision, relance, renouvellement quotidien du certificat), `relay-healthcheck`, `unifi` (API UniFi locale, clé jamais exposée), `relay-acme` (certificats Let's Encrypt : acme.sh, DNS-01 Gandi, déploiement DSM ou fichiers d'une pile de l'hôte), `relay-ddns` (IP publique → enregistrements A), `relay-notify` (alertes e-mail des tâches planifiées) |
| `policy/` | oui | monté en lecture seule sur `/etc/claude-code` : `managed-settings.json` (deny/ask, hooks), hooks, `CLAUDE.md` de base |
| `local/` | **non** | personnel : `CLAUDE.md` (contexte opérateur → `~/.claude/CLAUDE.md`), `managed-settings.d/*.json` (allowlists). Modèles `*.example`. Le contenu réel vit d'ordinaire dans le dépôt privé associé de l'opérateur, lié ici ([README](../README.md#public-repository-private-companion)) |
| `.env` | **non** | hôte SSH, chemins, uid, mode. Modèle : `.env.example` |
| `scripts/deploy.sh` | oui | copie (tar via ssh), `docker build` sur l'hôte, volumes, `up -d` du seul service |
| `scripts/set-token.sh` | oui | trousseau macOS → `secrets/oauth_token` (600) sans affichage |
| `scripts/set-secret.sh` | oui | trousseau macOS → `secrets/<nom>` (600) sans affichage, un secret ou `--all` d'après `local/secrets.map` ; dans le conteneur, variable `<NOM>` |

Sur l'hôte, sous `$RELAY_DATA` : `app/` (déployé), `home/` (`~/.claude`, login, sessions,
mémoire, plugins), `workspace/`, `logs/actions.jsonl` (audit, rotation 5 × 5 Mo),
`secrets/`. Rien de tout ça n'est dans le repo.

## Authentification : deux jetons, deux usages

| Moyen | Remote Control | Channels / `claude -p` | Durée |
|---|---|---|---|
| `claude auth login` dans le conteneur (login claude.ai complet, rafraîchi automatiquement) | 🟢 requis | 🟢 | jusqu'à expiration/révocation ; avertissement 3 jours avant |
| `claude setup-token` → `CLAUDE_CODE_OAUTH_TOKEN` | 🔴 refusé (« requires a full-scope login token ») | 🟢 | 1 an |

`relay-loop` n'exporte jamais le jeton setup-token quand un login complet existe (il
primerait et casserait Remote Control).

## Mise en route

```sh
cp .env.example .env && $EDITOR .env
cp local/CLAUDE.md.example local/CLAUDE.md && $EDITOR local/CLAUDE.md
scripts/deploy.sh

# Login claude.ai complet (une fois ; ouvrir l'URL affichée, coller le code)
ssh -t <hôte> 'sudo docker exec -it claude-relay claude auth login'

# Premières confirmations (une fois) : « Enable Remote Control? » et « Trust /workspace? »
ssh -t <hôte> 'sudo docker exec -it claude-relay tmux attach -t relay'   # puis Ctrl-b d
```

Puis, sur le téléphone : app Claude → **Code** → session `RELAY_NAME` (icône ordinateur,
point vert). Dans tmux, la barre d'espace affiche un QR code.

### Option Channels (Telegram)

1. `.env` : `RELAY_INSTALL_BUN=true`, `RELAY_MODE=channels`, puis `scripts/deploy.sh`.
2. Bot via @BotFather, puis dans tmux : `/plugin install telegram@claude-plugins-official`
   (portée user), `/telegram:configure <token>` (stocké dans `~/.claude/channels/telegram/.env`).
3. Redémarrer (`sudo docker restart claude-relay`), écrire au bot, puis dans tmux :
   `/telegram:access pair <code>` et `/telegram:access policy allowlist`.

Jeton setup-token (seulement sans login complet) :
`claude setup-token` sur le Mac → `security add-generic-password -U -a claude-relay -s claude-relay-oauth -w`
(coller à l'invite) → `scripts/set-token.sh`.

## Intégrations

| Intégration | Accès | Secret (`$RELAY_DATA/secrets/`) | Garde-fous |
|---|---|---|---|
| GitHub (tous les repos de l'opérateur) | `gh` + `git` en HTTPS ; jeton fine-grained « All repositories » : Contents, Pull requests, Issues en écriture, Metadata en lecture, **ni** Administration **ni** Workflows | `gh_token` → `GH_TOKEN`, git passe par `gh auth git-credential` | `guard-git` (Belayline) dans la politique managée : pas de push sur `main`/`master`/`develop`/`beta`, pas de force-push, pas de `--no-verify`, quel que soit le repo. `gh pr merge`, `gh repo delete/edit`, `gh secret`, `gh auth` refusés ; lectures `gh … list/view` et `gh api` en lecture libres ; clone, branche, commit, push d'une branche et `gh pr create` sans confirmation (flux normal) ; `gh api` en écriture (méthode, champs, corps, mutation GraphQL) sur approbation |
| Certificat du NAS (Let's Encrypt) | `relay-acme` : acme.sh 3.1.7 figé dans l'image (SHA-256 vérifié), DNS-01 par l'API Gandi LiveDNS (aucun port ouvert), hook `synology_dsm` vers DSM joint par son nom (`RELAY_ACME_HOSTS_ENTRY`) | `gandi_livedns_token` → `GANDI_LIVEDNS_TOKEN` (PAT limité au domaine) ou `gandi_livedns_key` → `GANDI_LIVEDNS_KEY` (clé legacy, tout le compte), `syno_acme_password` → `SYNO_ACME_PASSWORD` (administrateur DSM dédié) | acme.sh enregistre jeton et mot de passe dans sa conf : `relay-acme` les purge à chaque sortie. Écritures de zone hors ACME sur approbation |
| Certificats d'une pile de l'hôte | `relay-acme issue <domaine>` puis `push <domaine>` : mêmes acme.sh et DNS-01 ; `fullchain.pem` (644) et `privkey.pem` (600) écrits par `ssh docker-host` dans le dossier (700) de `RELAY_ACME_FILE_CERTS`, puis redémarrage du conteneur indiqué, seulement si les fichiers ont changé | les secrets Gandi ci-dessus | `push` et `issue … --force` sur approbation ; le renouvellement quotidien pousse et redémarre sans demander (accord donné en activant la ligne dans `.env`) |
| IP publique → DNS | `relay-ddns check\|sync` : IP WAN lue sur la passerelle UniFi (pas de résolveur public, la sortie du conteneur n'est pas forcément le WAN), comparée aux A de `RELAY_DDNS_NAMES` | les secrets Gandi ci-dessus, la clé UniFi | `check` libre, `sync` sur approbation ; la boucle (`RELAY_DDNS_INTERVAL`, 15 min) ne réécrit que les A listés **et existants** (jamais de création ni de suppression, TTL conservé) |
| Alertes e-mail | `relay-notify` : SMTP authentifié par `curl` (TLS exigé), appelé par les tâches planifiées à chaque changement d'état (DNS) ou échec du jour (certificats, expiration sous `RELAY_ACME_WARN_DAYS`) | `smtp_password` → `SMTP_PASSWORD` | Mot de passe passé à `curl` par sa config sur stdin ; non configuré = alerte dans le journal seulement |
| UniFi Network (API d'intégration locale de la console) | wrapper `unifi get\|post\|put\|patch\|delete /v1/…` sur `$UNIFI_URL/proxy/network/integration`, en-tête `X-API-KEY` | `unifi_api_key`, lue par le wrapper (jamais en argument) ; aussi exportée en `UNIFI_API_KEY` comme les autres secrets | `unifi get` libre ; toute écriture sur approbation, y compris par `curl` brut avec la clé. La clé locale n'a pas de scope : la politique est la seule limite |

Doc UniFi pour agents IA (point d'entrée, à donner au relais) :
<https://developer.ui.com/network/v11.0.97/ai-gettingstarted.md> ; endpoints :
<https://developer.ui.com/network/v11.0.97/llms.txt> ; contrat :
<https://developer.ui.com/network/v11.0.97/openapi.json>. Le contexte propre à l'opérateur (connaissance, recettes
vérifiées, inventaire) vit dans un repo privé séparé, cloné dans `/workspace`, jamais ici.

Mise en service (sur le Mac ; `-w` en dernier = saisie masquée) :

```sh
security add-generic-password -U -a claude-relay -s claude-relay-unifi -w   # clé API locale UniFi
cp local/secrets.map.example local/secrets.map   # nom -> service du trousseau (ou cmd:), jamais de valeur
scripts/set-secret.sh --all                      # pousse chaque secret ; un absent est signalé et sauté
# .env : UNIFI_URL, RELAY_GIT_NAME, RELAY_GIT_EMAIL ; puis scripts/deploy.sh (relance du relais)
```

Chaque secret devient une variable d'environnement de l'agent au démarrage du conteneur (`qbt_password` →
`QBT_PASSWORD`, `gh_token` → `GH_TOKEN`) : utilisable en argument d'une commande, jamais affichable (`guard-bash`).

## Garde-fous

- Conteneur = vraie frontière : non-root, rootfs en lecture seule, `no-new-privileges`,
  aucune capability, pas de socket Docker, aucun partage de données monté, aucun port.
- `managed-settings.json` (priorité maximale, non modifiable par Claude) : mode auto (le
  classifieur de Claude Code juge chaque action ; pour les sessions ouvertes depuis l'app, il passe par
  `remote-control-settings.json`, donné à `claude remote-control --settings`), bypass désactivé, écriture hors workspace bloquée,
  deny (`rm -r`, docker, sudo, secrets, config), ask (écritures UniFi, `gh api` en écriture,
  installations npm/pip), allow sans confirmation pour le travail courant (`ssh docker-host`, lecture
  `jq`/`grep`/`ls`, `/workspace`, mémoire du relais). Les hooks PreToolUse passent avant les allow :
  `ssh docker-host '…'` reste filtré par `guard-bash.sh`, qui refuse (le relais lui-même, l'hôte, les secrets)
  ou fait confirmer sur le téléphone (`compose down`, `prune`, suppression de volume, `rm -r` d'un dossier
  partagé, écritures `gh api`/Gandi/UniFi par `curl`, script en ligne lisant l'environnement, toute commande root
  par `relay-root`). Déployer, mettre à
  jour et redémarrer les autres stacks Docker de l'hôte passe sans confirmation du hook.
- Les règles Bash ne sont pas une frontière (`bash -c`, `/bin/rm`…) : `guard-bash.sh`
  (PreToolUse) refuse ces motifs où qu'ils apparaissent.
- `guard-git.py` (PreToolUse, Belayline, configuration lue dans `/etc/claude-code` et jamais dans le repo de travail) : pas de push sur une branche protégée, pas de force-push, pas de
  `--no-verify`, dans tous les repos ; `guard-bash.sh` refuse aussi ce qui afficherait un jeton (`$GH_TOKEN`,
  `printenv`, `gh auth token`…).
- `log-action.sh` (PostToolUse) : chaque action en JSONL, secrets masqués.
- Demandes d'approbation sur le téléphone (Remote Control les relaie).

## Limites

- Login complet : s'il expire ou est révoqué, la session n'avance plus jusqu'à un nouveau
  `claude auth login`. Les jetons et le transcript passent par les serveurs Anthropic
  (Remote Control stocke la conversation).
- Mode serveur : sans réseau ~10 min, `claude remote-control` sort ; `relay-loop` le
  relance et reprend les sessions arrêtées depuis moins de ~4 h.
- Channels : research preview ; messages reçus seulement quand la session tourne.
- Le journal est écrit par l'utilisateur du conteneur : Claude ne peut pas le modifier
  via ses outils (deny), mais un shell détourné le pourrait. Pour un audit inviolable,
  l'exporter hors de l'hôte.
- Quota : partagé avec l'usage interactif du même compte.
