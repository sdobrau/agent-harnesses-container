#!/usr/bin/env bash
# Update pinned npm harness versions, build the shared base image and
# per-harness images with Podman, scan each with OSV-Scanner, and push only
# images whose scans pass to GHCR. Intended to be run from cron.
set -Eeuo pipefail
umask 077

if [ -z "${HOME:-}" ]; then
  HOME=$(getent passwd "$(id -u)" | cut -d: -f6)
  export HOME
fi
export PATH="$HOME/.local/bin:$HOME/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
fi
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "$XDG_RUNTIME_DIR/bus" ]; then
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
fi

REPO="${REPO:-$HOME/projects/agent-harnesses-container}"
LOG="${LOG:-$REPO/ulog.log}"
BASE_IMAGE="${BASE_IMAGE:-ghcr.io/sdobrau/agent-harness-base}"
IMAGE_PREFIX="${IMAGE_PREFIX:-ghcr.io/sdobrau/agent-harness}"
OSV_CONFIG="${OSV_CONFIG:-$REPO/osv-scanner.toml}"
OSV_CONFIG_DIR="${OSV_CONFIG_DIR:-$REPO/osv-scanner.d}"
HARNESSES="${HARNESSES:-claude-code antigravity auggie cline codebuddy command-code cursor deepseek devin droid copilot gemini-cli goose hermes junie kimi kiro mistral-vibe omp codex openclaw opencode pi qoder qwen-code grok-build}"

cd "$REPO"
exec >>"$LOG" 2>&1

log() {
  printf '[%s] %s\n' "$(date -Is)" "$*"
}

TMPDIR_WORK=""
cleanup() {
  if [ -n "$TMPDIR_WORK" ]; then
    rm -rf "$TMPDIR_WORK"
  fi
}
trap cleanup EXIT
trap 'status=$?; log "ERROR at line $LINENO: $BASH_COMMAND (exit $status)"; exit $status' ERR

log "=== starting agent harnesses cron run ==="

exec 9>"$REPO/.cron.lock"
if ! flock -n 9; then
  log "Another cron run is already in progress; exiting."
  exit 0
fi

for cmd in git podman gh python3 flock osv-scanner; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log "Missing required command: $cmd"
    exit 1
  fi
done

if [ ! -f "$OSV_CONFIG" ]; then
  log "Missing OSV-Scanner config: $OSV_CONFIG"
  exit 1
fi

read -r -a HARNESS_LIST <<< "$HARNESSES"
if [ "${#HARNESS_LIST[@]}" -eq 0 ]; then
  log "HARNESSES is empty; nothing to build."
  exit 1
fi

TMPDIR_WORK="$(mktemp -d "${TMPDIR:-/tmp}/agent-harnesses.XXXXXX")"

log "Updating pinned npm agent harness versions..."
python3 scripts/update-agent-versions.py Containerfile

if ! git diff --quiet -- Containerfile; then
  log "Containerfile changed; committing and pushing..."
  git add Containerfile
  git commit -m "Update AI agent harness versions"
  if git push origin HEAD:main; then
    log "Pushed Containerfile update to origin/main."
  else
    log "WARNING: failed to push Containerfile update to origin/main."
  fi
else
  log "Containerfile unchanged."
fi

SHA="$(git rev-parse HEAD)"
ORIGIN="$(git remote get-url origin 2>/dev/null || true)"
case "$ORIGIN" in
  git@github.com:*) ORIGIN="https://github.com/${ORIGIN#git@github.com:}" ;;
esac
ORIGIN="${ORIGIN%.git}"
ORIGIN="${ORIGIN:-https://github.com/sdobrau/agent-harnesses-container}"

make_osv_config() {
  local harness="$1"
  local out="$2"
  cp "$OSV_CONFIG" "$out"
  if [ -n "$harness" ] && [ -f "$OSV_CONFIG_DIR/${harness}.toml" ]; then
    printf '\n' >> "$out"
    cat "$OSV_CONFIG_DIR/${harness}.toml" >> "$out"
  fi
}

