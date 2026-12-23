#!/usr/bin/env bash
# Publish the GitHub release for $TAG and move its major tag.
set -euo pipefail
# The same pattern as next-version.sh.
pattern='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
if [ "$REF_TYPE" != tag ] || [[ ! $TAG =~ $pattern ]]; then
    echo "::error::Run this workflow on a vX.Y.Z tag."
    exit 1
fi
major=${TAG%%.*}
newest() { git tag --list "$1" | grep -E "$pattern" | sort -V | tail -n 1; }

# A rerun or an old tag must not take over "latest" or the major tag.
latest=false
[ "$(newest 'v*')" != "$TAG" ] || latest=true
if ! gh release view "$TAG" > /dev/null 2>&1; then
    gh release create "$TAG" --verify-tag --generate-notes --latest="$latest"
fi
if [ "$(newest "$major.*")" = "$TAG" ]; then
    git tag --force "$major" "refs/tags/$TAG^{commit}"
    git push --force origin "refs/tags/$major"
else
    echo "$major stays where it is: $TAG is not the newest $major release."
fi

{
    echo "### Released $TAG"
    echo "To list it on GitHub Marketplace, edit the release, select"
    echo "\"Publish this Action to the GitHub Marketplace\" and save."
} >> "$GITHUB_STEP_SUMMARY"
