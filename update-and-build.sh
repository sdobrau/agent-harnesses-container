#!/usr/bin/env bash
# Update pinned agent versions, build with Podman, scan with OSV-Scanner,
# and push to GHCR. Intended to be run from cron.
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
IMAGE="${IMAGE:-ghcr.io/sdobrau/agent-harnesses-container}"
OSV_VERSION="${OSV_VERSION:-2.8.1}"
OSV_SHA256="${OSV_SHA256:-57f5f728d1d2e5fe74c38e9e900d3ce707316b206360cfc3a798eb997d183b1f}"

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

for cmd in git podman curl sha256sum gh python3 flock; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    log "Missing required command: $cmd"
    exit 1
  fi
done

TMPDIR_WORK="$(mktemp -d "${TMPDIR:-/tmp}/agent-harnesses.XXXXXX")"

log "Updating pinned agent harness versions..."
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

SCANNER_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/agent-harnesses-container"
SCANNER="$SCANNER_DIR/osv-scanner-${OSV_VERSION}"
mkdir -p "$SCANNER_DIR"
if [ ! -x "$SCANNER" ] || ! (echo "$OSV_SHA256  $SCANNER" | sha256sum -c - >/dev/null 2>&1); then
  log "Downloading OSV-Scanner v${OSV_VERSION}..."
  scanner_tmp="$SCANNER.tmp.$$"
  curl -fsSL --proto '=https' --tlsv1.2 -o "$scanner_tmp" \
    "https://github.com/google/osv-scanner/releases/download/v${OSV_VERSION}/osv-scanner_linux_amd64"
  echo "$OSV_SHA256  $scanner_tmp" | sha256sum -c -
  chmod +x "$scanner_tmp"
  mv "$scanner_tmp" "$SCANNER"
fi

SHA="$(git rev-parse HEAD)"
ORIGIN="$(git remote get-url origin 2>/dev/null || true)"
case "$ORIGIN" in
  git@github.com:*) ORIGIN="https://github.com/${ORIGIN#git@github.com:}" ;;
esac
ORIGIN="${ORIGIN%.git}"
ORIGIN="${ORIGIN:-https://github.com/sdobrau/agent-harnesses-container}"

log "Building ${IMAGE}:${SHA} and ${IMAGE}:latest with Podman..."
podman build \
  --file Containerfile \
  --build-arg "AGENT_UID=$(id -u)" \
  --build-arg "AGENT_GID=$(id -g)" \
  --label "org.opencontainers.image.source=${ORIGIN}" \
  --label "org.opencontainers.image.revision=${SHA}" \
  --label "org.opencontainers.image.title=agent-harnesses-container" \
  --tag "${IMAGE}:${SHA}" \
  --tag "${IMAGE}:latest" \
  .

ARCHIVE="$TMPDIR_WORK/agent-harnesses-image.tar"
log "Exporting image for OSV scan..."
podman save --format=docker-archive -o "$ARCHIVE" "${IMAGE}:${SHA}"

log "Scanning image with OSV-Scanner..."
if ! "$SCANNER" scan image --archive "$ARCHIVE" --format=table; then
  log "OSV-Scanner found vulnerabilities or failed; image will NOT be pushed."
  exit 1
fi
log "OSV scan passed."

log "Authenticating to ghcr.io and pushing..."
TOKEN="$(gh auth token)"
GHCR_USERNAME="${GHCR_USERNAME:-$(gh api user --jq .login 2>/dev/null || echo sdobrau)}"
AUTHFILE="$TMPDIR_WORK/ghcr-auth.json"
printf '%s' "$TOKEN" | podman login \
  --authfile "$AUTHFILE" \
  --username "$GHCR_USERNAME" \
  --password-stdin ghcr.io

podman push --authfile "$AUTHFILE" "${IMAGE}:${SHA}"
podman push --authfile "$AUTHFILE" "${IMAGE}:latest"

log "Pushed ${IMAGE}:${SHA} and ${IMAGE}:latest"
log "=== cron run finished successfully ==="
