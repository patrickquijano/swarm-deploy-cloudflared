# Swarm Deploy via Cloudflare Tunnel

Public composite GitHub Action that deploys a Docker Swarm stack from one or more Compose files through a cloudflared tunnel. Linux runners only.

## Layout

- `action.yml`: inputs, outputs and step wiring only.
- `scripts/deploy.sh`: the whole deployment in one step, with helpers in `lib.sh`.
- `.github/scripts/`: release helpers used by the workflows.
- `tests/`: Bats tests that stub external commands such as `docker`, `ssh`, `gh` and `pnpm`. The Bats tests need no real Swarm or tunnel; `tests/real/` is deployed by the real deploy workflow.
- `.github/workflows/`: checks, tagging, release and a manual real deploy.

## Commands

- `pnpm install`: install tooling and Git hooks.
- `pnpm lint`: the lockfile marker count, actionlint, ShellCheck, yamllint, markdownlint, ESLint (JSON and JavaScript) and Ruff.
- `pnpm format`: apply Prettier, shfmt, Ruff and yamlfmt. `pnpm format:check` only checks.
- `pnpm test`: run the Bats tests.

Use pnpm only; never add an npm or Yarn lockfile. Before committing `pnpm-lock.yaml`, check `grep -c '^---' pnpm-lock.yaml` prints 2; CI rejects extra copies.

## Action rules

- Pass inputs to scripts through `env:`; never put `${{ }}` inside `run:`.
- Never write to `GITHUB_ENV`, `~/.ssh` or the caller's checkout; use `$RUNNER_TEMP`.
- Never put secrets on a command line.
- Validate every input that reaches an SSH config, a path or a command.
- Keep strict host key checking on.
- Pin container images by digest and third-party actions by commit SHA.
- Cleanup runs from an exit trap and must not stop at the first failure.
- When inputs or outputs change, update `README.md` in the same commit.
- Verify: run `pnpm lint` and `pnpm test`, then review the diff against these rules.

## Git and releases

- SemVer tags `vX.Y.Z` with a moving major tag `vX`.
- Only `feat`, `fix`, `perf`, `refactor`, `revert` and breaking commits, plus git's own `Revert "…"` subjects, make a new version.
- Type a `cloudflared` image bump `fix:`; a `build:` commit releases nothing.
- To retract a release, delete its tag too: a later push to `main` releases a latest tag that has none.
- Marketplace publishing is manual, from the GitHub release page.
- Verify: `git tag --list 'v*'`.

## Definition of done

- `pnpm lint`, `pnpm format:check` and `pnpm test` pass.
- Each new commit has a good signature (`git log --show-signature -1`).

## Changes

- Change only what the task needs.
- Mention unrelated dead code instead of deleting it.

## Boundaries

- Ask before deleting files you did not create or discarding uncommitted work.
- Ask before force-pushing, rewriting history or committing to `main`.
- Ask before pushing, tagging, releasing or publishing to Marketplace.

## Precedence

- User request, then path rules, then this file and `.claude/rules/`, then skills.
- Trade-offs: correctness, security, clarity, simplicity, maintainability, testability, then measured performance.
- On conflict, the earlier one wins; ask if two at the same level disagree.

## Maintenance

- Update these rules when a command, path or convention changes.
- Record a resolved recurring issue in Claude auto memory.
