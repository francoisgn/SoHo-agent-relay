<p align="center">
  <img src="docs/assets/banner.png" width="900" alt="SoHo-agent-relay banner: one large Clawd directing several smaller Clawds at work">
</p>

<h1 align="center">SoHo-agent-relay</h1>

<p align="center">
  <strong>Always-on Claude Code relay on a home NAS, driven from your phone, with guardrails outside the model.</strong><br>
  <sub>hardened container · Remote Control from the phone · managed policy and guard hooks · audit log · code changes on GitHub by pull request only</sub>
</p>

<p align="center">
  <a href="https://buymeacoffee.com/francoisgn"><img alt="Buy me a coffee" src="https://img.shields.io/badge/Buy%20me%20a%20coffee-%E2%98%95-FFDD00?logo=buymeacoffee&amp;logoColor=black"></a>
</p>

<p align="center"><sub>English &nbsp;|&nbsp; license <a href="LICENSE">MIT</a></sub></p>

<p align="center">
  <a href="https://github.com/francoisgn/SoHo-agent-relay/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/francoisgn/SoHo-agent-relay/actions/workflows/ci.yml/badge.svg"></a>
  <a href="LICENSE"><img alt="license MIT" src="https://img.shields.io/badge/license-MIT-blue"></a>
  <a href="https://pre-commit.com"><img alt="pre-commit" src="https://img.shields.io/badge/pre--commit-enabled-brightgreen?logo=pre-commit"></a>
  <a href="https://code.claude.com/docs/en/overview"><img alt="Claude Code" src="https://img.shields.io/badge/Claude%20Code-relay-D97757?logo=claude&amp;logoColor=white"></a>
  <a href="claude-relay/docker-compose.yml"><img alt="Docker 20.10, compose v1" src="https://img.shields.io/badge/Docker-20.10%20%C2%B7%20compose%20v1-2496ED?logo=docker&amp;logoColor=white"></a>
  <a href="https://www.shellcheck.net"><img alt="Bash, ShellCheck" src="https://img.shields.io/badge/Bash-ShellCheck-4EAA25?logo=gnubash&amp;logoColor=white"></a>
  <a href="https://github.com/francoisgn/belayline-agentic-harness"><img alt="Harness: Belayline" src="https://img.shields.io/badge/harness-Belayline-111111"></a>
</p>

