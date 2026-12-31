#!/usr/bin/env python3
"""Update pinned npm agent versions in Containerfile ARG lines."""

from __future__ import annotations

import json
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ARG_PACKAGES = {
    "CLAUDE_CODE_VERSION": "@anthropic-ai/claude-code",
    "CLAUDE_ACP_VERSION": "@agentclientprotocol/claude-agent-acp",
    "CODEX_VERSION": "@openai/codex",
    "CODEX_ACP_VERSION": "@agentclientprotocol/codex-acp",
    "GEMINI_CLI_VERSION": "@google/gemini-cli",
    "OPENCODE_VERSION": "opencode-ai",
    "PI_VERSION": "@earendil-works/pi-coding-agent",
    "PI_ACP_VERSION": "pi-acp",
    "QWEN_VERSION": "@qwen-code/qwen-code",
    "DEEPSEEK_VERSION": "@deepseek-ai/dsh",
    "AUGGIE_VERSION": "@augmentcode/auggie",
    "CLINE_VERSION": "cline",
    "CODEBUDDY_VERSION": "@tencent-ai/codebuddy-code",
    "COMMAND_CODE_VERSION": "command-code",
    "COPILOT_VERSION": "@github/copilot",
    "DROID_VERSION": "@factory/cli",
    "JUNIE_VERSION": "@jetbrains/junie",
    "KIMI_VERSION": "@moonshot-ai/kimi-code",
    "OPENCLAW_VERSION": "openclaw",
    "QODER_VERSION": "@qoder-ai/qodercli",
}


def latest_version(package: str, attempts: int = 3, timeout: int = 30) -> str:
    encoded = urllib.parse.quote(package, safe="@")
    url = f"https://registry.npmjs.org/{encoded}/latest"
    last_error: Exception | None = None

    for attempt in range(attempts):
        try:
            request = urllib.request.Request(
                url,
                headers={
                    "Accept": "application/json",
                    "User-Agent": "agent-shell-version-updater",
                },
            )
            with urllib.request.urlopen(request, timeout=timeout) as response:
                data = json.load(response)
            version = data.get("version")
            if not isinstance(version, str) or not version:
                raise ValueError(f"no version field for {package}")
            return version
        except (OSError, ValueError, urllib.error.URLError) as error:
            last_error = error
            if attempt + 1 < attempts:
                time.sleep(2**attempt)

    raise RuntimeError(f"failed to query npm for {package}: {last_error}")


def main() -> int:
    path = Path(sys.argv[1] if len(sys.argv) > 1 else "Containerfile")
    if not path.is_file():
        print(f"error: file not found: {path}", file=sys.stderr)
        return 1

    text = path.read_text(encoding="utf-8")
    changes: list[tuple[str, str, str, str]] = []

    for arg, package in ARG_PACKAGES.items():
        pattern = rf"(?m)^(\s*ARG\s+{re.escape(arg)}=)(\S+)(.*)$"
        match = re.search(pattern, text)
        if not match:
            print(f"warning: ARG {arg} not found in {path}", file=sys.stderr)
            continue

        current = match.group(2)
        latest = latest_version(package)
        if latest == current:
            print(f"{arg}: {current} (up to date)")
            continue

        text, count = re.subn(
            pattern,
            lambda m, version=latest: f"{m.group(1)}{version}{m.group(3)}",
            text,
            count=1,
        )
        if count:
            changes.append((arg, package, current, latest))
            print(f"{arg}: {current} -> {latest} ({package})")

    if changes:
        path.write_text(text, encoding="utf-8")
        print(f"updated {len(changes)} ARG(s) in {path}")
    else:
        print("no updates")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
