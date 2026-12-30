# syntax=docker/dockerfile:1
#
# Agent-shell sandbox image for Podman/gVisor or containerd/Kata.
#
# Build with your host UID/GID so files written through a bind-mounted project
# stay owned by you:
#
#   nerdctl build \
#     --build-arg AGENT_UID="$(id -u)" \
#     --build-arg AGENT_GID="$(id -g)" \
#     -t agent-shell-sandbox:latest \
#     -f Containerfile .
#
# The image contains no credentials or project files. Pass secrets at runtime
# only for the specific agent/session that needs them.

FROM node:26.15.1-bookworm-slim@sha256:91800df00693b328158b9ed5ed77eb28d63afdba500fed37789eed57dc17e214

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
ARG AGENT_UID=1000
ARG AGENT_GID=1000

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    NO_UPDATE_NOTIFIER=1 \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false \
    NPM_CONFIG_AUDIT=false \
    CI=1

# Minimal useful tooling for coding agents. No compilers, sudo, SSH client,
# package-manager credentials, or host configuration are baked in.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      fd-find \
      git \
      jq \
      less \
      passwd \
      procps \
      python3 \
      ripgrep \
      tini \
 && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
 && rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*

# Claude Code/OpenCode and a few native dependencies require install scripts to
# place platform binaries. Explicitly allow only those known packages; all other
# install scripts stay blocked by npm's allow-scripts protection.
# Versions are pinned above; build from a trusted network/CI environment and
# rebuild deliberately when updating.
RUN npm config set registry "${NPM_REGISTRY}" \
 && npm install --global --no-audit --no-fund --omit=dev \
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
 && chmod -R a+rX /usr/local/lib/node_modules

# Create/rename a non-root user matching the requested UID/GID. The official
# Node image already ships a uid/gid 1000 user named "node", so handle it
# generically rather than assuming the UID is free.
RUN set -eux; \
    group_name="$(getent group "${AGENT_GID}" | cut -d: -f1 || true)"; \
    if [ -n "${group_name}" ]; then \
      groupmod --new-name agent "${group_name}"; \
    else \
      groupadd --gid "${AGENT_GID}" agent; \
    fi; \
    user_name="$(getent passwd "${AGENT_UID}" | cut -d: -f1 || true)"; \
    if [ -n "${user_name}" ]; then \
      usermod --login agent --gid "${AGENT_GID}" \
        --home /home/agent --move-home "${user_name}"; \
    else \
      useradd --uid "${AGENT_UID}" --gid "${AGENT_GID}" \
        --home-dir /home/agent --create-home --shell /bin/bash agent; \
    fi; \
    mkdir -p /workspace \
      /home/agent/.cache \
      /home/agent/.config \
      /home/agent/.local/share; \
    chown -R "agent:agent" /home/agent /workspace

ENV HOME=/home/agent \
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
