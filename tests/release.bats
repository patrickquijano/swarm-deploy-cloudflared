#!/usr/bin/env bats
# gh is stubbed and the remote is a local bare repository.
# shellcheck disable=SC2016 # the stub holds a literal $.

bats_require_minimum_version 1.5.0

setup() {
    script=$BATS_TEST_DIRNAME/../.github/scripts/release.sh
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
    export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
    export LOG=$BATS_TEST_TMPDIR/log GITHUB_STEP_SUMMARY=$BATS_TEST_TMPDIR/summary
    export REF_TYPE=tag
    : > "$LOG"
    mkdir "$BATS_TEST_TMPDIR/bin"
    # A created release is remembered, so "view" finds it on a rerun.
    cat > "$BATS_TEST_TMPDIR/bin/gh" << 'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
case "$1 $2" in
    'release view') [ -e "$LOG.$3" ] ;;
    'release create') : > "$LOG.$3" ;;
esac
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/gh"
    PATH=$BATS_TEST_TMPDIR/bin:$PATH
    git init --quiet --bare "$BATS_TEST_TMPDIR/remote.git"
    git init --quiet "$BATS_TEST_TMPDIR/work"
    cd "$BATS_TEST_TMPDIR/work" || return
    git remote add origin "$BATS_TEST_TMPDIR/remote.git"
    for version in v0.1.0 v0.2.0; do
        git commit --quiet --allow-empty --message "feat: $version"
        git tag "$version"
    done
}

release() {
    TAG=$1 run bash "$script"
}

major_on_remote() {
    git ls-remote origin refs/tags/v0 | cut -f 1
}

@test "the newest tag is latest and moves the major tag" {
    release v0.2.0
    [ "$status" -eq 0 ]
    grep -q 'gh release create v0.2.0 --verify-tag --generate-notes --latest=true' "$LOG"
    [ "$(major_on_remote)" = "$(git rev-parse v0.2.0)" ]
    grep -q 'Released v0.2.0' "$GITHUB_STEP_SUMMARY"
}

@test "an old tag is not latest and leaves the major tag" {
    release v0.1.0
    [ "$status" -eq 0 ]
    grep -q 'gh release create v0.1.0 .*--latest=false' "$LOG"
    [[ $output == *"v0 stays where it is"* ]]
    [ -z "$(major_on_remote)" ]
}

@test "a rerun creates no second release" {
    release v0.2.0
    release v0.2.0
    [ "$status" -eq 0 ]
    [ "$(grep -c 'release create' "$LOG")" -eq 1 ]
}

@test "refuses a ref that is not a version tag" {
    for ref in branch:v0.2.0 tag:v0 tag:main tag:v01.2.3; do
        REF_TYPE=${ref%%:*} release "${ref#*:}"
        [ "$status" -eq 1 ]
        [[ $output == *"vX.Y.Z tag"* ]]
    done
    [ ! -s "$LOG" ]
}
