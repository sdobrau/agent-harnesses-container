# agent-harnesses-container

Shared-base and per-harness container images for
[agent-shell](https://github.com/xenodium/agent-shell), intended to run inside
an isolated runtime such as Kata Containers (`nerdctl` +
`io.containerd.kata.v2`) or gVisor (Podman + `runsc`).

The images contain no project files, credentials, or API keys. Build with your
host UID/GID, bind-mount only the project directory at `/workspace`, and pass
API keys at runtime for the specific agent session that needs them.

## Architecture

- **Shared base** (`Containerfile.base`):
  `ghcr.io/sdobrau/agent-harness-base`
  - Wolfi base with Node 26, Python 3.12, git, gh, jq, fd, ripgrep, grep,
    coreutils, bash, tini
  - non-root `agent` user matching `AGENT_UID`/`AGENT_GID`
  - read-only-friendly entrypoint, system git credential helper for GitHub CLI
  - no npm/pnpm/yarn/node-gyp/binutils or agent binaries
- **Per-harness images** (`Containerfile`, selected with `--build-arg
  HARNESS=<id>`):
  - `ghcr.io/sdobrau/agent-harness-<id>:latest`
  - small runtime delta from the shared base; each image contains only one
    harness

The shared base is scanned once and pushed once. Each harness image is built,
scanned, and pushed independently, so an OSV problem in one harness does not
block the others.

## Supported harnesses

IDs match agent-shell provider identifiers:

```text
claude-code antigravity auggie cline codebuddy command-code cursor
deepseek devin droid copilot gemini-cli goose hermes junie kimi kiro
mistral-vibe omp codex openclaw opencode pi qoder qwen-code grok-build
```

Installation sources:

- **npm in a Chainguard Node dev builder stage:**
  - `claude-code`, `codex`, `gemini-cli`, `opencode`, `pi`, `qwen-code`,
    `deepseek`, `auggie`, `cline`, `codebuddy`, `command-code`, `copilot`,
    `droid`, `junie`, `kimi`, `openclaw`, `qoder`
- **Native installers / standalone binaries in a Wolfi tools builder stage:**
  - `cursor`, `devin`, `goose`, `kiro`, `grok-build`, `antigravity`, `omp`
- **Python `uv` tool environments in the tools builder stage:**
  - `hermes` (`hermes-agent[acp]`), `mistral-vibe`

Some vendors require interactive login or proprietary accounts
(Antigravity, Copilot, Cursor, Devin, Junie, Kiro, Qoder, etc.). Installing
the CLI does not grant access; authenticate with the provider as appropriate or
use their API-key environment variables.

## Files

- `Containerfile.base` — shared hardened Wolfi runtime base image.
- `Containerfile` — parameterized per-harness image (`--build-arg
  HARNESS=<id>`), with pinned base digests and pinned npm/Python/binary
  versions (`ARG ..._VERSION=...`).
- `osv-scanner.toml` — shared OSV-Scanner exceptions.
- `osv-scanner.d/<harness>.toml` — optional per-harness OSV exception overlay
  appended to `osv-scanner.toml` by the cron script.
- `scripts/update-agent-versions.py` — queries npm for all pinned npm harness
  packages and rewrites `ARG` versions in `Containerfile`.
- `update-and-build.sh` — cron script that updates versions, builds/scans/pushes
  the base and each harness image independently.
- `.github/dependabot.yml` — weekly Dependabot updates for base image digests.

## Build

Build the shared base first:

```bash
podman build \
  --build-arg AGENT_UID="$(id -u)" \
  --build-arg AGENT_GID="$(id -g)" \
  -t ghcr.io/sdobrau/agent-harness-base:latest \
  -f Containerfile.base .
```

Then build one harness image:

```bash
podman build \
  --build-arg BASE_IMAGE=ghcr.io/sdobrau/agent-harness-base:latest \
  --build-arg HARNESS=claude-code \
  -t ghcr.io/sdobrau/agent-harness-claude-code:latest \
  -f Containerfile .
```

Build all harnesses locally with:

```bash
scripts/build-all-harnesses.sh
```

Limit to selected harnesses:

```bash
HARNESSES="claude-code codex deepseek" scripts/build-all-harnesses.sh
```

Use `SKIP_BASE=1` to reuse an already-built base image.

Scan locally built images and push the passing ones:

```bash
scripts/scan-push-harnesses.sh
```

Limit to selected harnesses, scan only, or notify per passing image:

```bash
HARNESSES="claude-code codex deepseek" scripts/scan-push-harnesses.sh
PUSH=0 scripts/scan-push-harnesses.sh
NOTIFY_EACH=1 scripts/scan-push-harnesses.sh
```

The script scans the shared base plus each harness image, reports failures
without blocking the other images, pushes every image whose scan passes, and
ends with a desktop notification (`notify-send` by default, override with
`NOTIFY_CMD`). Notification history is appended to
`${XDG_STATE_HOME:-$HOME/.local/state}/agent-harness-notifications.log`
(override with `NOTIFY_HISTORY_LOG`).

For Kata/nerdctl, build with `nerdctl build` or push the Podman-built image to
GHCR and let nerdctl pull it.

## Usage

The images use `tini` as entrypoint and `sleep infinity` as default command:

```bash
# Ephemeral session (fresh Kata VM per agent-shell session)
nerdctl run --rm -i --runtime io.containerd.kata.v2 \
  --read-only --cap-drop=ALL --security-opt=no-new-privileges \
  --user "$(id -u):$(id -g)" \
  --workdir /workspace -v "$PWD:/workspace:rw" \
  ghcr.io/sdobrau/agent-harness-claude-code:latest \
  claude-agent-acp
```

The wrapper `~/.local/bin/agent-shell-kata` selects the per-harness image
automatically from the command name or from `--harness`:

```bash
agent-shell-kata --harness claude-code "$PWD" claude-agent-acp
agent-shell-kata "$PWD" dsh --profile acp       # infers deepseek
AGENT_SHELL_IMAGE=my-local-image agent-shell-kata "$PWD" ...
```

Useful wrapper overrides:

- `AGENT_SHELL_HARNESS`
- `AGENT_SHELL_IMAGE`
- `AGENT_SHELL_IMAGE_PREFIX` (default `ghcr.io/sdobrau/agent-harness`)
- `AGENT_SHELL_IMAGE_TAG` (default `latest`)
- `AGENT_SHELL_RUNTIME` (default `io.containerd.kata.v2`)
- `AGENT_SHELL_NETWORK` (default `bridge`; use `none` or a filtered CNI
  network)
- `AGENT_SHELL_MEMORY` (default `8g`)
- `AGENT_SHELL_CPUS` (default `6`)
- `AGENT_SHELL_PIDS_LIMIT` (default `512`)
- `AGENT_SHELL_FORWARD_ENV` (extra env var names to forward into the VM)

### Emacs glue

```elisp
(defun my/agent-shell-kata-prefix (buffer)
  (with-current-buffer buffer
    (let* ((config (agent-shell-get-config buffer))
           (id (map-elt config :identifier))
           (root (directory-file-name
                  (expand-file-name (agent-shell-cwd)))))
      (append
       (list "/home/sdobrau/.local/bin/agent-shell-kata")
       (when id (list "--harness" (symbol-name id)))
       (list root)))))

(defun my/agent-shell-kata-resolve-path (path)
  (let* ((cwd (file-name-as-directory (expand-file-name (agent-shell-cwd))))
         (guest "/workspace/")
         (path (expand-file-name path)))
    (cond
     ((string= (file-name-as-directory path) cwd) guest)
     ((string-prefix-p cwd path)
      (concat guest (string-remove-prefix cwd path)))
     ((not agent-shell-text-file-capabilities)
      (error "Refusing to resolve local path with text-file capabilities disabled: %s" path))
     ((string-prefix-p guest path)
      (let ((local (concat cwd (string-remove-prefix guest path))))
        (if (file-in-directory-p local cwd)
            local
          (error "Resolves outside project: %s" path))))
     (t (error "Unexpected path outside workspace: %s" path)))))

(setq agent-shell-command-prefix #'my/agent-shell-kata-prefix)
(setq agent-shell-path-resolver-function #'my/agent-shell-kata-resolve-path)
(setq agent-shell-text-file-capabilities nil)
```

## Cron automation

`update-and-build.sh`:

1. Updates pinned npm harness versions in `Containerfile`.
2. Commits and pushes `Containerfile` if changed.
3. Builds, exports, and OSV-scans the shared base image; aborts on failure.
4. Authenticates to `ghcr.io` and pushes the base.
5. For each harness in `HARNESSES`, builds the harness image, exports and scans
   it with `osv-scanner.toml` plus optional
   `osv-scanner.d/<harness>.toml`, and pushes only if the scan passes.
6. Continues with remaining harnesses if one fails, then exits nonzero if any
   harness failed.

By default `HARNESSES` contains all 26 IDs. Building every harness in one cron
run is large and slow; limit it to the harnesses you actually publish, e.g. in
crontab:

```cron
HARNESSES="claude-code codex gemini-cli deepseek opencode pi qwen-code auggie"
0 6 * * * /home/sdobrau/projects/agent-harnesses-container/update-and-build.sh
```

Other overrides:

```bash
BASE_IMAGE=ghcr.io/sdobrau/agent-harness-base
IMAGE_PREFIX=ghcr.io/sdobrau/agent-harness
OSV_CONFIG=/path/to/osv-scanner.toml
OSV_CONFIG_DIR=/path/to/osv-scanner.d
```

Logs go to `ulog.log`; a lock prevents overlapping runs. The script needs
`git`, `podman`, `gh`, `python3`, `flock`, and `osv-scanner` on `PATH`, plus a
`gh` token with `repo` and package write scopes
(`gh auth refresh -s read:packages,write:packages` if pushes fail).

Pushed images:

```text
ghcr.io/sdobrau/agent-harness-base:<commit-sha>
ghcr.io/sdobrau/agent-harness-base:latest
ghcr.io/sdobrau/agent-harness-<id>:<commit-sha>
ghcr.io/sdobrau/agent-harness-<id>:latest
```

The script needs enough disk space for image archives and outbound network
access to npm, PyPI/uv, GitHub release assets/vendor installers, `ghcr.io`, and
OSV.dev.

## GitHub CLI in the sandbox

The base includes `gh`. Do not bake a token into an image or mount the host
`~/.config/gh`. Pass a narrowly scoped token at runtime only for sessions that
need GitHub access:

```bash
podman run --rm -i \
  --env GH_TOKEN=github_pat_... \
  --env GIT_AUTHOR_NAME="Your Name" \
  --env GIT_AUTHOR_EMAIL="you@example.com" \
  --env GIT_COMMITTER_NAME="Your Name" \
  --env GIT_COMMITTER_EMAIL="you@example.com" \
  ... agent-shell-kata ...
```

`gh` reads `GH_TOKEN`/`GITHUB_TOKEN`, and the base configures
`credential.https://github.com.helper = !gh auth git-credential` system-wide,
so plain HTTPS git commands work without `gh auth setup-git`. Prefer a
fine-grained, short-lived token limited to the specific repository and
permissions needed. Any token injected into the sandbox is readable by code
running inside it; use a host-side broker/proxy for operations that must remain
hidden from the agent.

Pass `GIT_AUTHOR_NAME`, `GIT_AUTHOR_EMAIL`, `GIT_COMMITTER_NAME`, and
`GIT_COMMITTER_EMAIL` as environment variables when starting the container so
the agent can create git commits.

## OSV-Scanner exceptions

`osv-scanner.toml` documents accepted base-image findings with reasons and
expiry dates:

- `expat` — pulled in indirectly by git; no fixed Wolfi package available.
- `python-3.12` — kept for agent scripting tasks; no fixed Wolfi package
  available.
- `sqlite` — dependency of `python-3.12`; no fixed Wolfi package available.
- `serde_json` — Wolfi `ripgrep 16.0.0-r4` embeds vulnerable `serde_json
  1.0.154`; fixed upstream in `>=1.0.157`. Temporary exception until Wolfi
  rebuilds ripgrep or `rg` is replaced/built from source.

All expire on `2027-06-30`. Per-harness findings should go into
`osv-scanner.d/<harness>.toml` with a reason and expiry date rather than
weakening the shared base exceptions.

## Known vulnerabilities and accepted risks

We prioritize harness features and availability over security for the
vulnerable optional images below. **These images are a security risk** and are
not suitable for untrusted code, sensitive credentials, or security-sensitive
environments. Keep them private where possible, use hardening/network
restrictions, and review the exceptions when they expire on `2027-06-30`.

Fixed during image build:

- `mistral-vibe` — upgraded `filelock>=4.3.0`, `opentelemetry-api>=1.45.2`
  (31 findings cleared; scan passes).
- `devin` — removed the bundled `libexec/devin-telemetry` Go helper binary
  (6 Go stdlib findings cleared; scan passes).
- `qwen-code` — re-exported and scanned cleanly (the earlier failure was an
  interrupted export, not a vulnerability).
- `hermes` — upgraded `certifi>=2026.10.18`, `cryptography>=50.0.0`,
  `pillow>=13.0.0`, `pyjwt>=2.15.0` (80 findings reduced to 4 no-fix
  advisories; those 4 still need the exception below).

Accepted vendor-bundled / unfixable vulnerabilities by per-harness OSV
exception:

- `codebuddy` — **39 findings (3 High)** in compiled Go binaries bundled by
  Tencent: Go stdlib `1.26.4`, `brotli`, `klauspost/compress`,
  `golang.org/x/crypto`, `golang.org/x/text`. Cannot be patched without a
  vendor rebuild. Exception: `osv-scanner.d/codebuddy.toml`.
- `junie` — **62 findings (1 Critical / 27 High)** in bundled JVM/Maven
  dependencies (Netty, Jackson, Guava, Logback, Log4j, Nimbus JOSE, JGit,
  Commons Compress, etc.) shipped by JetBrains. Cannot be patched without a
  vendor rebuild. Exception: `osv-scanner.d/junie.toml`.
- `hermes` — **4 no-fix advisories** remain: 3 in `hermes-agent 0.19.0` and 1
  in `pillow 13.0.0` (latest upstream). Exception:
  `osv-scanner.d/hermes.toml`.
