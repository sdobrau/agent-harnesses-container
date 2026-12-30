# syntax=docker/dockerfile:1
#
# Agent-shell sandbox image for Podman/gVisor or containerd/Kata.
#
# Build with your host UID/GID so files written through a bind-mounted project
# stay owned by you:
#
#   podman build \
#     --build-arg AGENT_UID="$(id -u)" \
#     --build-arg AGENT_GID="$(id -g)" \
#     -t agent-shell-sandbox:latest \
#     -f Containerfile .
#
# The image contains no credentials or project files. Pass secrets at runtime
# only for the specific agent/session that needs them.

# ---------------------------------------------------------------------------
# Builder: Chainguard Node dev image (npm + shell) used only to install agents.
# ---------------------------------------------------------------------------
FROM cgr.dev/chainguard/node:latest-dev@sha256:70401f49b7bf1e8276fdc89ce9a27c404f446e5957cac16b919dca56c0719670 AS builder

# Pin every agent install. Override these build args to update deliberately.
ARG CLAUDE_CODE_VERSION=2.1.358
ARG CLAUDE_ACP_VERSION=0.120.1
ARG CODEX_VERSION=0.180.0
ARG CODEX_ACP_VERSION=2.18.0
ARG GEMINI_CLI_VERSION=0.74.1
ARG OPENCODE_VERSION=1.19.6
ARG PI_ACP_VERSION=0.0.36
ARG QWEN_VERSION=0.35.0
ARG DEEPSEEK_VERSION=0.4.0-rc.2
ARG AUGGIE_VERSION=1.3.1
ARG NPM_REGISTRY=https://registry.npmjs.org/
ARG NPM_PREFIX=/opt/agent-tools

USER root

ENV HOME=/root \
    NO_UPDATE_NOTIFIER=1 \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false \
    CI=1

# Claude Code/OpenCode and a few native dependencies require install scripts to
# place platform binaries. Explicitly allow only those known packages; all other
# install scripts stay blocked by npm's allow-scripts protection.
# Versions are pinned above; build from a trusted network/CI environment and
# rebuild deliberately when updating.
RUN npm config set registry "${NPM_REGISTRY}" \
 && npm install --global --prefix "${NPM_PREFIX}" \
      --no-audit --no-fund --omit=dev \
      --allow-scripts=@anthropic-ai/claude-code,opencode-ai,koffi,node-pty,@github/keytar,@qwen-code/audio-capture,@deepseek-ai/dsh-subprocess-local,protobufjs \
      "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
      "@agentclientprotocol/claude-agent-acp@${CLAUDE_ACP_VERSION}" \
      "@openai/codex@${CODEX_VERSION}" \
      "@agentclientprotocol/codex-acp@${CODEX_ACP_VERSION}" \
      "@google/gemini-cli@${GEMINI_CLI_VERSION}" \
      "opencode-ai@${OPENCODE_VERSION}" \
      "pi-acp@${PI_ACP_VERSION}" \
      "@qwen-code/qwen-code@${QWEN_VERSION}" \
      "@deepseek-ai/dsh@${DEEPSEEK_VERSION}" \
      "@augmentcode/auggie@${AUGGIE_VERSION}" \
 && npm cache clean --force \
 && rm -rf /root/.npm /tmp/* \
 && chmod -R a+rX "${NPM_PREFIX}"

# ---------------------------------------------------------------------------
# Final runtime: minimal Wolfi base, Node runtime + chosen tools. No npm,
# pnpm, yarn, node-gyp, binutils, or compilers in the runtime image.
# ---------------------------------------------------------------------------
FROM cgr.dev/chainguard/wolfi-base@sha256:c9fed9cbb8ca6037d15ebc1f6d5f04fbc19be26b558e8f678396a9ada2651f32

ARG AGENT_UID=1000
ARG AGENT_GID=1000

USER root

ENV LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    NO_UPDATE_NOTIFIER=1 \
    CI=1

RUN apk add --no-cache \
      apk-tools \
      bash \
      bash-binsh \
      ca-certificates \
      coreutils \
      curl \
      fd \
      findutils \
      gh \
      git \
      grep \
      jq \
      less \
      nodejs-26 \
      procps \
      python-3.12 \
      ripgrep \
      shadow \
      tini \
      wolfi-keys \
 && apk del wolfi-base busybox # remove busybox as reported vuln

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Allow plain HTTPS git commands to use the GitHub CLI credential helper.
# Authentication still comes from GH_TOKEN/GITHUB_TOKEN at runtime.
RUN git config --system credential.https://github.com.helper \
      '!gh auth git-credential'

COPY --from=builder /opt/agent-tools /opt/agent-tools

# Create a non-root user matching the requested UID/GID.
RUN groupadd --gid "${AGENT_GID}" agent \
 && useradd --uid "${AGENT_UID}" --gid "${AGENT_GID}" \
      --create-home --home-dir /home/agent --shell /bin/bash agent \
 && mkdir -p /workspace \
      /home/agent/.cache \
      /home/agent/.config \
      /home/agent/.local/share \
 && chown -R agent:agent /home/agent /workspace

ENV HOME=/home/agent \
    PATH=/opt/agent-tools/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    XDG_CACHE_HOME=/home/agent/.cache \
    XDG_CONFIG_HOME=/home/agent/.config \
    XDG_DATA_HOME=/home/agent/.local/share

WORKDIR /workspace
USER agent

STOPSIGNAL SIGTERM

# tini reaps zombies and propagates signals. Keeping CMD as sleep infinity lets
# the same image be used for both:
#   - ephemeral sessions: nerdctl run -i ... IMAGE <agent-acp-command>
#   - long-lived VM:      nerdctl run -d ... IMAGE   (then nerdctl exec -i ...)
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
