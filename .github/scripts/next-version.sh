#!/usr/bin/env bash
# Print the next SemVer tag from the Conventional Commits since the last one.
# Prints nothing when no commit since the last tag needs a release, or when a
# version tag already contains HEAD, so rerunning an old run cannot tag an older
# commit as the newest version.
set -euo pipefail

pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

# A git failure must stop the script; only "no matching tag" is allowed to pass.
versions() {
    local tags
    tags=$(git tag "$@") || return
    grep -E "$pattern" <<< "$tags" | sort -V || true
}

contained=$(versions --contains HEAD)
[ -z "$contained" ] || exit 0

last=$(versions | tail -n 1)
if [ -z "$last" ]; then
    echo v0.1.0
    exit 0
fi

IFS=. read -r major minor patch <<< "${last#v}"
log=$(git log --format='%s%n%b' "$last..HEAD")

if grep -qE '^([a-z]+(\([^)]*\))?!:|BREAKING[ -]CHANGE:)' <<< "$log"; then
    # Below 1.0.0 a breaking change raises the minor number.
    if [ "$major" -eq 0 ]; then
        echo "v0.$((minor + 1)).0"
    else
        echo "v$((major + 1)).0.0"
    fi
elif grep -qE '^feat(\([^)]*\))?:' <<< "$log"; then
    echo "v$major.$((minor + 1)).0"
# Git and GitHub write their own subject for a revert, such as Revert "fix: x".
elif grep -qE '^((fix|perf|refactor|revert)(\([^)]*\))?:|(Revert|Reapply) ")' <<< "$log"; then
    echo "v$major.$minor.$((patch + 1))"
fi