build_and_scan() {
  local kind="$1"
  local name="$2"
  local harness="${3:-}"
  local image="$4"
  local archive="$TMPDIR_WORK/${name}.tar"
  local config="$TMPDIR_WORK/osv-${name}.toml"
  local -a build_args=(
    --file Containerfile
    --build-arg "BASE_IMAGE=${BASE_IMAGE}:${SHA}"
    --label "org.opencontainers.image.source=${ORIGIN}"
    --label "org.opencontainers.image.revision=${SHA}"
    --label "org.opencontainers.image.title=agent-harness-${name}"
    --tag "${image}:${SHA}"
    --tag "${image}:latest"
  )

  if [ "$kind" = "base" ]; then
    build_args=(
      --file Containerfile.base
      --build-arg "AGENT_UID=$(id -u)"
      --build-arg "AGENT_GID=$(id -g)"
      --label "org.opencontainers.image.source=${ORIGIN}"
      --label "org.opencontainers.image.revision=${SHA}"
      --label "org.opencontainers.image.title=agent-harness-base"
      --tag "${image}:${SHA}"
      --tag "${image}:latest"
    )
  else
    build_args+=(--build-arg "HARNESS=${harness}")
  fi

  log "Building ${image}:${SHA} (${kind}${harness:+, $harness})..."
  if ! podman build "${build_args[@]}" .; then
    log "Build failed for ${image} (${name})."
    return 1
  fi

  log "Exporting ${image}:${SHA} for OSV scan..."
  if ! podman save --format=docker-archive -o "$archive" "${image}:${SHA}"; then
    log "Export failed for ${image} (${name})."
    rm -f "$archive"
    return 1
  fi

  make_osv_config "$harness" "$config"
  log "Scanning ${image} with OSV-Scanner using ${config}..."
  if ! osv-scanner scan image --config "$config" --archive "$archive" --format=table; then
    log "OSV-Scanner failed for ${image}; image will NOT be pushed."
    rm -f "$archive"
    return 1
  fi

  rm -f "$archive"
  log "OSV scan passed for ${image}."
  return 0
}

# Build and scan the shared base first. If the base fails, no harness image
# can be trusted to inherit it.
if ! build_and_scan base base "" "${BASE_IMAGE}"; then
  log "Shared base image failed to build or scan; aborting."
  exit 1
fi

log "Authenticating to ghcr.io..."
TOKEN="$(gh auth token)"
GHCR_USERNAME="${GHCR_USERNAME:-$(gh api user --jq .login 2>/dev/null || echo sdobrau)}"
AUTHFILE="$TMPDIR_WORK/ghcr-auth.json"
printf '%s' "$TOKEN" | podman login \
  --authfile "$AUTHFILE" \
  --username "$GHCR_USERNAME" \
  --password-stdin ghcr.io

log "Pushing shared base ${BASE_IMAGE}:${SHA} and ${BASE_IMAGE}:latest..."
podman push --authfile "$AUTHFILE" "${BASE_IMAGE}:${SHA}"
podman push --authfile "$AUTHFILE" "${BASE_IMAGE}:latest"

FAILED_HARNESSES=()
for harness in "${HARNESS_LIST[@]}"; do
  if [[ ! "$harness" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    log "Invalid harness name: ${harness}"
    FAILED_HARNESSES+=("$harness")
    continue
  fi

  image="${IMAGE_PREFIX}-${harness}"
  log "=== ${harness}: ${image} ==="
  if ! build_and_scan harness "$harness" "$harness" "$image"; then
    FAILED_HARNESSES+=("$harness")
    continue
  fi

  if ! podman push --authfile "$AUTHFILE" "${image}:${SHA}" \
     || ! podman push --authfile "$AUTHFILE" "${image}:latest"; then
    log "Push failed for ${image}."
    FAILED_HARNESSES+=("$harness")
    continue
  fi

  log "Pushed ${image}:${SHA} and ${image}:latest"
done

if [ "${#FAILED_HARNESSES[@]}" -gt 0 ]; then
  log "Cron run completed with failed harnesses: ${FAILED_HARNESSES[*]}"
  exit 1
fi

log "=== cron run finished successfully ==="