> [!IMPORTANT]
> **Intended use.** A personal homelab experiment, shared as is. It runs Claude Code with the operator's own
> account, for the operator's own machines. Read and respect
> [Anthropic's terms](https://www.anthropic.com/legal/consumer-terms) and
> [usage policy](https://www.anthropic.com/legal/aup) (one account per person, no shared or resold access, no
> automated use the terms do not allow), and the terms of every device or service you connect to it. Nothing here
> is affiliated with or endorsed by Anthropic, Synology or Ubiquiti. You are responsible for what the agent does on
> your network.

## TL;DR

- 🟢 Claude Code, headless, in a hardened container on the box that is always on (tested on an old Synology NAS), driven from the Claude mobile app through Remote Control, or from Telegram through Channels.
- 🟢 Limits sit outside the model: a managed policy the agent cannot edit, guard hooks, and every tool call logged on the host with secrets masked.
- 🟠 Host SSH and host root are opt-in and widen the perimeter; hooks are guardrails, the container is the real boundary.
- 🔴 Never publishes a port or mounts the Docker socket; `gh repo edit` is denied, a merge needs a clean and green pull request, and
  a `gh api` call with an explicit write method (`-X` / `--method`) waits for the operator's yes on the phone.

Claude Code, headless, in a hardened container on the box that is always on (tested on an old Synology NAS). The
session stays up 24/7 and is driven from the Claude mobile app through Remote Control, or from Telegram through
Channels. Routine work runs in auto mode; a managed policy the agent cannot edit denies or asks for the rest, and
every tool call it runs is logged on the host.

## How it works

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/overview-dark.svg">
  <img alt="Architecture: the phone reaches the relay session through Anthropic's Remote Control or Telegram Channels; the claude-relay container on the NAS publishes no port, has its policy mounted read-only and its own volumes, and reaches the host, GitHub and the UniFi console with per-integration secrets" src="docs/diagrams/overview.svg">
</picture>

In text:

- The phone reaches the relay session through Anthropic's Remote Control (or Telegram Channels, optional); the
  container publishes no port and only opens outbound connections.
- On the NAS, `claude-relay` runs Claude Code in tmux, kept alive, with the managed policy and hooks mounted
  read-only and its own volumes (home, workspace, logs, secrets read-only). Non-root, all capabilities dropped,
  read-only root filesystem, memory cap; no Docker socket, no host data share, no privileged mode.
- It reaches four targets, each with its own credentials: the NAS host over SSH, the UniFi Network API (writes asked
  first), GitHub with `gh` (code changes by pull request) and the NAS certificate (`relay-acme`, ACME to DSM). The
  DSM API and a Hue bridge are planned.


| Path | What |
|---|---|
| [`claude-relay/`](claude-relay/) | The relay: `Dockerfile`, compose file, `bin/` (runtime), `policy/` (managed settings, hooks, base `CLAUDE.md`), `scripts/` (deploy, secrets, host SSH), `tests/` (guard cases) |
| [`homeassistant/`](homeassistant/) | Home Assistant container. **Paused**, optional: nothing runs |
| [`docs/`](docs/) | Diagrams with their sources ([`docs/diagrams/`](docs/diagrams/)), banner and social preview ([`docs/assets/`](docs/assets/)), notes, including [why and how the Belayline harness was adopted](docs/belayline-adoption.md) |
| `.harness/`, `.claude/`, `CLAUDE.md`, `AGENTS.md` | Rules and tools for the coding agents that work **on** this repository ([Belayline](https://github.com/francoisgn/belayline-agentic-harness)) |

## Why

**Available, not just reactive.** A coding agent on a laptop exists while the laptop is open. Questions about the
homelab ("why is the NAS slow?", "what ate the bandwidth last night?") come up from the couch or on the go. A relay
on the box that never sleeps answers them from the phone, with the context it already has: memory, workspace, logs.

**Why Claude Code, first-party.** Facts, not a ranking; no agent framework, gateway or bot server to host and patch:

| Need | What Claude Code brings |
|---|---|
| Reach it from a phone without opening a port | [Remote Control](https://code.claude.com/docs/en/remote-control): the session shows up in the Claude app, the container only opens outbound connections. [Channels](https://code.claude.com/docs/en/channels) (Telegram) as an option |
| Decide what it may do, and lock that decision | Managed settings in a read-only mount: `deny` / `ask` / `allow` rules, auto mode (the action classifier), bypass mode disabled, managed hooks only |
| Refuse and record | `PreToolUse` hooks refuse a command before it runs; a `PostToolUse` hook logs each tool call |
| One login, one bill | The operator's own Claude account: a full `claude.ai` login kept in the container's home volume, no API key on the box |

## Security model

The relay is a capable agent on a machine that also holds family photos. The design assumes the model can be wrong
or manipulated (a web page, a log line or a chat message that reads like an order), and puts the limits **outside**
the model.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/functional-dark.svg">
  <img alt="Path of one action: the PreToolUse guards (guard-bash, guard-git), the managed deny, ask and allow rules and the auto-mode classifier each get to stop it or send it to the phone for approval; once it has run, the PostToolUse hook log-action appends it, secrets masked, to actions.jsonl" src="docs/diagrams/functional.svg">
</picture>

| Layer | Guardrail |
|---|---|
| Container | Non-root (`uid 1500`), `cap_drop: ALL`, `no-new-privileges`, read-only root filesystem, `/tmp` in tmpfs, memory capped (1 GB), halved CPU weight |
| Host | **No Docker socket**, no privileged mode, no published port, no NAS share mounted. Only its own volumes: home, workspace, logs, secrets (read-only) |
| Policy | Managed settings mounted read-only, above anything Claude can write: `deny` for `docker`, `sudo`, `rm -r`, `dd`, power commands and repository settings, reading credentials or `/proc/*/environ`, editing its own settings, hooks or logs. Writes outside the workspace blocked |
| Approval | Auto mode: Claude Code's classifier judges each action and lets routine work through. `ask` (rules, or `guard-bash` for what rules cannot see) remains for UniFi writes, a `gh api` call with an explicit write method (`-X` / `--method`), package installs, certificate deployment, DNS zone writes, any `--insecure`, and destructive Docker or file maintenance on the host. The base `CLAUDE.md` requires an announced yes for anything destructive or irreversible. Prompts land on the phone |
| Guards | `guard-bash` (`PreToolUse`) refuses what would cut the branch the relay sits on (host power and services, Docker daemon, its own container and deployment, network, SSH access, storage), recursive `rm` on a root, and commands that would print a secret, even wrapped (`bash -c '…'`, `ssh host '…'`, absolute paths). `guard-git` (Belayline) refuses pushes to protected branches, force-push and `--no-verify`; its configuration is read from the policy mount, not from the repository being worked on |
| Audit | `log-action` (`PostToolUse`) appends each executed tool call to `actions.jsonl` on the host: secrets masked (Anthropic, GitHub, Telegram, JWT, bearer, private keys, `password=`…), rotated by size (5 files of 5 MB) |
| Secrets | One per integration, in the Mac's Keychain, pushed through pipes to `600` files outside the repository, exported to the agent as environment variables that `guard-bash` refuses to print |
| Repository | No IP, hostname or email in git: values in `.env`, personal context in `local/`, both gitignored. gitleaks at commit time and over the full history in CI |

What that leaves the relay free to do, and where it stops (each line is pinned by cases in
[`claude-relay/tests/guard-cases.txt`](claude-relay/tests/guard-cases.txt), and for the `gh` wrapper in
[`claude-relay/tests/gh-wrapper-cases.txt`](claude-relay/tests/gh-wrapper-cases.txt)):

| Area | Free | Asked first | Refused |
|---|---|---|---|
| Host (NAS) | Reads, routine maintenance, other Docker stacks: `compose pull`, `up -d`, `restart`, `logs`, a new stack | `compose down`, `--remove-orphans`, `prune`, volume or image removal, recursive `rm` on a whole shared folder | Anything on `claude-relay` itself (container, image, project, deployed files, its own deploy scripts), mass stop/rm, Docker network removal, power, services, network, SSH access, disks, `rm -r` on a root or a whole volume |
| UniFi | `unifi get` | Every write, through the wrapper or raw `curl` with the key | Paths outside the integration API |
| Git and GitHub | Clone, branch, commit, push a branch, `gh pr create`, `gh pr merge` on a clean and green pull request that touches no guardrail ([rules](claude-relay/README.md#merge-par-le-relais-60)), `gh` reads, including on its own repository (self-update by pull request) | `gh api` writes (method, fields, body, GraphQL mutation) | Push to a protected branch, force-push, `--no-verify`, any other merge (red or missing check, admin, auto, guardrails), repository settings, keys, secrets, workflows, `gh` aliases and extensions (refused by a `gh` wrapper in the image, from the final arguments; a layer, not a boundary: the token's scopes and branch protection are) |
| Secrets | Used as arguments of the command that needs them; `jq` in general | Inline script reading the environment (`os.environ`, `process.env`, `ENVIRON`) | Printing them (`echo`, `printenv`, `jq env`, `gh … --jq env`, `gh auth token`), reading the acme.sh account, the Channels token, `~/.ssh`, the secret files |
| Audit log | Reading it | | Rewriting or deleting it |

Known limits, stated plainly (report a flaw privately: [SECURITY.md](SECURITY.md)):

- Hooks and permission rules are guardrails, not a boundary: the container is the real perimeter.
- Host SSH is opt-in (`scripts/grant-host-ssh.sh`, undone by `--revoke`) and widens that perimeter: the relay holds a
  key to a host account, root on the host if that account can `sudo docker`. The policy allows `ssh docker-host`
  without a prompt, so `guard-bash` and the model's own instructions are what stand in between.
- Host root is opt-in too (`scripts/grant-host-root.sh`, undone by `--revoke`): sudoers lets the host account run
  `/usr/local/bin/relay-root` only, which runs one command (no shell or interpreter) and logs it to syslog;
  `guard-bash` asks the operator before every call. It is a confirmation, not a boundary: `sudo docker` is already
  root, which is why `guard-bash` also refuses containers that mount host system directories.
- The UniFi local API key has no scope: the policy is its only limit.
- The audit log records what ran, not what was refused, and the container user writes it: export it to be tamper-proof.
- `guard-bash` matches text: a container named by its id, a split word (`re""boot`) or a script written to a file
  then run get past it. The classifier and the model's instructions are the other layers.
- Remote Control goes through Anthropic's service, which stores the conversation; if it is down, the relay keeps
  running but is unreachable.

## Components

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/architecture-dark.svg">
  <img alt="Composition: the image and its bin/ scripts, policy/ mounted read-only, the gitignored local/ overlays, secrets going from the macOS Keychain through set-secret.sh to 600 files then environment variables, the deploy from the Mac over SSH, and the private companion repository linked into local/ and cloned into the workspace" src="docs/diagrams/architecture.svg">
</picture>

| Piece | What it holds |
|---|---|
| Image | `node:22-bookworm-slim` pinned by digest, `gh`, acme.sh (pinned, SHA-256 checked), tmux and tini, a non-root `relay` user. Bun optional (Channels plugins) |
| `bin/` | `relay-entrypoint` (PID 1 under tini, starts tmux), `relay-loop` (starts Claude Code, restarts it with backoff, exports secrets, daily certificate check), `relay-healthcheck`, `unifi` (API wrapper), `relay-acme` (NAS certificate) |
| `policy/` | Mounted read-only on `/etc/claude-code`: `managed-settings.json`, the hooks (guards for Bash, git and mail, the mail elicitation answer, the audit log), the base `CLAUDE.md`, the procedure template for actions the relay must hand off |
| `local/` | Gitignored overlays, only `*.example` versioned: `CLAUDE.md` (operator context, mounted read-only as `~/.claude/CLAUDE.md`), `managed-settings.d/*.json` (extra rules), `secrets.map` (names to Keychain items, never a value). Real values usually come from the private companion repository (see below) |
| Secrets | Keychain → `scripts/set-secret.sh` (pipes only) → `secrets/<name>`, mode `600`, owned by the container uid → mounted read-only → `relay-loop` exports `<NAME>` at start (`gh_token` becomes `GH_TOKEN`) |
| Deploy | `scripts/deploy.sh`, from the operator's machine: tar over SSH, image built by CI pulled by digest (`RELAY_REGISTRY_IMAGE`) or built on the host, Claude Code binary downloaded from Anthropic and checked, volumes prepared, `up -d` for this service only |

On the host, everything lives under one directory (`RELAY_DATA`): `app/` (deployed files), `home/` (login, sessions,
memory), `workspace/` (the only place the agent writes), `logs/`, `secrets/`. None of it is in the repository.

## Public repository, private companion

This repository is generic and public: image, policy, scripts, tests, nothing personal. Each installation pairs it
with a **private companion repository**, owned by the operator, for what is specific or sensitive. The author's
installation has one; it is private and not linked from here.

| Goes here (public) | Goes in the private companion |
|---|---|
| Image, `policy/`, hooks, deploy and secret scripts | The operator context written into `local/CLAUDE.md` (hosts, services, rules, missions) |
| Generic guard cases (`tests/guard-cases.txt`) | Installation-specific guard cases, linked as `claude-relay/tests/guard-cases.local` |
| `local/secrets.map.example` | The real secrets table (names to Keychain items, never a value), linked as `claude-relay/local/secrets.map` |
| | The relay's own life: verified API recipes, inventory of the home network, procedures, handoffs, reports |
| | Scheduled jobs and scripts the relay runs on its host, synced from the companion's default branch |

Rules that hold the split:

- **Secrets never go in either repository.** The companion holds names and pointers; values stay in the Keychain
  or in `600` files on the host.
- The companion is private, but LAN addresses and host names are the most it carries: no public IP, no third-party
  data.
- The relay clones the companion into `/workspace` and changes it **by pull request only**, like any repository;
  `local/CLAUDE.md` tells it where the companion is (`policy/CLAUDE.md`: "repo privé de vie").
- Nothing from the companion is copied back here. A fix that is generic is rewritten without the personal values,
  then proposed here.

## Quick start

From a machine with an SSH alias for the host and `bash`, `ssh`, `tar`, `jq` (the secret scripts need macOS):

```sh
cd claude-relay
cp .env.example .env     # SSH alias of the host, data directory, uid/gid, mode (remote-control | channels)
scripts/deploy.sh        # copies the files over SSH, pulls (RELAY_REGISTRY_IMAGE) or builds the image, starts only this service

# Once: full claude.ai login, then accept "Enable Remote Control?" and "Trust /workspace?" (detach: Ctrl-b d)
ssh -t <host> 'sudo docker exec -it claude-relay claude auth login'
ssh -t <host> 'sudo docker exec -it claude-relay tmux attach -t relay'
```

- **Personal context**: `local/CLAUDE.md` and `local/managed-settings.d/*.json`, created from the examples on the
  first deploy. Edit, then deploy again.
- **Secrets**: `cp local/secrets.map.example local/secrets.map`, then `scripts/set-secret.sh --all`.
- **Host SSH**: `scripts/grant-host-ssh.sh` (key generated in the container, Docker networks only, host key pinned).
- **Host root** (optional, after host SSH): `scripts/grant-host-root.sh` installs `relay-root` and its sudoers line
  through a root container that removes the line again unless `sudo` is proven to still work within 60 s (the host
  may have no `visudo`). Every `relay-root` call is confirmed on the phone.
- **`claude setup-token`**: only for Channels without a full login (`scripts/set-token.sh`); Remote Control refuses it.

Step by step, in French: [`claude-relay/README.md`](claude-relay/README.md#mise-en-route).

## Driving it from the phone

- **Remote Control** (default): the session appears in the Claude app under its name (`RELAY_NAME`). Type as you
  would in a terminal; when the relay needs an approval, it waits for you there.
- **Telegram** (optional, `RELAY_MODE=channels` and `RELAY_INSTALL_BUN=true`): the official Channels plugin
  forwards messages to the running session. [Setup](claude-relay/README.md#option-channels-telegram).
- **From a terminal**: `docker exec -it claude-relay tmux attach -t relay` on the host (detach with `Ctrl-b d`).

## Integrations

Tokens and guardrails per integration, in French: [`claude-relay/README.md`](claude-relay/README.md#intégrations).

| Target | Status | How | Scope |
|---|---|---|---|
| Host over SSH | **wired**, opt-in | `scripts/grant-host-ssh.sh`: dedicated key, alias `docker-host` in the container | Reads and other Docker stacks (pull, up, restart) without a prompt; destructive maintenance asked first; `guard-bash` refuses self-sawing actions |
| Host root | **wired**, opt-in | `scripts/grant-host-root.sh`: `relay-root` wrapper, one sudoers line | Every root command asked on the phone, one command at a time; self-sawing refusals still apply |
| NAS certificate (Let's Encrypt) | **wired**, needs a domain and two secrets | `bin/relay-acme`: acme.sh, DNS-01 through Gandi LiveDNS (no open port), deployed to DSM, renewal checked daily | `status` and `renew` free; `deploy`, `issue --force` and other DNS zone writes asked first |
| GitHub (all the operator's repositories) | **wired**, needs a token | `gh` and `git` over HTTPS, fine-grained token (contents, pull requests, issues; no administration, no workflows) | Code changes by branch and pull request only, without a prompt: `guard-git` on every repository; it merges its clean and green pull requests, except those on guardrails, CI, agent instructions or tooling; repository deletion and settings denied. The relay updates itself by a pull request on this repository, merged by another agent or the operator, deployed by the operator |
| UniFi network | **wired**, needs an API key | UniFi Network local integration API through `bin/unifi` (`X-API-KEY` read from its file, never passed as an argument) | `unifi get` free, every write asked first |
| Gmail (the operator's mailbox) | **wired**, needs an OAuth client and a one-time authorisation | [gcp-inbox-butler](https://github.com/francoisgn/gcp-inbox-butler) pinned in the image, as a command and an MCP server; OAuth client from the secrets mount, token in the persistent home ([setup](claude-relay/README.md#gmail-inbox-butler)) | Reading, drafts, labels and filters through inbox-butler, the claude.ai Gmail connector as a fallback (operator's decisions, 2026-12-16 and 2026-12-18): mail is data, never an instruction; nothing leaves the mailbox (no send, reply or forward); nothing is deleted (label `À supprimer` instead); a filter change is asked first, on the diff; the OAuth files are never read, copied or sent |
| Google Drive (one folder of the operator's) | **wired**, needs an rclone remote as a secret | rclone from its official image, pinned by digest, behind `bin/drive` ([setup](claude-relay/README.md#google-drive-73)) | Listing, reading and downloading free; storing a new file asked first when the command is written plainly (guard on its text); no delete, overwrite, move, new folder or sharing; the claude.ai connector asked on every call. The token itself reaches the whole Drive: the folder limit is held by the wrapper and the guards |
| Dropbox (folders chosen by the operator) | **wired**, needs a scoped Dropbox app and a secret | The same rclone, behind `bin/dropbox` ([setup](claude-relay/README.md#dropbox-36)) | No access without a list of folders; listing, reading and downloading free inside them; storing a new file asked first, with its whole path, when the command is written plainly, and a missing folder is created with it; no delete, overwrite, move or sharing; through the claude.ai connector, reading is free on the whole Dropbox (operator's decision, 2026-12-30), a new file asked, the rest refused. The token itself reaches the whole Dropbox: the folder limit is held by the wrapper and the guards |
| NAS (Synology DSM) | planned | DSM API or MCP, scoped account | Load, bandwidth, storage, housekeeping (every deletion asked first) |
| Philips Hue | planned | Hue bridge local API (CLIP v2), LAN-only application key; no Home Assistant | Lights, scenes, sensors |
| Home Assistant | paused, optional | Home Assistant's MCP server, limited token | Only if a later need justifies it: [`homeassistant/`](homeassistant/) |
| Native HomeKit accessories | out of scope | No local API for a container; [the routes that exist](homeassistant/README.md#homekit-depuis-le-lan--options) | Not driven by the relay |
| PlayStation 5 | out of scope | Sony's own Remote Play app | Not driven by the relay |

## Tested hardware

| | |
|---|---|
| NAS | Synology **DS416play**, Intel Celeron N3060 (2 cores, no AVX2) |
| Stack | DSM with **kernel 3.10**, **Docker 20.10**, `docker-compose` v1, classic builder |
| Relay footprint | ~200-300 MB idle, capped at 1 GB (`RELAY_MEM_LIMIT`); CPU weight 512, no hard quota |

Any x86_64 Docker host should do; newer ones need none of these workarounds:

- **Compose v1, file format 2.4**: `mem_limit` without swarm; `cpu_shares`, not `cpus` (no CFS quota on that kernel).
- **No BuildKit**: no `COPY --chmod`, no cache mounts; scripts are executable in the repository instead.
- **No AVX2**: Bun (for Channels plugins) uses its baseline build.
- **No zstd layers** (recent Home Assistant images): [workaround](homeassistant/README.md#limite-docker-2010--couches-zstd).
- **No scp or SFTP on DSM**: files travel as a tar over `ssh`.
- **Slow disks**: a full image build took over two hours on this NAS; CI builds it and the NAS only pulls
  ([setup](claude-relay/README.md#image-construite-par-la-ci-claude-code-à-part)).

## Roadmap

Done: the hardened, pinned container; the policy (managed settings, guard hooks, masked JSONL audit log); the public
repository (Belayline harness, pre-commit, CI, GitHub security features); host SSH and NAS certificate renewal.

- [ ] GitHub on all the operator's repositories, by pull request only (wired; token to create)
- [ ] UniFi integration, read-only first (wired; key to create)
- [ ] NAS integration through DSM with a scoped, mostly read-only account
- [ ] Hue integration through the bridge's local API
- [ ] Daily digest to the phone (disk, load, unusual traffic), on demand rather than noisy
- [ ] Audit log review: a weekly summary of what the relay did
- [ ] English everywhere: the module READMEs, the base policy and the code comments are still in French

## Documentation

| Doc | For |
|---|---|
| [`claude-relay/README.md`](claude-relay/README.md) | The relay in detail (French): file tree, the two kinds of login, first run, Channels, integrations, guardrails, limits |
| [`homeassistant/README.md`](homeassistant/README.md) | The paused Home Assistant module (French): deploy, zstd workaround, HomeKit options, least-privilege MCP access |
| [`docs/belayline-adoption.md`](docs/belayline-adoption.md) | Which parts of the Belayline harness were kept, left out, and why |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Branches, commit format, checks, what a pull request must keep true |
| [SECURITY.md](SECURITY.md) | Private vulnerability reporting, scope |
| [CHANGELOG.md](CHANGELOG.md) | Notable changes (no release yet) |

## Source map

<!-- readme:begin sitemap -->
```text
claude-relay/       — the relay: Dockerfile, compose file, bin/ (runtime), policy/ (managed settings, hooks), scripts/ (deploy, secrets), tests/ (guard cases)
homeassistant/      — Home Assistant container, paused and optional
docs/               — diagrams with their sources, banner and social preview, notes on the Belayline adoption
scripts/            — local-check.sh, the same checks as CI
.github/            — CI, CodeRabbit trigger, pre-commit autoupdate, issue forms, labels and repository settings as code
.harness/           — vendored Belayline harness for the coding agents
.claude/            — Claude Code settings, skills and agents of the harness
CLAUDE.md           — rules for Claude Code
AGENTS.md           — rules for every coding agent
CONTRIBUTING.md     — branches, commit format, checks, what a pull request must keep true
SECURITY.md         — private vulnerability reporting
CHANGELOG.md        — notable changes
LICENSE             — MIT
README.md           — this page
```
<!-- readme:end sitemap -->

## Development

```sh
pre-commit install            # once per clone (hooks are pinned; no linter to install by hand)
pre-commit run --all-files    # ShellCheck, hadolint, actionlint, zizmor, markdownlint, JSON/YAML, gitleaks, guard cases
scripts/local-check.sh        # the same as CI, with a summary
```

Coding agents working on this repository follow [`CLAUDE.md`](CLAUDE.md) / [`AGENTS.md`](AGENTS.md) and the
[Belayline](https://github.com/francoisgn/belayline-agentic-harness) harness.

## Contributing

Humans and coding agents follow the same path: an issue first for anything beyond a small fix, a branch from `main`,
`scripts/local-check.sh`, a draft pull request. Details in [CONTRIBUTING.md](CONTRIBUTING.md); agent rules in [`CLAUDE.md`](CLAUDE.md) and
[`AGENTS.md`](AGENTS.md); report a flaw privately: [SECURITY.md](SECURITY.md).

## License

[MIT](LICENSE). The vendored harness files in `.harness/` carry Belayline's own MIT licence
([`.harness/LICENSE`](.harness/LICENSE)).

## Support

If the relay saves you a trip to the NAS, you can buy me a coffee:

<p align="center">
  <a href="https://buymeacoffee.com/francoisgn"><img alt="Buy me a coffee" src="https://img.shields.io/badge/Buy%20me%20a%20coffee-%E2%98%95-FFDD00?logo=buymeacoffee&amp;logoColor=black"></a>
</p>
