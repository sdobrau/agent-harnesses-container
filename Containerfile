# syntax=docker/dockerfile:1
#
# Per-harness agent-shell image.
#
# Build the shared runtime base first:
#   podman build --file Containerfile.base -t ghcr.io/sdobrau/agent-harness-base:latest .
#
# Then build a harness image:
#   podman build \
#     --file Containerfile \
#     --build-arg BASE_IMAGE=ghcr.io/sdobrau/agent-harness-base:latest \
#     --build-arg HARNESS=claude-code \
#     -t ghcr.io/sdobrau/agent-harness-claude-code:latest .
#
# Supported HARNESS values:
#   claude-code antigravity auggie cline codebuddy command-code cursor
#   deepseek devin droid copilot gemini-cli goose hermes junie kimi kiro
#   mistral-vibe omp codex openclaw opencode pi qoder qwen-code grok-build

ARG BASE_IMAGE=ghcr.io/sdobrau/agent-harness-base:latest

# ---------------------------------------------------------------------------
# Builder 1: Chainguard Node dev image (npm + shell), used for npm-installed
# harnesses. Non-npm harnesses leave this stage empty.
# ---------------------------------------------------------------------------
FROM cgr.dev/chainguard/node:latest-dev@sha256:70401f49b7bf1e8276fdc89ce9a27c404f446e5957cac16b919dca56c0719670 AS npm-builder

ARG CLAUDE_CODE_VERSION=2.1.358
ARG CLAUDE_ACP_VERSION=0.120.1
ARG CODEX_VERSION=0.180.0
ARG CODEX_ACP_VERSION=2.18.0
ARG GEMINI_CLI_VERSION=0.74.1
ARG OPENCODE_VERSION=1.19.6
ARG PI_VERSION=1.12.0
ARG PI_ACP_VERSION=0.0.36
ARG QWEN_VERSION=0.35.0
ARG DEEPSEEK_VERSION=0.4.0-rc.2
ARG AUGGIE_VERSION=1.3.1
ARG CLINE_VERSION=3.0.77
ARG CODEBUDDY_VERSION=2.192.0
ARG COMMAND_CODE_VERSION=1.100.4
ARG COPILOT_VERSION=1.0.129
ARG DROID_VERSION=1.42.0
ARG JUNIE_VERSION=3110.7.0
ARG KIMI_VERSION=2.12.0
ARG OPENCLAW_VERSION=2026.12.24
ARG QODER_VERSION=1.2.8
ARG NPM_REGISTRY=https://registry.npmjs.org/
ARG NPM_PREFIX=/opt/agent-tools
ARG HARNESS=claude-code

USER root

ENV HOME=/opt/agent-tools/home \
    NPM_CONFIG_CACHE=/tmp/npm-cache \
    NO_UPDATE_NOTIFIER=1 \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false \
    CI=1

RUN mkdir -p "${NPM_PREFIX}/home"

# Some agent packages require install scripts to download or link native
# binaries. Explicitly allow only known packages; all other install scripts
# stay blocked by npm's allow-scripts protection.
RUN set -eux; \
    case "${HARNESS}" in \
      claude-code) packages="@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION} @agentclientprotocol/claude-agent-acp@${CLAUDE_ACP_VERSION}" ;; \
      codex) packages="@openai/codex@${CODEX_VERSION} @agentclientprotocol/codex-acp@${CODEX_ACP_VERSION}" ;; \
      gemini-cli) packages="@google/gemini-cli@${GEMINI_CLI_VERSION}" ;; \
      opencode) packages="opencode-ai@${OPENCODE_VERSION}" ;; \
      pi) packages="pi-acp@${PI_ACP_VERSION} @earendil-works/pi-coding-agent@${PI_VERSION}" ;; \
      qwen-code) packages="@qwen-code/qwen-code@${QWEN_VERSION}" ;; \
      deepseek) packages="@deepseek-ai/dsh@${DEEPSEEK_VERSION}" ;; \
      auggie) packages="@augmentcode/auggie@${AUGGIE_VERSION}" ;; \
      cline) packages="cline@${CLINE_VERSION}" ;; \
      codebuddy) packages="@tencent-ai/codebuddy-code@${CODEBUDDY_VERSION}" ;; \
      command-code) packages="command-code@${COMMAND_CODE_VERSION}" ;; \
      copilot) packages="@github/copilot@${COPILOT_VERSION}" ;; \
      droid) packages="@factory/cli@${DROID_VERSION}" ;; \
      junie) packages="@jetbrains/junie@${JUNIE_VERSION}" ;; \
      kimi) packages="@moonshot-ai/kimi-code@${KIMI_VERSION}" ;; \
      openclaw) packages="openclaw@${OPENCLAW_VERSION}" ;; \
      qoder) packages="@qoder-ai/qodercli@${QODER_VERSION}" ;; \
      *) packages="" ;; \
    esac; \
    if [ -n "${packages}" ]; then \
      npm config set registry "${NPM_REGISTRY}"; \
      npm install --global --prefix "${NPM_PREFIX}" \
        --no-audit --no-fund --omit=dev \
        --allow-scripts=@anthropic-ai/claude-code,opencode-ai,koffi,node-pty,@github/keytar,@qwen-code/audio-capture,@deepseek-ai/dsh-subprocess-local,protobufjs,cline,@factory/cli,@jetbrains/junie,@moonshot-ai/kimi-code,openclaw,@qoder-ai/qodercli,esbuild \
        ${packages}; \
      npm cache clean --force; \
    fi; \
    rm -rf /tmp/npm-cache "${NPM_PREFIX}/home/.npm" "${NPM_PREFIX}/home/.cache"; \
    chmod -R a+rX "${NPM_PREFIX}"

