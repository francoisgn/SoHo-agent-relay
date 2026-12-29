# claude-relay : Claude Code headless 24/7 (NAS ou tout hôte Docker), piloté depuis le téléphone
# (Remote Control, et Channels Telegram en option). Paramétrage : .env (voir .env.example).
# Validé sur un Synology x86_64 ancien (kernel 3.10, Docker 20.10, compose v1) : Node 22,
# Claude Code et Bun y tournent.
# Monter une version : changer l'ARG / le digest ; la CI construit l'image (image.yml), puis scripts/deploy.sh.
# Claude Code is NOT in this image (published publicly, and Claude Code is not open source, #66): deploy.sh downloads
# the binary pinned in claude-code.env from Anthropic, and the compose file mounts it read-only on /opt/claude-code.

# node:22.23.5-bookworm-slim, épinglé par digest (index multi-arch)
FROM node:22.23.5-bookworm-slim@sha256:e9f565d32859f0cbfb52125eafe8be39390f24dac302dc3cdf566e8ba3ab21ee

# Each ARG sits right before the step that uses it: a RUN sees every ARG declared above it, so a version bump
# declared at the top would rebuild (and make the host download again) the large apt layer.

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Outils minimaux. Versions apt non épinglées (DL3008) : Debian retire les anciennes
# versions du miroir, l'épinglage casserait le build ; le digest de l'image fixe la base.
# force-unsafe-io : dpkg sans fsync par fichier (sinon des dizaines de minutes sur un NAS
# dont le disque est chargé) ; sans risque pour un build d'image, retiré ensuite.
# python3 : hook guard-git et scripts d'analyse ; gh : GitHub par PR (dépôt apt officiel, clé
# vérifiée par signed-by) ; openssl : clés et CSR d'acme.sh ; sqlite3, dig, nc, file, less, tree, archives : diagnostic et inspection.
# Documents (#35) : poppler-utils (pdftotext -layout, pdfinfo, pdftoppm, pdfimages), tesseract-ocr + tesseract-ocr-fra
# (OCR des scans et photos, français), libimage-exiftool-perl (dates EXIF des photos). Pas d'ocrmypdf (ghostscript et
# Python en plus) : `pdftoppm -r 200 | tesseract -l fra` suffit. Le pack fra est vérifié au build (échec bruyant).
# Ni pip, ni compilateurs, ni ping (CAP_NET_RAW) : image légère pour un petit NAS.
# hadolint ignore=DL3008
RUN echo force-unsafe-io >/etc/dpkg/dpkg.cfg.d/99-relay-unsafe-io \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl git jq openssh-client procps tmux tini util-linux \
      python3-minimal python3 openssl sqlite3 dnsutils netcat-openbsd file less tree unzip xz-utils zstd \
      poppler-utils tesseract-ocr tesseract-ocr-fra libimage-exiftool-perl \
 && tesseract --list-langs 2>&1 | grep -x fra >/dev/null \
 && install -d -m 0755 /etc/apt/keyrings \
 && curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      >/etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/* /etc/dpkg/dpkg.cfg.d/99-relay-unsafe-io

# gh: the real binary moves to /usr/local/lib/gh (0711, as gmailctl and jsonnet); `gh` on the PATH is the wrapper
# bin/gh (#47), which refuses what stays with the operator (merge, repository settings, keys, secrets, workflows,
# aliases, extensions) from the final arguments, whatever the spelling of the command line. gh's configuration is a
# root-owned read-only directory (no alias the relay could write), set by the wrapper.
RUN install -d -m 0711 /usr/local/lib/gh \
 && mv /usr/bin/gh /usr/local/lib/gh/gh \
 && chown root:root /usr/local/lib/gh/gh \
 && chmod 0755 /usr/local/lib/gh/gh \
 && install -d -m 0755 /usr/local/lib/gh-config \
 && printf 'version: "1"\ngit_protocol: https\nprompt: disabled\naliases: {}\n' >/usr/local/lib/gh-config/config.yml \
 && chmod 0444 /usr/local/lib/gh-config/config.yml

# acme.sh en lecture seule dans /opt/acme.sh : le script et ses hooks dnsapi/ et deploy/ ;
# son état (compte, certificats) va dans le home persistant (bin/relay-acme --config-home).
# Archive de la release officielle, SHA-256 vérifié.
ARG ACME_SH_VERSION=3.1.7
ARG ACME_SH_SHA256=1b674f31aab8844e0ed770d4a5907a777d259f58b476c5f9334cc846832081e7
RUN curl -fsSL -o /tmp/acme.tar.gz \
      "https://github.com/acmesh-official/acme.sh/archive/refs/tags/${ACME_SH_VERSION}.tar.gz" \
 && echo "${ACME_SH_SHA256}  /tmp/acme.tar.gz" | sha256sum -c - \
 && mkdir -p /opt/acme.sh \
 && tar -xzf /tmp/acme.tar.gz -C /opt/acme.sh --strip-components=1 \
      "acme.sh-${ACME_SH_VERSION}/acme.sh" "acme.sh-${ACME_SH_VERSION}/dnsapi" \
      "acme.sh-${ACME_SH_VERSION}/deploy" "acme.sh-${ACME_SH_VERSION}/LICENSE.md" \
 && chmod 0755 /opt/acme.sh/acme.sh \
 && rm -f /tmp/acme.tar.gz

# gmailctl: a static Go binary in /usr/local/lib/gmailctl; `gmailctl` on the PATH is the wrapper bin/gmailctl, which
# refuses an apply that forwards or deletes mail. Its state (OAuth token, filters config) lives in the persistent
# home (~/.gmailctl); its OAuth client is linked from /run/relay-secrets by bin/relay-loop. The folder is 0711: the
# relay can run the binary by its full name (the wrapper does) but cannot list the folder, so no glob reaches it.
# Official release archive, linux_amd64 (the NAS is x86_64), SHA-256 from the release's checksums.txt: bump both.
ARG GMAILCTL_VERSION=0.13.0
ARG GMAILCTL_SHA256=a1d483cf4276f00eb9e4923a1db69ed8fe4b5880448e1021437bf74fa7b100b7
RUN curl -fsSL -o /tmp/gmailctl.tar.gz \
      "https://github.com/mbrt/gmailctl/releases/download/v${GMAILCTL_VERSION}/gmailctl_${GMAILCTL_VERSION}_linux_amd64.tar.gz" \
 && echo "${GMAILCTL_SHA256}  /tmp/gmailctl.tar.gz" | sha256sum -c - \
 && install -d -m 0711 /usr/local/lib/gmailctl \
 && tar -xzf /tmp/gmailctl.tar.gz -C /usr/local/lib/gmailctl gmailctl \
 && chown root:root /usr/local/lib/gmailctl/gmailctl \
 && chmod 0755 /usr/local/lib/gmailctl/gmailctl \
 && rm -f /tmp/gmailctl.tar.gz

# jsonnet: the go-jsonnet binary in /usr/local/lib/jsonnet (0711, as gmailctl); `jsonnet` on the PATH is the wrapper
# bin/jsonnet, which evaluates one config whose imports pass relay-jsonnet-check (no importstr, nothing outside the
# config's folder), so the relay cannot read the OAuth files through it.
# Official release archive (#41), linux_amd64, SHA-256 from the release's checksums.txt: bump both.
ARG JSONNET_VERSION=0.22.0
ARG JSONNET_SHA256=e87a93ea44e34da92c15636205c7f2240bf3ac92d00ccb855dbb4e7e03ea6941
RUN curl -fsSL -o /tmp/jsonnet.tar.gz \
      "https://github.com/google/go-jsonnet/releases/download/v${JSONNET_VERSION}/go-jsonnet_${JSONNET_VERSION}_linux_amd64.tar.gz" \
 && echo "${JSONNET_SHA256}  /tmp/jsonnet.tar.gz" | sha256sum -c - \
 && install -d -m 0711 /usr/local/lib/jsonnet \
 && tar -xzf /tmp/jsonnet.tar.gz -C /usr/local/lib/jsonnet jsonnet \
 && chown root:root /usr/local/lib/jsonnet/jsonnet \
 && chmod 0755 /usr/local/lib/jsonnet/jsonnet \
 && rm -f /tmp/jsonnet.tar.gz

# gcp-inbox-butler: standard-library Python, root-owned in /usr/local/lib/inbox-butler; `inbox-butler` on the PATH is
# the wrapper bin/inbox-butler. Its OAuth client and token live in the persistent home (~/.config/inbox-butler). The
# build fails if the pinned copy does not import or no longer refuses to send (guard-check: exit 3 = refused).
# No release yet (#38): pinned by full commit SHA (git checks the content).
ARG INBOX_BUTLER_COMMIT=ce8e3a7380823bd9e04e7fc4c06c2e6da3f5ed2c
RUN git init -q /tmp/ib \
 && git -C /tmp/ib fetch -q --depth 1 https://github.com/francoisgn/gcp-inbox-butler.git "${INBOX_BUTLER_COMMIT}" \
 && git -C /tmp/ib checkout -q FETCH_HEAD \
 && test "$(git -C /tmp/ib rev-parse HEAD)" = "${INBOX_BUTLER_COMMIT}" \
 && install -d -m 0755 /usr/local/lib/inbox-butler \
 && cp -r /tmp/ib/src/inbox_butler /tmp/ib/LICENSE /usr/local/lib/inbox-butler/ \
 && chmod -R u=rwX,go=rX /usr/local/lib/inbox-butler \
 && rm -rf /tmp/ib \
 && rc=0 && { PYTHONPATH=/usr/local/lib/inbox-butler python3 -B -m inbox_butler guard-check POST messages/send || rc=$?; } \
 && test "$rc" = 3

# Claude Code: only the mount point and the command name; the binary comes from the host (see the top of this file).
RUN install -d -m 0755 /opt/claude-code \
 && ln -s /opt/claude-code/claude /usr/local/bin/claude

# Bun, for the Channels plugins (Telegram) only: off by default. The npm package picks the « baseline » build without
# AVX2, needed on old Celeron/Atom CPUs.
ARG INSTALL_BUN=false
ARG BUN_VERSION=1.4.4
RUN if [ "${INSTALL_BUN}" = "true" ]; then \
      npm install -g --no-fund --no-audit "bun@${BUN_VERSION}" && npm cache clean --force; \
    fi

# Utilisateur non-root dédié (uid fixe : propriétaire des volumes sur le NAS).
ARG RELAY_UID=1500
ARG RELAY_GID=1500
RUN groupadd -g "${RELAY_GID}" relay \
 && useradd -l -m -u "${RELAY_UID}" -g relay -s /bin/bash relay \
 && mkdir -p /workspace /var/log/claude-relay /etc/claude-code \
 && chown relay:relay /workspace /var/log/claude-relay

# Les scripts sont exécutables dans le repo (pas de COPY --chmod : builder classique, sans BuildKit).
COPY bin/ /usr/local/bin/

# DISABLE_AUTOUPDATER : la version est fixée par claude-code.env (binaire monté en lecture seule de toute façon).
# Ne PAS mettre CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC : il désactive Remote Control.
ENV DISABLE_AUTOUPDATER=1 \
    TERM=xterm-256color \
    LANG=C.UTF-8 \
    RELAY_MODE=remote-control \
    RELAY_NAME=claude-relay

USER ${RELAY_UID}:${RELAY_GID}
WORKDIR /workspace

HEALTHCHECK --interval=60s --timeout=10s --start-period=60s --retries=3 \
  CMD ["/usr/local/bin/relay-healthcheck"]

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/relay-entrypoint"]
