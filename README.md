# agent-harnesses-container

A container image with popular AI coding-agent harnesses for use with
[agent-shell](https://github.com/xenodium/agent-shell) inside an isolated
runtime such as gVisor (Podman + `runsc`) or Kata Containers
(containerd/nerdctl + `io.containerd.kata.v2`).

The image contains no project files, credentials, or API keys. Build it with
your host UID/GID, bind-mount only the project directory at `/workspace`, and
pass API keys at runtime for the specific agent session that needs them.

## Included harnesses

- Claude Code + `claude-agent-acp`
- Codex + `codex-acp`
- Gemini CLI (`gemini --experimental-acp`)
- OpenCode (`opencode acp`)
- Pi (`pi-acp`)
- Qwen Code (`qwen --experimental-acp`)
- DeepSeek Harness (`dsh --profile acp`)
- Auggie (`auggie --acp`)

## Files

- `Containerfile` — hardened multi-user sandbox image with pinned base digest
  and pinned agent versions (`ARG ..._VERSION=...`). Multi-stage build: agents
  are installed with npm in a Chainguard Node builder stage, then copied into a
  minimal Wolfi-base runtime image (no npm/pnpm/yarn/node-gyp/binutils).
- `osv-scanner.toml` — OSV-Scanner exceptions (currently accepted expat,
  python-3.12, sqlite, and serde_json advisories with an expiry date and
  reason).
- `scripts/update-agent-versions.py` — queries the npm registry and rewrites
  the pinned `ARG` versions in `Containerfile`.
- `update-and-build.sh` — cron-friendly script that updates the pinned agent
  versions, builds with Podman, scans with OSV-Scanner, and pushes to GitHub
  Container Registry (`ghcr.io`) after the scan passes. Logs go to `ulog.log`.
- `.github/dependabot.yml` — weekly Dependabot updates for the pinned Node
  base image digest.

## Build

```bash
nerdctl build \
  --build-arg AGENT_UID="$(id -u)" \
  --build-arg AGENT_GID="$(id -g)" \
  -t agent-shell-sandbox:latest \
  -f Containerfile .
```

Or with Docker:

```bash
docker build \
  --build-arg AGENT_UID="$(id -u)" \
  --build-arg AGENT_GID="$(id -g)" \
  -t agent-shell-sandbox:latest \
  -f Containerfile .
```

## Usage

The image uses `tini` as its entrypoint and `sleep infinity` as its default
command, so it works both as an ephemeral per-session sandbox and as a
long-lived VM:

```bash
# Ephemeral session (fresh container/VM per agent-shell session)
nerdctl run --rm -i --runtime io.containerd.kata.v2 \
  --workdir /workspace -v "$PWD:/workspace:rw" \
  agent-shell-sandbox:latest claude-agent-acp

# Long-lived container/VM
nerdctl run -d --name agent-myproject \
  --runtime io.containerd.kata.v2 \
  --workdir /workspace -v "$PWD:/workspace:rw" \
  agent-shell-sandbox:latest
nerdctl exec -i agent-myproject claude-agent-acp
```

## Cron automation

`update-and-build.sh` runs:

1. `scripts/update-agent-versions.py Containerfile` to update pinned npm
   agent versions.
2. Commits and pushes `Containerfile` to `origin/main` if it changed.
3. `podman build` for the updated image.
4. `podman save` + `osv-scanner scan image --config osv-scanner.toml`. If the
   scan still reports findings after configured exceptions, it exits before
   pushing.
5. `podman login` via `gh auth token` and `podman push` for both the commit
   SHA tag and `:latest`.

All output is appended to `~/projects/agent-harnesses-container/ulog.log`.
The script uses a lock file to prevent overlapping cron runs and sets up
rootless Podman cron environment variables.

Example crontab entry:

```cron
0 6 * * * /home/sdobrau/projects/agent-harnesses-container/update-and-build.sh
```

The cron user needs `git`, `podman`, `gh`, `python3`, `flock`, and
`osv-scanner` installed and on `PATH`, plus a `gh` token with `repo` and
package write scopes
(`gh auth refresh -s read:packages,write:packages` if package pushes fail).

Pushed images are:

```text
ghcr.io/sdobrau/agent-harnesses-container:latest
ghcr.io/sdobrau/agent-harnesses-container:<commit-sha>
```

To pull the private package on another machine, authenticate to `ghcr.io` with
a GitHub token/`gh`:

```bash
gh auth token | podman login ghcr.io -u sdobrau --password-stdin
podman pull ghcr.io/sdobrau/agent-harnesses-container:latest
```

The script needs enough disk space for container images and the temporary
image archive, and outbound network access to npm, `ghcr.io`, and OSV.dev.

## GitHub CLI in the sandbox

The final image includes the official GitHub CLI (`gh`). Do not bake a token
into the image or mount your host `~/.config/gh`. Pass a narrowly scoped token
at runtime only to sessions that need GitHub access:

```bash
podman run --rm -i \
  --env GH_TOKEN=github_pat_... \
  --env GIT_AUTHOR_NAME="Your Name" \
  --env GIT_AUTHOR_EMAIL="you@example.com" \
  --env GIT_COMMITTER_NAME="Your Name" \
  --env GIT_COMMITTER_EMAIL="you@example.com" \
  ... agent-shell-sandbox:latest claude-agent-acp
```

`gh` reads `GH_TOKEN`/`GITHUB_TOKEN`. The image also configures a system-wide
git credential helper (`credential.https://github.com.helper = !gh auth
git-credential`), so plain HTTPS `git` commands work without running
`gh auth setup-git`. Prefer a fine-grained, short-lived token limited to the
specific repository and permissions the agent needs. Avoid passing your broad
host `gh auth token`, and remember that any token injected into the sandbox is
readable by code running inside it. For privileged operations, perform them
outside the sandbox or through a narrowly scoped proxy/broker.

Pass `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME`, and
`GIT_COMMITTER_EMAIL` as environment variables when starting the container (or
configure them in the agent's container home) so the agent can create git
commits without a missing-identity error.

## OSV-Scanner exceptions

`osv-scanner.toml` documents accepted findings with reasons and expiry dates:

- `expat` — pulled in indirectly by git; no fixed Wolfi package available.
- `python-3.12` — kept because agents commonly write/run Python; no fixed
  Wolfi package available.
- `sqlite` — dependency of `python-3.12`; no fixed Wolfi package available.
- `serde_json` — Wolfi `ripgrep 16.0.0-r4` embeds vulnerable `serde_json
  1.0.154`; fixed upstream in `>=1.0.157`. Temporary exception until Wolfi
  rebuilds ripgrep or `rg` is replaced/built from source.

All exceptions expire on `2027-06-30`; review them then (or sooner when Wolfi
publishes updated packages).