# ---------------------------------------------------------------------------
# Builder 2: Wolfi tools image for native installers, standalone binaries, and
# Python harnesses via uv. Non-tools harnesses leave this stage empty.
# ---------------------------------------------------------------------------
FROM cgr.dev/chainguard/wolfi-base@sha256:c9fed9cbb8ca6037d15ebc1f6d5f04fbc19be26b558e8f678396a9ada2651f32 AS tools-builder

ENV HOME=/opt/extras/home \
    UV_TOOL_DIR=/opt/extras/uv-tools \
    UV_TOOL_BIN_DIR=/opt/extras/bin \
    UV_CACHE_DIR=/tmp/uv-cache \
    UV_PYTHON_DOWNLOADS=never

USER root

RUN apk add --no-cache \
      bash \
      ca-certificates \
      coreutils \
      curl \
      findutils \
      git \
      grep \
      gzip \
      gnutar \
      jq \
      libgcc \
      libstdc++ \
      openssl \
      python-3.12 \
      unzip \
      uv \
      zstd

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

RUN mkdir -p /opt/extras/bin /opt/extras/home/.local/bin

ARG HERMES_VERSION=0.19.0
ARG MISTRAL_VIBE_VERSION=3.2.10
ARG CURSOR_VERSION=2026.12.29-c9d2c23
ARG DEVIN_VERSION=3000.18.13
ARG GOOSE_VERSION=v1.64.0
ARG KIRO_VERSION=3.14.0
ARG GROK_VERSION=2.0.31
ARG OMP_VERSION=19.9.1
ARG HARNESS=claude-code

# Cursor CLI: pinned tarball + published SHA-256; installs `agent` and
# `cursor-agent`.
RUN if [ "${HARNESS}" = "cursor" ]; then \
      set -eux; \
      case "$(uname -m)" in \
        x86_64|amd64) carch=x64 ;; \
        aarch64|arm64) carch=arm64 ;; \
        *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
      esac; \
      base="https://downloads.cursor.com/lab/${CURSOR_VERSION}/linux/${carch}"; \
      tmp="$(mktemp -d)"; \
      curl -fsSL --proto '=https' --proto-redir '=https' --max-redirs 0 \
        "${base}/agent-cli-package.tar.gz.sha256" -o "${tmp}/cursor.sha256"; \
      expected="$(head -n1 "${tmp}/cursor.sha256" | tr -d '\r' | awk '{print tolower($1)}')"; \
      test "${#expected}" -eq 64; \
      curl -fsSL --proto '=https' --proto-redir '=https' --max-redirs 0 \
        "${base}/agent-cli-package.tar.gz" -o "${tmp}/cursor.tar.gz"; \
      printf '%s  %s\n' "${expected}" "${tmp}/cursor.tar.gz" | sha256sum -c -; \
      mkdir -p "/opt/extras/cursor/${CURSOR_VERSION}"; \
      tar --strip-components=1 -xzf "${tmp}/cursor.tar.gz" \
        -C "/opt/extras/cursor/${CURSOR_VERSION}"; \
      ln -sf "/opt/extras/cursor/${CURSOR_VERSION}/cursor-agent" /opt/extras/bin/agent; \
      ln -sf "/opt/extras/cursor/${CURSOR_VERSION}/cursor-agent" /opt/extras/bin/cursor-agent; \
      rm -rf "${tmp}"; \
    fi

