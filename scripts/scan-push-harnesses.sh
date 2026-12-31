#!/usr/bin/env bash
# Scan locally built base + per-harness images with OSV-Scanner and push every
# image whose scan passes to GHCR. Reports failures, continues with the other
# images, and sends a desktop notification for the final result.
#
# Usage:
#   scripts/scan-push-harnesses.sh
#   HARNESSES="claude-code codex deepseek" scripts/scan-push-harnesses.sh
#   SCAN_BASE=0 HARNESSES="claude-code" scripts/scan-push-harnesses.sh
#   PUSH=0 scripts/scan-push-harnesses.sh          # scan only, no push/login
#   NOTIFY_EACH=1 scripts/scan-push-harnesses.sh   # per-image pass notifications
set -Eeuo pipefail

cd "$(dirname "$0")/.."

CONTAINER_CMD="${CONTAINER_CMD:-podman}"
OSV_SCANNER="${OSV_SCANNER:-osv-scanner}"
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/sdobrau/agent-harness-base}"
IMAGE_PREFIX="${IMAGE_PREFIX:-ghcr.io/sdobrau/agent-harness}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
OSV_CONFIG="${OSV_CONFIG:-$PWD/osv-scanner.toml}"
OSV_CONFIG_DIR="${OSV_CONFIG_DIR:-$PWD/osv-scanner.d}"
HARNESSES="${HARNESSES:-claude-code antigravity auggie cline codebuddy command-code cursor deepseek devin droid copilot gemini-cli goose hermes junie kimi kiro mistral-vibe omp codex openclaw opencode pi qoder qwen-code grok-build}"
SCAN_BASE="${SCAN_BASE:-1}"
PUSH="${PUSH:-1}"
NOTIFY_EACH="${NOTIFY_EACH:-0}"

log() {
  printf '[%s] %s\n' "$(date -Is)" "$*"
}

notify() {
  local title="$1"
  local body="$2"
  local urgency="${3:-normal}"
  local history_log="${NOTIFY_HISTORY_LOG:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-harness-notifications.log}"
  mkdir -p "$(dirname "$history_log")"
  printf '%s\t%s\t%s\t%s\n' "$(date -Is)" "$urgency" "$title" "$body" >> "$history_log" 2>/dev/null || true
  if [ -n "${NOTIFY_CMD:-notify-send}" ] \
     && command -v "${NOTIFY_CMD:-notify-send}" >/dev/null 2>&1; then
    "${NOTIFY_CMD:-notify-send}" -u "$urgency" "$title" "$body" >/dev/null 2>&1 || true
  fi
}

for cmd in "$CONTAINER_CMD" "$OSV_SCANNER"; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Missing required command: $cmd" >&2
    exit 127
  fi
done

if [ ! -f "$OSV_CONFIG" ]; then
  echo "Missing OSV-Scanner config: $OSV_CONFIG" >&2
  exit 1
fi

read -r -a HARNESS_LIST <<< "$HARNESSES"
if [ "${#HARNESS_LIST[@]}" -eq 0 ]; then
  echo "HARNESSES is empty; nothing to scan." >&2
  exit 1
fi

TMPDIR_WORK="$(mktemp -d "${TMPDIR:-/tmp}/agent-harness-scan.XXXXXX")"
cleanup() {
  rm -rf "$TMPDIR_WORK"
}
trap cleanup EXIT

make_osv_config() {
  local harness="$1"
  local out="$2"
  cp "$OSV_CONFIG" "$out"
  if [ -n "$harness" ] && [ -f "$OSV_CONFIG_DIR/${harness}.toml" ]; then
    printf '\n' >> "$out"
    cat "$OSV_CONFIG_DIR/${harness}.toml" >> "$out"
  fi
}

