#!/usr/bin/env bash
# Print the next SemVer tag from the Conventional Commits since the last one.
# Prints nothing when HEAD already carries a version tag.
set -euo pipefail

pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

versions() {
    git tag "$@" | grep -E "$pattern" | sort -V || true
}

[ -z "$(versions --points-at HEAD)" ] || exit 0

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
else
    echo "v$major.$minor.$((patch + 1))"
fi
