#!/usr/bin/env bats
# gh is stubbed and the remote is a local bare repository.
# shellcheck disable=SC2016 # the stub holds a literal $.

bats_require_minimum_version 1.5.0

setup() {
    script=$BATS_TEST_DIRNAME/../.github/scripts/tag.sh
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
    export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
    export LOG=$BATS_TEST_TMPDIR/log RELEASED=no
    : > "$LOG"
    mkdir "$BATS_TEST_TMPDIR/bin"
    cat > "$BATS_TEST_TMPDIR/bin/gh" << 'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$LOG"
[ "$1 $2" != 'release view' ] || [ "$RELEASED" = yes ]
EOF
    chmod +x "$BATS_TEST_TMPDIR/bin/gh"
    PATH=$BATS_TEST_TMPDIR/bin:$PATH
    git init --quiet --bare "$BATS_TEST_TMPDIR/remote.git"
    git init --quiet "$BATS_TEST_TMPDIR/work"
    cd "$BATS_TEST_TMPDIR/work" || return
    git remote add origin "$BATS_TEST_TMPDIR/remote.git"
    commit 'chore: start'
}

commit() {
    git commit --quiet --allow-empty --message "$1"
}

@test "tags a new version, pushes it and starts the release" {
    run bash "$script"
    [ "$status" -eq 0 ]
    git ls-remote --exit-code origin refs/tags/v0.1.0
    grep -qx 'gh workflow run release.yml --ref v0.1.0' "$LOG"
}

@test "a rerun starts the release that is missing" {
    git tag v0.1.0
    run bash "$script"
    [ "$status" -eq 0 ]
    grep -qx 'gh workflow run release.yml --ref v0.1.0' "$LOG"
}

@test "a rerun leaves a published release alone" {
    git tag v0.1.0
    export RELEASED=yes
    run bash "$script"
    [ "$status" -eq 0 ]
    [[ $output == *"already released"* ]]
    run ! grep -q 'workflow run' "$LOG"
}

@test "an older commit gets no tag and starts nothing" {
    commit 'fix: later'
    git tag v0.1.0
    git checkout --quiet HEAD~1
    run bash "$script"
    [ "$status" -eq 0 ]
    [[ $output == *"later version already contains this commit"* ]]
    [ "$(git tag --list)" = v0.1.0 ]
    [ ! -s "$LOG" ]
}

@test "a commit with nothing to release gets no tag" {
    git tag v0.1.0
    commit 'docs: explain it'
    export RELEASED=yes
    run bash "$script"
    [ "$status" -eq 0 ]
    [[ $output == *"already released"* ]]
    [ "$(git tag --list)" = v0.1.0 ]
    run ! grep -q 'workflow run' "$LOG"
}

@test "a later commit starts a release that never started" {
    git tag v0.1.0
    commit 'docs: explain it'
    run bash "$script"
    [ "$status" -eq 0 ]
    [ "$(git tag --list)" = v0.1.0 ]
    grep -qx 'gh workflow run release.yml --ref v0.1.0' "$LOG"
}