scan_image() {
  local name="$1"
  local harness="$2"
  local image="$3"
  local archive="$TMPDIR_WORK/${name}.tar"
  local config="$TMPDIR_WORK/osv-${name}.toml"

  if ! "$CONTAINER_CMD" image inspect "${image}:${IMAGE_TAG}" >/dev/null 2>&1; then
    log "ERROR: local image not found: ${image}:${IMAGE_TAG} (build it first)."
    return 1
  fi

  log "Exporting ${image}:${IMAGE_TAG} for OSV scan..."
  if ! "$CONTAINER_CMD" save --format=docker-archive \
      -o "$archive" "${image}:${IMAGE_TAG}"; then
    log "ERROR: failed to export ${image}:${IMAGE_TAG}."
    rm -f "$archive"
    return 1
  fi

  make_osv_config "$harness" "$config"
  log "Scanning ${image}:${IMAGE_TAG} with ${OSV_SCANNER}..."
  if ! "$OSV_SCANNER" scan image --config "$config" \
      --archive "$archive" --format=table; then
    log "ERROR: OSV scan failed for ${image}:${IMAGE_TAG}; it will NOT be pushed."
    rm -f "$archive"
    return 1
  fi

  rm -f "$archive"
  log "PASS: OSV scan passed for ${image}:${IMAGE_TAG}."
  return 0
}

passed=()
failed=()

if [ "$SCAN_BASE" = "1" ]; then
  log "=== Scanning shared base ${BASE_IMAGE}:${IMAGE_TAG} ==="
  if scan_image base "" "$BASE_IMAGE"; then
    passed+=("${BASE_IMAGE}:${IMAGE_TAG}")
  else
    failed+=("base")
  fi
fi

for harness in "${HARNESS_LIST[@]}"; do
  if [[ ! "$harness" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    log "ERROR: invalid harness name: ${harness}"
    failed+=("$harness")
    continue
  fi

  image="${IMAGE_PREFIX}-${harness}"
  log "=== Scanning ${image}:${IMAGE_TAG} (${harness}) ==="
  if scan_image "$harness" "$harness" "$image"; then
    passed+=("${image}:${IMAGE_TAG}")
  else
    failed+=("$harness")
  fi
done

if [ "$PUSH" != "1" ]; then
  log "PUSH=0: leaving ${#passed[@]} passing image(s) unpushed."
else
  if [ "${#passed[@]}" -eq 0 ]; then
    log "No images passed the scan; nothing to push."
  else
    log "Authenticating to ghcr.io..."
    if ! TOKEN="$(gh auth token)"; then
      log "ERROR: gh auth token failed; cannot push ${#passed[@]} passing image(s)."
      notify "Agent harness images: push failed" \
        "Could not authenticate to GHCR; ${#passed[@]} passing image(s) not pushed." critical
      exit 1
    fi
    GHCR_USERNAME="${GHCR_USERNAME:-$(gh api user --jq .login 2>/dev/null || echo sdobrau)}"
    AUTHFILE="$TMPDIR_WORK/ghcr-auth.json"
    if ! printf '%s' "$TOKEN" | "$CONTAINER_CMD" login \
        --authfile "$AUTHFILE" \
        --username "$GHCR_USERNAME" \
        --password-stdin ghcr.io; then
      log "ERROR: podman login to ghcr.io failed; passing images not pushed."
      notify "Agent harness images: push failed" \
        "GHCR login failed; ${#passed[@]} passing image(s) not pushed." critical
      exit 1
    fi

    pushed=()
    for image in "${passed[@]}"; do
      log "Pushing ${image}..."
      if "$CONTAINER_CMD" push --authfile "$AUTHFILE" "$image"; then
        pushed+=("$image")
        log "PUSHED: ${image}"
        if [ "$NOTIFY_EACH" = "1" ]; then
          notify "Agent image PASSED & pushed" "$image"
        fi
      else
        log "ERROR: push failed for ${image}."
        failed+=("push:${image}")
      fi
    done
    passed=("${pushed[@]}")
  fi
fi

summary="Passed: ${#passed[@]}, failed: ${#failed[@]}"
if [ "${#failed[@]}" -gt 0 ]; then
  log "FAILED: ${failed[*]}"
  log "Summary: ${summary}"
  if [ "$PUSH" = "1" ]; then
    notify "Agent harness images: partial failure" \
      "${summary}. Failed: ${failed[*]}" critical
  else
    notify "Agent harness scans: partial failure" \
      "${summary}. Failed: ${failed[*]}" critical
  fi
  exit 1
fi

log "Summary: ${summary}"
if [ "$PUSH" = "1" ]; then
  notify "Agent harness images: all passed and pushed" \
    "${summary}."
else
  notify "Agent harness scans: all passed" \
    "${summary}."
fi
