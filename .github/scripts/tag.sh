#!/usr/bin/env bash
# Tag HEAD with the next version and start the release workflow. With nothing new
# to tag, start the release of the latest version in HEAD if it is still missing.
set -euo pipefail

version=$(bash "$(dirname "${BASH_SOURCE[0]}")/next-version.sh")
if [ -n "$version" ]; then
    git tag "$version"
    git push origin "refs/tags/$version"
else
    version=$(git tag --merged HEAD | grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' | sort -V | tail -n 1) ||
        version=
    if [ -z "$version" ]; then
        echo "Nothing to release: no commit needs one, or a later version already contains this commit."
        exit 0
    fi
    if gh release view "$version" > /dev/null 2>&1; then
        echo "$version is already released."
        exit 0
    fi
fi
# A tag pushed with GITHUB_TOKEN starts no workflow, so dispatch the release.
gh workflow run release.yml --ref "$version"