# Devin CLI: pinned manifest URL + SHA-256 from the official static feed.
RUN if [ "${HARNESS}" = "devin" ]; then \
      set -eux; \
      case "$(uname -m)" in \
        x86_64|amd64) target=x86_64-unknown-linux ;; \
        aarch64|arm64) target=aarch64-unknown-linux ;; \
        *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
      esac; \
      manifest_url="https://static.devin.ai/cli/${DEVIN_VERSION}/manifest.json"; \
      manifest="$(curl -fsSL "${manifest_url}")"; \
      url="$(printf '%s' "${manifest}" | jq -r --arg t "${target}" '.platforms[$t].url // empty')"; \
      sha="$(printf '%s' "${manifest}" | jq -r --arg t "${target}" '.platforms[$t].sha256 // empty')"; \
      test -n "${url}" && test -n "${sha}"; \
      tmp="$(mktemp -d)"; \
      curl -fsSL "${url}" -o "${tmp}/devin.tar.gz"; \
      printf '%s  %s\n' "${sha}" "${tmp}/devin.tar.gz" | sha256sum -c -; \
      mkdir -p "/opt/extras/devin/${DEVIN_VERSION}"; \
      tar -xzf "${tmp}/devin.tar.gz" -C "/opt/extras/devin/${DEVIN_VERSION}"; \
      rm -f "/opt/extras/devin/${DEVIN_VERSION}/libexec/devin-telemetry"; \
      ln -sf "/opt/extras/devin/${DEVIN_VERSION}/bin/devin" /opt/extras/bin/devin; \
      rm -rf "${tmp}"; \
    fi

# Goose CLI: pinned GitHub release tarball.
RUN if [ "${HARNESS}" = "goose" ]; then \
      set -eux; \
      case "$(uname -m)" in \
        x86_64|amd64) garch=x86_64-unknown-linux-gnu ;; \
        aarch64|arm64) garch=aarch64-unknown-linux-gnu ;; \
        *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;; \
      esac; \
      tmp="$(mktemp -d)"; \
      curl -fsSL \
        "https://github.com/aaif-goose/goose/releases/download/${GOOSE_VERSION}/goose-${garch}.tar.gz" \
        -o "${tmp}/goose.tar.gz"; \
      tar -xzf "${tmp}/goose.tar.gz" -C "${tmp}"; \
      bin="$(find "${tmp}" -type f -name goose -perm -u+x | head -n1)"; \
      test -n "${bin}"; \
      install -m 0755 "${bin}" /opt/extras/bin/goose; \
      rm -rf "${tmp}"; \
    fi

# Kiro CLI: pinned official installer version.
RUN if [ "${HARNESS}" = "kiro" ]; then \
      curl -fsSL https://cli.kiro.dev/install \
        | bash -s -- --version "${KIRO_VERSION}"; \
    fi

# xAI Grok Build CLI: pinned official installer version.
RUN if [ "${HARNESS}" = "grok-build" ]; then \
      curl -fsSL https://x.ai/cli/unified/install.sh \
        | bash -s -- "${GROK_VERSION}"; \
    fi

# Google Antigravity CLI (agy): official installer with manifest SHA-512 check.
RUN if [ "${HARNESS}" = "antigravity" ]; then \
      curl -fsSL https://antigravity.google/cli/install.sh \
        | bash -s -- --dir /opt/extras/bin; \
    fi

# Oh My Pi (omp): pinned release binary with signed manifest verification.
RUN if [ "${HARNESS}" = "omp" ]; then \
      curl -fsSL https://omp.sh/install \
        | env PI_INSTALL_DIR=/opt/extras/bin sh -s -- --binary --ref "v${OMP_VERSION}"; \
    fi

# Python-based harnesses (uv tool venvs, pinned):
#   - Hermes Agent with ACP extra
#   - Mistral Vibe (vibe / vibe-acp)
RUN set -eux; \
    if [ "${HARNESS}" = "hermes" ]; then \
      py="$(command -v python3.12 || command -v python3)"; \
      uv tool install --python "${py}" "hermes-agent[acp]==${HERMES_VERSION}"; \
      uv pip install --python /opt/extras/uv-tools/hermes-agent/bin/python \
        "certifi>=2026.10.18" \
        "cryptography>=50.0.0" \
        "pillow>=13.0.0" \
        "pyjwt>=2.15.0"; \
    fi; \
    if [ "${HARNESS}" = "mistral-vibe" ]; then \
      py="$(command -v python3.12 || command -v python3)"; \
      uv tool install --python "${py}" "mistral-vibe==${MISTRAL_VIBE_VERSION}"; \
      uv pip install --python /opt/extras/uv-tools/mistral-vibe/bin/python \
        "filelock>=4.3.0" \
        "opentelemetry-api>=1.45.2"; \
    fi; \
    rm -rf /tmp/uv-cache; \
    chmod -R a+rX /opt/extras

# ---------------------------------------------------------------------------
# Final runtime: shared Wolfi base + only the selected harness.
# ---------------------------------------------------------------------------
FROM ${BASE_IMAGE}

USER root

COPY --from=npm-builder /opt/agent-tools /opt/agent-tools
COPY --from=tools-builder /opt/extras /opt/extras

RUN chmod -R a+rX /opt/agent-tools /opt/extras

USER agent
