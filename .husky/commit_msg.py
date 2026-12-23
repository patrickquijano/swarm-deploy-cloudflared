#!/usr/bin/env python3
"""Validate the commit message (commitlint, 72-char header, imperative heuristic) and pre-check signing config.

CLI: `commit_msg.py [--skip-message] [--skip-signing] [--pm=npm|pnpm|yarn|bun] <message-file>`, run by the
`commit-msg` hook. Prints one status line per check. Exit 0 = every check passed; 1 = a check failed or the
arguments are invalid (commitlint runs from the parent of `.husky/` so it finds its config).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import NoReturn

LABEL = "cdk commit-msg"
MAX_HEADER = 72
USAGE = "usage: python3 .husky/commit_msg.py [--skip-message] [--skip-signing] [--pm=npm|pnpm|yarn|bun] <message-file>"

# Commitlint command per package manager, from the commitlint local setup guide.
COMMITLINT = {
    "npm": ("npx", ["--no", "--", "commitlint"]),
    "pnpm": ("pnpm", ["commitlint"]),
    "yarn": ("yarn", ["commitlint"]),
    "bun": ("bun", ["commitlint"]),
}
LOCKFILES = [
    ("pnpm-lock.yaml", "pnpm"),
    ("yarn.lock", "yarn"),
    ("bun.lock", "bun"),
    ("bun.lockb", "bun"),
    ("package-lock.json", "npm"),
]

# Imperative verbs that end in -ed/-ing, so the past-tense heuristic skips them.
IMPERATIVE_EXCEPTIONS = frozenset(
    {
        *("bleed", "breed", "bring", "cling", "embed", "exceed", "feed", "fling", "heed", "need"),
        *("ping", "proceed", "ring", "seed", "shed", "shred", "sing", "sling", "speed", "spring"),
        *("sting", "string", "succeed", "swing", "wed", "weed", "wring"),
    }
)


@dataclass
class Run:
    """A finished command: `status` is None when it could not start, with the reason in `error`."""

    status: int | None
    stdout: str = ""
    stderr: str = ""
    error: str = ""


def _run(argv: Sequence[str], cwd: str | None, timeout: int) -> Run:
    try:
        result = subprocess.run(
            list(argv), capture_output=True, text=True, cwd=cwd, timeout=timeout, check=False, encoding="utf-8"
        )
    except (OSError, subprocess.TimeoutExpired) as err:
        return Run(None, error=str(err))
    return Run(result.returncode, result.stdout, result.stderr)


def _read_file(path: str) -> str:
    return Path(path).read_text(encoding="utf-8", errors="replace")


def _exists(path: str) -> bool:
    return Path(path).exists()


def _home() -> str:
    return str(Path.home())


def _error(line: str) -> None:
    print(line, file=sys.stderr)


@dataclass
class Deps:
    """Side effects, replaced by stubs in tests. `package_dir` is the parent of `.husky/`."""

    run: Callable[[Sequence[str], str | None, int], Run] = _run
    read_file: Callable[[str], str] = _read_file
    exists: Callable[[str], bool] = _exists
    which: Callable[[str], str | None] = shutil.which
    home: Callable[[], str] = _home
    package_dir: str = str(Path(__file__).resolve().parent.parent)
    log: Callable[[str], None] = print
    error: Callable[[str], None] = _error


def git_config(key: str, deps: Deps, *options: str) -> str:
    """Return a git config value, or "" when unset."""
    result = deps.run(["git", "config", *options, "--get", key], None, 15)
    return result.stdout.strip() if result.status == 0 else ""


def comment_char(deps: Deps) -> str:
    """Return core.commentChar when it is a single character; otherwise git's default "#"."""
    value = git_config("core.commentChar", deps)
    return value if len(value) == 1 else "#"


def read_subject(file: str, deps: Deps) -> str:
    """Return the first non-empty, non-comment line of the message."""
    prefix = comment_char(deps)
    for line in re.split(r"\r?\n", deps.read_file(file)):
        if not line.startswith(prefix) and line.strip() != "":
            return line.strip()
    return ""


def package_manager(pm_flag: str | None, deps: Deps) -> str:
    """Return the `pm_flag`, else the `packageManager` name, else the first lockfile match; npm by default.

    Lockfiles are looked up in the package dir, then the git root.
    """
    if pm_flag:
        return pm_flag
    try:
        data = json.loads(deps.read_file(os.path.join(deps.package_dir, "package.json")))
        field = data.get("packageManager") if isinstance(data, dict) else None
        name = field.split("@")[0] if isinstance(field, str) else None
        if name in COMMITLINT:
            return name
    except (FileNotFoundError, json.JSONDecodeError):
        pass  # Missing or invalid package.json falls through to lockfiles.
    root = deps.run(["git", "rev-parse", "--show-toplevel"], None, 15).stdout.strip()
    for directory in [d for d in (deps.package_dir, root) if d]:
        for lockfile, manager in LOCKFILES:
            if deps.exists(os.path.join(directory, lockfile)):
                return manager
    return "npm"


def run_commitlint(file: str, pm_flag: str | None, deps: Deps) -> Run:
    """Run commitlint with the package manager's command from the commitlint docs."""
    cmd, args = COMMITLINT[package_manager(pm_flag, deps)]
    return deps.run([deps.which(cmd) or cmd, *args, "--edit", file], deps.package_dir, 120)


def header_length_error(subject: str) -> str:
    """Return an error when the header is over MAX_HEADER UTF-16 units (commitlint's count)."""
    length = len(subject.encode("utf-16-le")) // 2
    return f"header is {length} characters; max is {MAX_HEADER}" if length > MAX_HEADER else ""


