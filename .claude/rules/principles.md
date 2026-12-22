# Engineering principles

- Prefer the simplest script that works; add structure only for a problem the code shows now.
- Keep validation next to the input it guards, using the helpers in `scripts/lib.sh`.
- Report errors with `fail`, naming what to check, and never echo a secret.
- Group long output with `::group::` so a failed run is readable.
- Add a Bats test for each new behavior and each bug fix.
- Tidy only the lines you edit; record larger cleanups as GitHub issues.
- State assumptions and ask when a request is unclear; pair each step of multi-step work with its check.
- Verify: review the diff against this file, then the definition of done in `CLAUDE.md`.
