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
  and pinned agent versions (`ARG ..._VERSION=...`).
- `scripts/update-agent-versions.py` — queries the npm registry and rewrites
  the pinned `ARG` versions in `Containerfile`.
- `.github/workflows/update-agent-versions.yml` — scheduled/manual workflow
  that runs the updater on a self-hosted runner and opens or updates a pull
  request.
- `.github/workflows/build-and-push.yml` — builds with Podman on a self-hosted
  runner, scans the image with OSV-Scanner, and publishes it to GitHub
  Container Registry (`ghcr.io`) after the scan passes.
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

## Automated version updates

The `Update agent harness versions` GitHub Actions workflow runs every Monday
at 06:00 UTC on a self-hosted runner and can also be run manually from the
Actions tab. The runner needs `gh`, `python3`, and `git` available. It:

1. Runs `scripts/update-agent-versions.py Containerfile`.
2. Queries the npm registry for each harness package pinned in the Containerfile.
3. Commits any version changes to a branch named `update-agent-versions`.
4. Opens a new pull request or updates the existing open one.

The workflow uses the default `GITHUB_TOKEN` with only `contents: write` and
`pull-requests: write`, and requires the repository setting **Allow GitHub
Actions to create and approve pull requests** to be enabled. No repository
secrets are needed.

Dependabot separately watches the pinned Node base image in the `docker`
ecosystem and opens weekly updates for it.

## Automated image builds

The `Build and push image` workflow runs on pushes to `main`, `v*` tags, and
manually via `workflow_dispatch` using a self-hosted runner with
labels `self-hosted`, `linux`, `x64`, and `container-builder`. It uses Podman
(no Docker required) to build the image, exports it with `podman save` for a
pinned OSV-Scanner scan, and only then logs in and pushes with `podman push`.
A scan failure (vulnerabilities found in the image) stops the workflow before
anything is published. `pull_request` triggers are intentionally not enabled
for the self-hosted workflow; pushes publish to:

```text
ghcr.io/sdobrau/agent-harnesses-container:latest
ghcr.io/sdobrau/agent-harnesses-container:<commit-sha>
```

Version tags (`v*`) also publish an image tag matching the git tag. Images are
built for the runner's native `linux/amd64` architecture. Publishing uses the
built-in `GITHUB_TOKEN` with `packages: write`; no
repository secrets are needed.

The OSV-Scanner binary is downloaded from the pinned `v2.8.1` release and
verified against its SHA-256 checksum before execution.

To pull the private package on another machine, authenticate to `ghcr.io` with
a GitHub token/`gh`:

```bash
gh auth token | podman login ghcr.io -u sdobrau --password-stdin
podman pull ghcr.io/sdobrau/agent-harnesses-container:latest
```

The self-hosted runner user must be able to run Podman (rootless Podman with
user namespaces is fine), have `curl`, `sha256sum`, `python3`, and `gh`
available, enough disk space for container images, and outbound network access
to npm, `ghcr.io`, and the OSV.dev API.
