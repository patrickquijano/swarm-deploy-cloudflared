#!/usr/bin/env python3
"""Report whether HEAD carries a valid signature; never fail the commit.

CLI: `post_commit.py`, run by the `post-commit` hook. Prints one status line. Exit 0 always, except an unexpected
error, which prints one `cdk post-commit:` line to stderr and exits 1 (the commit already happened).
"""

from __future__ import annotations

import subprocess
import sys
from collections.abc import Callable, Sequence
from dataclasses import dataclass

LABEL = "cdk post-commit"


@dataclass
class Run:
    """A finished git command: `status` is None when it could not start, with the reason in `error`."""

    status: int | None
    stdout: str = ""
    stderr: str = ""
    error: str = ""


def _run(args: Sequence[str]) -> Run:
    try:
        result = subprocess.run(
            ["git", *args], capture_output=True, text=True, timeout=30, check=False, encoding="utf-8"
        )
    except (OSError, subprocess.TimeoutExpired) as err:
        return Run(None, error=str(err))
    return Run(result.returncode, result.stdout, result.stderr)


@dataclass
class Deps:
    """Side effects, replaced by stubs in tests."""

    run: Callable[[Sequence[str]], Run] = _run
    log: Callable[[str], None] = print


def main(argv: Sequence[str], deps: Deps | None = None) -> int:
    """Print the signature status of HEAD; return the exit code, always 0. `argv` is unused."""
    d = deps or Deps()
    subject = d.run(["log", "-1", "--format=%s"]).stdout.strip()
    verify = d.run(["verify-commit", "HEAD"])

    if verify.status == 0:
        d.log(f'✅ Signed: "{subject}"')
    else:
        d.log(f'❌ Signed: "{subject}"')
        reason = (verify.stderr or verify.error).strip() or "commit has no signature"
        d.log("\n".join("   " + line for line in reason.split("\n")))
    return 0


def entry() -> int:
    """Error boundary: an unexpected error prints one stderr line and exits 1."""
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    try:
        return main(sys.argv[1:])
    except Exception as err:
        print(f"{LABEL}: {str(err).splitlines()[0][:300] if str(err) else type(err).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(entry())