def imperative_error(subject: str) -> str:
    """Return an error when the description's first word looks past tense or progressive."""
    index = subject.find(": ")
    if index == -1:
        return ""
    words = subject[index + 2 :].split()
    word = words[0].lower() if words else ""
    if re.search(r"(ed|ing)\Z", word) and word not in IMPERATIVE_EXCEPTIONS:
        return 'subject must be imperative ("add", not "added")'
    return ""


def check_message(file: str, subject: str, pm_flag: str | None, deps: Deps) -> list[str]:
    """Return the list of problems found in the commit message."""
    errors: list[str] = []
    lint = run_commitlint(file, pm_flag, deps)
    if lint.status != 0:
        errors.append((lint.stdout + lint.stderr).strip() or lint.error or "commitlint failed")
    # commitlint's trailer-exists is case-sensitive; GitHub reads co-authors in any case.
    if re.search(r"^co-[a-z-]*:", deps.read_file(file), re.IGNORECASE | re.MULTILINE):
        errors.append("Co- trailers are not allowed")
    imperative = imperative_error(subject)
    if imperative:
        errors.append(imperative)
    return errors


def expand_home(path: str, deps: Deps) -> str:
    """Expand a leading "~" to the home directory."""
    return deps.home() + path[1:] if path.startswith("~") else path


def public_key(signing_key: str, deps: Deps) -> str:
    """Return "<type> <base64>" from a literal key or a key file path (private paths use the sibling .pub)."""
    literal = re.sub(r"^key::", "", signing_key)
    key_path = expand_home(literal, deps)
    pub_path = key_path if key_path.endswith(".pub") else f"{key_path}.pub"
    if re.match(r"(ssh-|ecdsa-|sk-)", literal):
        text = literal
    else:
        text = deps.read_file(pub_path if deps.exists(pub_path) else key_path)
    return " ".join(text.split()[:2])


def signing_error(deps: Deps) -> str:
    """Return the reason signing would fail, or "" when it is configured."""
    if git_config("commit.gpgsign", deps, "--type=bool") != "true":
        return "commit.gpgsign is not true"
    # OpenPGP and X.509 fall back to the committer identity; only SSH needs a key.
    if git_config("gpg.format", deps) != "ssh":
        return ""
    signing_key = git_config("user.signingkey", deps)
    if not signing_key:
        return "user.signingkey is not set"

    allowed = git_config("gpg.ssh.allowedSignersFile", deps)
    if not allowed:
        return "gpg.ssh.allowedSignersFile is not set"
    allowed_path = expand_home(allowed, deps)
    if not deps.exists(allowed_path):
        return f"allowed signers file not found: {allowed_path}"

    try:
        key = public_key(signing_key, deps)
    except OSError as err:
        return f"cannot read signing key: {err}"
    if not key:
        return "signing key is empty"
    return "" if key in deps.read_file(allowed_path) else "signing key is not in the allowed signers file"


def report(ok: bool, label: str, subject: str, details: Sequence[str], deps: Deps) -> None:
    """Print a status line followed by indented details."""
    deps.log(f'{"✅" if ok else "❌"} {label}: "{subject}"')
    for detail in details:
        deps.log("\n".join("   " + line for line in detail.split("\n")))


class UsageError(Exception):
    """Invalid command line; the hook prints the usage line and rejects the commit."""


class _Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        raise UsageError(message)


@dataclass
class Parsed:
    """Parsed command line: the skip flags, the optional package manager, and the resolved message file."""

    skip_message: bool
    skip_signing: bool
    pm: str | None
    file: str


def parse_args(argv: Sequence[str]) -> Parsed | None:
    """Parse `--skip-message`, `--skip-signing`, `--pm=<name>` and the message file; None when invalid."""
    parser = _Parser(prog="commit_msg.py", add_help=False, allow_abbrev=False)
    parser.add_argument("--skip-message", action="store_true")
    parser.add_argument("--skip-signing", action="store_true")
    parser.add_argument("--pm", choices=list(COMMITLINT))
    parser.add_argument("files", nargs="+")
    try:
        args = parser.parse_args(argv)
    except UsageError:
        return None
    return Parsed(args.skip_message, args.skip_signing, args.pm, os.path.abspath(args.files[0]))


def main(argv: Sequence[str], deps: Deps | None = None) -> int:
    """Run the checks for `argv` (without the interpreter and script); return the exit code."""
    d = deps or Deps()
    parsed = parse_args(argv)
    if parsed is None:
        d.error(USAGE)
        return 1
    subject = read_subject(parsed.file, d)
    message_errors: list[str] = []
    length_error = ""
    if not parsed.skip_message:
        message_errors = check_message(parsed.file, subject, parsed.pm, d)
        report(not message_errors, "Commit Message", subject, message_errors, d)
        length_error = header_length_error(subject)
        report(not length_error, "Header Length", subject, [length_error] if length_error else [], d)

    sign_error = ""
    if not parsed.skip_signing:
        sign_error = signing_error(d)
        report(not sign_error, "Signing Setup", subject, [sign_error] if sign_error else [], d)

    return 1 if message_errors or length_error or sign_error else 0


def entry() -> int:
    """Error boundary: an unexpected error prints one stderr line and rejects the commit (exit 1)."""
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8")
    try:
        return main(sys.argv[1:])
    except Exception as err:
        print(f"{LABEL}: {str(err).splitlines()[0][:300] if str(err) else type(err).__name__}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(entry())
