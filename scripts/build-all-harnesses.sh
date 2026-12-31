#!/usr/bin/env bash
# Build the shared base image and every (or selected) per-harness image locally.
#
# Usage:
#   scripts/build-all-harnesses.sh
#   HARNESSES="claude-code codex deepseek" scripts/build-all-harnesses.sh
#   SKIP_BASE=1 HARNESSES="claude-code" scripts/build-all-harnesses.sh
#
# Environment overrides:
#   CONTAINER_CMD   podman (default) or another Dockerfile-compatible CLI
#   BASE_IMAGE      default ghcr.io/sdobrau/agent-harness-base
#   IMAGE_PREFIX    default ghcr.io/sdobrau/agent-harness
#   IMAGE_TAG       default latest
#   SKIP_BASE       1 to reuse an already-built base:latest
#   HARNESSES       space-separated harness IDs (default: all 26)
set -Eeuo pipefail

cd "$(dirname "$0")/.."

CONTAINER_CMD="${CONTAINER_CMD:-podman}"
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/sdobrau/agent-harness-base}"
IMAGE_PREFIX="${IMAGE_PREFIX:-ghcr.io/sdobrau/agent-harness}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
HARNESSES="${HARNESSES:-claude-code antigravity auggie cline codebuddy command-code cursor deepseek devin droid copilot gemini-cli goose hermes junie kimi kiro mistral-vibe omp codex openclaw opencode pi qoder qwen-code grok-build}"

log() {
  printf '[%s] %s\n' "$(date -Is)" "$*"
}

if ! command -v "$CONTAINER_CMD" >/dev/null 2>&1; then
  echo "Missing required command: $CONTAINER_CMD" >&2
  exit 127
fi

read -r -a HARNESS_LIST <<< "$HARNESSES"
if [ "${#HARNESS_LIST[@]}" -eq 0 ]; then
  echo "HARNESSES is empty; nothing to build." >&2
  exit 1
fi

if [ "${SKIP_BASE:-0}" != "1" ]; then
  log "Building shared base ${BASE_IMAGE}:${IMAGE_TAG}..."
  "$CONTAINER_CMD" build \
    --file Containerfile.base \
    --build-arg "AGENT_UID=$(id -u)" \
    --build-arg "AGENT_GID=$(id -g)" \
    --tag "${BASE_IMAGE}:${IMAGE_TAG}" \
    .
  log "Built ${BASE_IMAGE}:${IMAGE_TAG}"
else
  log "Skipping base build (SKIP_BASE=1)."
fi

failed=()
for harness in "${HARNESS_LIST[@]}"; do
  if [[ ! "$harness" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    log "Invalid harness name: ${harness}"
    failed+=("$harness")
    continue
  fi

  image="${IMAGE_PREFIX}-${harness}"
  log "=== Building ${image}:${IMAGE_TAG} (${harness}) ==="
  if "$CONTAINER_CMD" build \
      --file Containerfile \
      --build-arg "BASE_IMAGE=${BASE_IMAGE}:${IMAGE_TAG}" \
      --build-arg "HARNESS=${harness}" \
      --tag "${image}:${IMAGE_TAG}" \
      .; then
    log "Built ${image}:${IMAGE_TAG}"
  else
    log "Build failed for ${harness} (${image})."
    failed+=("$harness")
  fi
done

if [ "${#failed[@]}" -gt 0 ]; then
  log "Build completed with failures: ${failed[*]}"
  exit 1
fi

log "All requested harness images built successfully."
