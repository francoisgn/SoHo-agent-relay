# CLAUDE.md

Instructions for coding agents (Claude Code reads this file; other agents read `AGENTS.md`). Product details: [README.md](README.md).

<!-- harness:begin harness -->
## Shared harness: Belayline 0.5.0-dev

This block is managed by `scripts/harness-sync.sh`, which lives in the [Belayline](https://github.com/francoisgn/belayline-agentic-harness) harness repository, not in this repository: do not edit it here (propose changes in the harness). To update: skill `/harness-update`, or, from the root of this repository, clone the harness at the wanted tag next to it (`git clone --depth 1 --branch vX.Y.Z https://github.com/francoisgn/belayline-agentic-harness.git ../belayline`) then run `../belayline/scripts/harness-sync.sh --target .` (`.harness/docs/ADOPTION.md` §Updates).

**Precedence**: the project rules win over the harness. The project records each deviation from the harness, with its reason, in the "Harness overrides" section of its `AGENTS.md`; its settings go in `.harness/config.json`; everything outside this block belongs to the project. Order on a conflict: "Harness overrides" section, then the rest of the project rules (`AGENTS.md`, `CLAUDE.md`), then `.harness/config.json`, then `.harness/docs/`. Report an unresolved conflict in an issue of the project.

@.harness/docs/ESSENTIALS.md

Read as the task requires (not loaded by default): method `.harness/docs/METHODOLOGY.md`, conventions `.harness/docs/CONVENTIONS.md`, lessons `.harness/docs/LESSONS.md` (self-review before every PR), reviews `.harness/docs/REVIEW-ROUNDS.md`, orchestration and model choice `.harness/docs/ORCHESTRATION.md`, branches and releases `.harness/docs/BRANCHING-RELEASE.md`, CI budget and security `.harness/docs/CI-BUDGET.md`, project README `.harness/docs/README-STANDARD.md`, Mac handoff `.harness/docs/MAC-HANDOFF.md`.
Skills: `/intent`, `/lot-start`, `/lot-finish`, `/local-check`, `/review-round`, `/feedback-triage`, `/lessons-check`, `/readme-update`, `/status-report`, `/compliance-review`, `/lesson-propose`, `/harness-update`.
<!-- harness:end harness -->

## The project

An always-on Claude Code relay running in a container on a small home NAS, driven from a phone
(Remote Control; Telegram via Channels as an option), plus the integrations it is allowed to use.
It is infrastructure, not a software product: Dockerfiles, compose files, bash scripts, Claude Code
policy (managed settings, hooks, `CLAUDE.md`).

| Path | Role |
|---|---|
| `claude-relay/` | The relay container: `Dockerfile`, compose, `bin/` (entrypoint, loop, healthcheck, `unifi`, `relay-acme`), `policy/` (managed settings, hooks, base `CLAUDE.md`), `claude-code.env` (pinned Claude Code, not in the image), `scripts/` (`deploy.sh`, `pin-claude-code.sh`, `set-secret.sh`, `set-token.sh`, `grant-host-ssh.sh`, `grant-host-root.sh`), `host/` (`relay-root`, installed on the host), `tests/` (guard-bash cases) |
| `homeassistant/` | Home Assistant container. **Paused**, optional: nothing runs |
| `docs/` | Project docs, including [`docs/belayline-adoption.md`](docs/belayline-adoption.md) |
| `.harness/` | Vendored Belayline harness (do not edit, see the block above) |

## Build and tests

The checks are the linters, the guard-bash cases and a deployment you can observe.

```sh
pre-commit run --all-files      # ShellCheck, hadolint, actionlint, zizmor, markdownlint, JSON/YAML, gitleaks, guard cases
scripts/local-check.sh          # the same as CI's pre-commit job, with a summary (OK / FAILED / INCOMPLETE)
claude-relay/tests/test-guard.sh                               # allow/deny cases of policy/hooks/guard-bash.sh
pre-commit run gitleaks-history --hook-stage manual            # gitleaks over the full history (CI job "secrets")
```

- A change to `claude-relay/policy/hooks/guard-bash.sh` comes with cases in `claude-relay/tests/guard-cases.txt`
  (seen failing without the change, passing with it).

- A change to a container: build it on the target (`<module>/scripts/deploy.sh --no-up` when the script offers it),
  then check the healthcheck and the audit log. Never claim "works" without having seen it run.
- The target host is old (kernel 3.10, Docker 20.10, compose v1, no BuildKit, no AVX2): see the README's
  "Tested hardware" before using a newer Docker or compose feature.

## Project conventions

- **Safety first.** Least privilege: non-root containers, `cap_drop: ALL`, `no-new-privileges`, read-only rootfs
  where possible, **never the Docker socket**, no published ports unless needed. Tokens are scoped to the minimum
  (read-only when it is enough).
- **Guardrails in layers**, in `claude-relay/policy/`: the relay runs in Claude Code's auto mode (its classifier
  judges each action, routine work needs no confirmation); `deny` rules and the `guard-bash` / `guard-git` hooks
  refuse what must never happen from the relay (acting on its own host, container or policy, printing a secret,
  pushing to a protected branch, merging anything but a clean and green pull request that touches no guardrail); `ask` rules send the listed writes to the operator's phone (UniFi,
  `gh api` and Gandi writes, package installs, `relay-acme deploy`). Anything destructive or irreversible waits
  for the operator's explicit "yes" (`policy/CLAUDE.md`). Never relaxed in a commit without saying why.
