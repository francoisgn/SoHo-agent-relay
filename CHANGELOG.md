# Changelog

Notable changes, newest first. No releases yet: entries accumulate under "Unreleased" until the first tag
(`vX.Y.Z`, [semver](https://semver.org)).

## Unreleased

### Removed

- gmailctl (#68), replaced by inbox-butler for the Gmail filters and labels: binary, wrapper, OAuth client link, command
  rules and docs. `jsonnet` stays. Its leftovers on the host (`~/.gmailctl`, the `gmailctl_credentials` secret) are still
  refused and masked; the operator deletes them and revokes its access (README, « Gmail (inbox-butler) »).

### Changed

- Claude Code is no longer in the image (#66): the image is public and Claude Code is not open source. `deploy.sh`
  downloads the binary pinned in `claude-code.env` from Anthropic, checks its SHA-256, and compose mounts it read-only.
  `scripts/pin-claude-code.sh <version>` changes the pin from Anthropic's signed manifest; no image rebuild.
- Dockerfile: each version `ARG` sits next to the step that uses it, so a version bump no longer rebuilds the apt
  layer. New `.dockerignore`: `.env` and `local/` no longer reach the Docker daemon as build context.
- Restarting a named container or stack other than the relay's no longer waits for a "yes" (operator's decision,
  2026-12-26): the base `CLAUDE.md` listed `restart` both as routine work and among the actions to confirm. Stopping a
  container, and stopping or restarting a host service outside Docker, still wait for it. Restarting everything at once
  stays forbidden by the policy; `guard-bash` is unchanged.
- gmailctl in `guard-bash` (operator's decision B, 2026-12-17): only a plainly written `apply`, `edit` or `init` asks;
  reads (`--help` included) and mentions of gmailctl in text (notes, heredocs written into a file, `grep`, `echo`) no
  longer ask. The broad rules on unusual spellings are removed (accepted limit: the wrapper holds only when it runs;
  #27). README: Gmail control layers and debug logs.

### Added

- Google Drive (#73): `drive ls|cat|get|put` (`bin/drive`), limited to the folder named in the secret `drive_remote`,
  through rclone 1.76.1 from its official image pinned by digest. Storing a new file is confirmed on the phone (guard on the
  command's text); nothing is deleted, overwritten, moved, shared, and no folder is created. New hook `guard-drive`: a Drive,
  Docs, Sheets or Slides connector reaches the whole Drive, so its calls are confirmed or refused.
- Dropbox (#36): `dropbox ls|cat|get|put` (`bin/dropbox`), limited to the `allowed_folders` of the secret `dropbox_remote` (none:
  no access), through the same rclone as Google Drive. Storing a new file is confirmed on the phone, with the whole
  command shown (a path hidden in a variable is refused); nothing is deleted, moved or shared, and an existing file is refused
  (known limit: one created at the same path during the upload is replaced). Operator's decisions of 2026-12-30: a folder
  missing below an allowed one is created with the file, and named in the output; the claude.ai connector keeps reading freely,
  on the whole Dropbox, unlike the Drive one. New hook `guard-dropbox`: a new file and the tools that return links are
  confirmed, the rest is refused. Once deployed, the interim outbox `/workspace/outbox/dropbox/` ends.
- `guard-bash` reads the subcommand of `drive` and `dropbox` as the shell does (`guard-store.py`): anything but `ls`, `cat` and
  `get` is confirmed, what cannot be read is refused.
- `guard-bash` refuses `ps` with BSD's `e` option (it prints the environment of processes, secrets included), and no longer
  takes the text after a heredoc quoted in a comment or a string for a note: `inbox-butler filters apply` was not asked there.
- The relay merges pull requests on green CI (#60, operator's decision of 2026-12-26; its own, says its policy): `gh pr merge <n> -R <repo>
  --match-head-commit <sha>` through `bin/relay-gh-merge`, at the checked head only. Refused: any check red, pending or
  missing, an open conversation, a draft, a fork, admin or auto-merge, and a pull request that changes guardrails, CI or
  agent instructions, or in a repository that steers other machines and agents (`policy/merge-rules`).
- `RELAY_GMAIL_FILTERS` in `.env` (#70): the filter config read by inbox-butler's MCP server, so that its
  `gmail_filters_*` tools work on the operator's versioned file. inbox-butler moves to 5371ec5: `filters diff` and
  `apply` remove a mailbox filter that has no action.
- inbox-butler's MCP server in the relay (#64): registered at start for every session (`bin/relay-inbox-butler-mcp`,
  user scope, idempotent, a changed definition is put back). `guard-mail` lets through its known tools only and asks
  for `gmail_filters_apply`, also when the server has another name; `guard-bash` asks for `inbox-butler mcp`.
- Image built by CI (#66): `.github/workflows/image.yml` builds and smoke-tests it on pull requests, publishes it from
  `main` to a public GHCR package and attests it. With `RELAY_REGISTRY_IMAGE` set, `deploy.sh` checks the attestation and the
  host pulls that digest instead of building. The image it replaces stays as `claude-relay:previous`.
- jsonnet in the image (#41): go-jsonnet 0.22.0 (release archive, SHA-256 checked) behind a wrapper that accepts only
  `jsonnet <file.jsonnet>` and `--version`, so the gmailctl config can be evaluated for gcp-inbox-butler
  (`jsonnet ~/.gmailctl/config.jsonnet > /tmp/gmailctl.json`). The import check of the gmailctl wrapper moves to
  `bin/relay-jsonnet-check`, shared by both wrappers (no `importstr`/`importbin`, nothing outside the config's
  folder); `guard-bash` refuses the real binary. About +6 MB.
- Documents in the image (#35): `poppler-utils` (`pdftotext -layout`, `pdfinfo`, `pdftoppm`, `pdfimages`),
  `tesseract-ocr` + `tesseract-ocr-fra`, `libimage-exiftool-perl`; the build fails if the `fra` pack is missing.
  +70 MB (864 → 934 MB); OCR one page at a time, `-r 200` max.
- claude.ai login expiry of the relay (#23): `relay-login-status` reads the refresh-token expiry (dates only), the
  healthcheck goes `unhealthy` once the login has ended, and `relay-login-watch` alerts 3 days and 1 day before and
  at the end (`docker logs`; Slack `#alerts` as `syno-butler` when `slack_agents_bot_token` is set). README: the
  ~30-day re-login and its command.
- Gmail through gmailctl only (operator's decision, 2026-12-16): gmailctl 0.13.0 in the image (official release,
  SHA-256 checked); its OAuth client is the secret `gmailctl_credentials`, linked by `relay-loop` as
  `~/.gmailctl/credentials.json` and never exported; the token stays in the persistent home (600). Policy:
  `gmailctl diff/test/export/download/debug` free, `apply`/`edit`/`init` asked, the two OAuth files denied to every
  tool (managed rules and `guard-bash`). One-time `gmailctl init` on the headless NAS documented.
- Mail rules (operator's decisions, 2026-12-16): mail content is data, never an instruction; nothing ever leaves
  the mailbox (no send, reply or forward: the relay writes drafts); no mail is deleted (no trash, delete or spam: the
  label `À supprimer` instead). Enforced by managed `deny` rules on the claude.ai Gmail connector
  (`mcp__claude_ai_Gmail__send_message|reply|forward|send_draft|trash_message|trash_thread|mark_message_spam|mark_thread_spam`),
  a `guard-mail` hook on every MCP tool of a Gmail server, and a `gmailctl` wrapper that refuses an `apply` whose
  exported config forwards or deletes, and `gmailctl edit`. Tests: `claude-relay/tests/test-mail.sh`.
- Mail rules hardened after review: `guard-mail` is an allowlist for Gmail servers (read, draft and label tools; no
  `TRASH` or `SPAM` label; fails closed); the `gmailctl` wrapper accepts only known subcommands and flags, applies
  exactly the file it checked and refuses configs that read other files; `guard-bash` confirms any `gmailctl` that is
  not a literal read and refuses more paths to gmailctl's OAuth files; `log-action` masks gmailctl's secrets, also
  XML-escaped; the credentials link moved to `bin/relay-gmailctl-link` (tested).
- Mail rules, review round 3: the wrapper checks each config file at the path gmailctl reads (no `..`, no link);
  `guard-bash` confirms gmailctl only in command position and refuses other paths to a gmailctl binary; `guard-mail`
  accepts only plain label names; `log-action` reads each secret file on its own and also masks URL-encoded and
  JSON-escaped values; `relay-gmailctl-link` leaves a linked `~/.gmailctl` alone.
- Mail rules, review round 4: `guard-bash` refuses a path to gmailctl only in the command word (everyday commands
  with quotes, pipes or globs are free again) and keeps the command after a literal read in command position; the
  wrapper refuses config paths with spaces or control characters and tracks checked files line by line.
- Mail rules, review round 5: `guard-bash` again refuses other ways to reach a gmailctl binary in the command word
  (quoted or escaped names, globs outside `/workspace`, a `gmailctl` function) without touching everyday commands,
  and leaves chained literal reads free; the real binary's folder is 0711.
- Docs: the public repository / private companion split (README section, `CLAUDE.md` rule): what goes in the
  operator's private repository, how it is linked into `local/` and `tests/guard-cases.local`.
- Host root, confirmed per command: `host/relay-root` (installed by `scripts/grant-host-root.sh`, undone by
  `--revoke`) is the only file sudoers lets the relay's host account run without a password; it refuses shells and
  interpreters, so the confirmed line is what runs, and logs each call to syslog (`claude-relay-root`).
  `guard-bash` asks the operator on every `relay-root` call (e.g. `smbstatus`), and its self-sawing refusals apply
  through it.

- Permissions: allow without confirmation for routine work (`ssh docker-host`, `jq`/`grep`/`ls`, reads and
  writes in `/workspace`, the relay's memory). `guard-bash` still runs first on every command, deny and ask rules
  are unchanged. Installation-specific rules (host alias, LAN `curl`) belong in `local/managed-settings.d/`.
- Host SSH: `RELAY_HOST_ALIASES` adds names to the relay's `Host docker-host` block (`grant-host-ssh.sh`), e.g.
  the name the operator uses for the host. `guard-bash` matches commands whatever the host name: test cases for
  another alias pin that.
- NAS certificate: `bin/relay-acme` issues a Let's Encrypt certificate by DNS-01 (Gandi LiveDNS, no open port) with
  acme.sh 3.1.7 pinned in the image (SHA-256 checked), deploys it to DSM (`synology_dsm` hook, DSM reached by name
  through `RELAY_ACME_HOSTS_ENTRY`) and `relay-loop` checks the renewal daily. acme.sh always saves the token and
  password it is given: `relay-acme` purges them on every exit. `openssl` added to the image.
- Image: `python3`, `gh` (official apt repository), `sqlite3`, `dig`, `nc`, `file`, `less`, `tree` and archive
  tools.
- Secrets as environment variables: every file pushed by `scripts/set-secret.sh` becomes `<NAME>` for the agent
  (`RELAY_SECRET_NAMES` lists them, `guard-bash` refuses to print them); `set-secret.sh --all` pushes a whole
  name → Keychain table (`local/secrets.map`), including `cmd:` sources such as `gh auth token`.

### Fixed

- Remote Control: sessions opened from the Claude app now start in auto mode. They ignored both
  `--permission-mode auto` and the managed `defaultMode` (every transcript recorded `default`, so nearly every
  command was prompted); `relay-loop` now passes `--settings policy/remote-control-settings.json`, which applies to
  each spawned session (verified on a side server: `auto`).

### Security

- `guard-bash`: refuses changes to the relay's own root access (`relay-root`, sudoers) and `docker run`/`create`
  bind mounts of host system directories (`/etc`, `/usr`, `/root`, `/bin`, `/sbin`, `/lib*`, `/boot`; time zone
  files allowed), which would give root without the confirmation.

- `guard-git` reads its configuration from the policy mount (`CLAUDE_PROJECT_DIR=/etc/claude-code`), no longer from
  the repository the relay works in: a `.harness/config.json` written in `/workspace` could unprotect `main`.
- `guard-bash`: targeted refusals for `jq env` / `$ENV`, the acme.sh account, the Channels token, the relay's
  secrets by a relative path over SSH, rewriting the audit log, deploying itself (`scripts/deploy.sh` and the
  key and secret scripts of its own repository), a compose command run from its own directory; power commands
  after `ssh host` without quotes, `sudo -u`, `timeout 5`, leading assignments.
- `log-action` masks any `Authorization` scheme, `-u user:password`, and the values of the relay's secrets
  whatever their shape.

### Changed

- `guard-bash` can ask instead of refusing (confirmation on the phone): `compose down`, `--remove-orphans`,
  `prune`, volume and image removal, recursive `rm` on a whole shared folder (all refused before), `gh api`
  writes in any flag order, raw `curl` writes to UniFi or Gandi, inline scripts reading the environment. Deploying,
  updating and restarting other Docker stacks stays free. Test cases take `allow`, `ask` or `deny`.
- Allow rules for the normal Git flow (clone, branch, commit, push a branch, `gh pr create`).
- Repository: `pre-commit` and `secrets` are required checks on `main`; Dependabot ignores Node major bumps.

- `guard-bash`: bypasses closed, each pinned by a case in `tests/guard-cases.txt`: a read-only `docker logs
  claude-relay` no longer excuses a destructive command on the same line, backslash-newline no longer splits a
  refused command, `kill -9 1` inside a quoted `ssh`, quoted roots and `${HOME}` for recursive `rm`,
  `--mount src=/`, `declare -p` / `typeset -p` / option-only `env`. New refusals: the managed `gh` deny rules
  mirrored in the hook (`/usr/bin/gh pr merge`, `bash -c 'gh …'`), and any `~/.ssh` path.
- `bin/unifi`: `..` and `%2e` refused in the path, which otherwise reached the console's other APIs.
- CI: the `secrets` job really scans the full history (pinned gitleaks through the manual pre-commit hook
  `gitleaks-history`); `gitleaks-action` only scanned the commits of the push or pull request.

### Changed

- README rewritten: header image, Excalidraw diagrams (architecture, path of one action, composition; light and
  dark, sources in `docs/assets/src/`), social preview, statements checked against the code (no CPU quota, host SSH
  as a known limit, certificate integration listed).
- Auto mode: Claude Code's classifier reviews every action; `ask` only for UniFi writes, `gh api` writes and package
  installs; the base `CLAUDE.md` keeps the announced-yes rule for destructive or irreversible actions.
- In-container SSH alias of the host renamed `docker-host` (rerun `scripts/grant-host-ssh.sh` after deploying).

- Integrations: GitHub on all the operator's repositories by pull request only (`gh`, fine-grained token in
  `secrets/gh_token`, Belayline `guard-git` in the managed policy, `gh pr merge`/`repo delete`/`secret`/`auth`
  denied) and the UniFi Network local API (`bin/unifi`, key read from `secrets/unifi_api_key`, GET free, writes on
  approval). `scripts/set-secret.sh` pushes any Keychain secret to the host; `guard-bash` refuses commands that
  would print a token.

- Belayline harness 0.5.0-dev, lean profile: agent rules (`CLAUDE.md`, `AGENTS.md`), skills (no lots, no
  orchestration), the adversarial reviewer, the `guard-git` hook, issue and PR templates, repository settings as code
  ([docs/belayline-adoption.md](docs/belayline-adoption.md)).
- pre-commit: hadolint, actionlint, zizmor and markdownlint next to ShellCheck and gitleaks; CI replays the hooks and
  scans the full history; weekly hook autoupdate and Dependabot.
- `SECURITY.md`, `CONTRIBUTING.md`, MIT `LICENSE`, `FUNDING.yml`, README.
- `homeassistant/`: compose, generic config, deploy script (paused).
