#!/usr/bin/env bats

setup() {
    script=$BATS_TEST_DIRNAME/../.github/scripts/next-version.sh
    cd "$BATS_TEST_TMPDIR" || return
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
    export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
    git init --quiet
    commit 'chore: start'
}

commit() {
    git commit --quiet --allow-empty --message "$1"
}

next_after() {
    git tag "$1"
    commit "$2"
    run bash "$script"
}

@test "the first version is v0.1.0" {
    run bash "$script"
    [ "$output" = v0.1.0 ]
}

@test "a tagged commit gets no new version" {
    git tag v0.1.0
    run bash "$script"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "a fix raises the patch number" {
    next_after v0.1.0 'fix: repair it'
    [ "$output" = v0.1.1 ]
}

@test "a feature raises the minor number" {
    next_after v0.1.9 'feat(ssh): add it'
    [ "$output" = v0.2.0 ]
}

@test "a breaking change stays below 1.0.0" {
    next_after v0.2.3 'feat!: change it'
    [ "$output" = v0.3.0 ]
}

@test "a breaking change after 1.0.0 raises the major number" {
    next_after v1.2.3 $'fix: change it\n\nBREAKING CHANGE: renamed'
    [ "$output" = v2.0.0 ]
}

@test "versions sort by number and the major tag is ignored" {
    git tag v0.9.0
    git tag v0
    next_after v0.10.0 'fix: repair it'
    [ "$output" = v0.10.1 ]
}

@test "a commit that a later version contains gets no new version" {
    commit 'fix: later'
    git tag v0.1.0
    git checkout --quiet HEAD~1
    run bash "$script"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "a feature followed by a fix raises the minor number" {
    git tag v0.1.0
    commit 'feat: add it'
    commit 'fix: repair it'
    run bash "$script"
    [ "$output" = v0.2.0 ]
}

@test "a breaking change counts when it is not the last commit" {
    git tag v1.2.3
    commit 'feat!: change it'
    commit 'chore: tidy'
    run bash "$script"
    [ "$output" = v2.0.0 ]
}

@test "a scoped breaking change is recognized" {
    next_after v1.2.3 'feat(x)!: change it'
    [ "$output" = v2.0.0 ]
}

@test "a git failure is not read as a first release" {
    GIT_DIR=$BATS_TEST_TMPDIR/missing run bash "$script"
    [ "$status" -ne 0 ]
    [[ $output != *v0.1.0* ]]
}

@test "commits that change no behavior release nothing" {
    git tag v0.1.0
    for type in docs style test build ci chore; do
        commit "$type: tidy it"
    done
    run bash "$script"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "perf, refactor and revert raise the patch number" {
    git tag v0.1.0
    for type in perf refactor revert; do
        git checkout --quiet --detach v0.1.0
        commit "$type(ssh): change it"
        run bash "$script"
        [ "$output" = v0.1.1 ]
    done
}

@test "a breaking change of any type releases" {
    next_after v0.1.0 'build!: drop it'
    [ "$output" = v0.2.0 ]
}

@test "a revert with git's own subject raises the patch number" {
    git tag v0.1.0
    for subject in 'Revert "fix: repair it"' 'Reapply "fix: repair it"'; do
        git checkout --quiet --detach v0.1.0
        commit "$subject"
        run bash "$script"
        [ "$output" = v0.1.1 ]
    done
}