- **Audit**: every relay action is logged as JSONL with secrets masked; logs stay on the host, never in git.
- **No personal data**: no IP, hostname, domain, email, username or serial number in the repository. Machine values
  go in `.env` (gitignored) with a generic `.env.example`; personal context in `local/` (gitignored, only
  `*.example` are versioned). SSH targets are aliases from `~/.ssh/config`.
- **Private companion repository**: whatever is specific to one installation (operator context, real secrets
  table, SOHO guard cases, inventory, procedures, scheduled jobs) lives in the operator's private companion
  repository, linked into the gitignored `local/` and `tests/guard-cases.local` (README, "Public repository,
  private companion"). Never copy its content here; rewrite a generic fix without the personal values.
- **Secrets**: macOS Keychain on the operator's Mac, or `600` files on the host outside the repository; piped, never
  passed as an argument or printed.
- **Scripts**: bash with `set -euo pipefail`, ShellCheck clean; output in English; colours `ok` green, `warn`
  yellow, `ko` red (off without a TTY or with `NO_COLOR`); a spinner for long tasks. Flag any GNU/BSD difference
  (scripts run on macOS, containers on Debian).
- **Pin everything**: base images by digest, tool versions as build args (downloads checked by SHA-256),
  pre-commit hooks by tag, GitHub Actions by full commit SHA with the tag in a comment (Dependabot bumps both).
- **Language**: English for docs, commits, script output and new comments (the repository is public).

## Branches and CI

- Model B (`.harness/docs/BRANCHING-RELEASE.md`): one integration branch, `main`, protected on GitHub by a ruleset
  (pull request required, no force-push, no deletion: `.github/repo-settings.json`) and locally by the `guard-git` hook.
  Work on `<type>/<short-name>` branches; several agents may work at once, each in its own `git worktree`.
- Commits: `<zone>: <message>` in English (`relay:`, `homeassistant:`, `harness:`, `ci:`, `docs:`, `repo:`).
- CI (`.github/workflows/ci.yml`) replays `pre-commit run --all-files` and scans the full history with gitleaks,
  on every pull request and every push to `main`. CodeQL (default setup), Dependabot and secret scanning with push
  protection are GitHub settings of the repository; `pre-commit-autoupdate.yml` bumps the hook versions weekly.
- CodeRabbit: `coderabbit-trigger.yml` posts `@coderabbitai review` once when a PR to `main` becomes ready (under 10
  stars CodeRabbit does not review on its own); never on later pushes: ask again by hand with the same comment. It
  needs the secret `CODERABBIT_TRIGGER_TOKEN` (one fine-grained token of the operator shared by the operator's
  public repositories that use the trigger, "Pull requests: read and write" only, kept in the operator's keychain,
  service `github-coderabbit-trigger`, and KeePass; CodeRabbit ignores `github-actions[bot]`), set by the operator;
  without it the job only prints a notice, and with an expired or revoked one a warning: the job never fails. Not a
  required check. The free tier allows about 1 review per hour (CodeRabbit's review footer): the allowance, like the
  chat-message limit, is shared by all the owner's repositories, and a request over it is dropped, not queued; ask
  again with `@coderabbitai review` after the time CodeRabbit gives.

## Project-specific labels

`area: relay`, `area: nas`, `area: unifi`, `area: hue`, `area: homeassistant`, `area: harness` (`.github/labels.local.json`):
one per issue, for the module it touches.
