#!/usr/bin/env bats
# Signs with a throwaway SSH key in a temporary repository.

setup() {
    script=$BATS_TEST_DIRNAME/../.husky/post_commit.py
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export HOME=$BATS_TEST_TMPDIR/home
    export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
    export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
    mkdir -p "$HOME"
    cd "$BATS_TEST_TMPDIR" || return
    ssh-keygen -q -t ed25519 -N '' -f key
    echo "test@example.com $(cat key.pub)" > signers
    git init --quiet
    git config gpg.format ssh
    git config user.signingkey "$BATS_TEST_TMPDIR/key"
    git config gpg.ssh.allowedSignersFile "$BATS_TEST_TMPDIR/signers"
}

@test "reports a signed commit" {
    git commit --quiet --allow-empty --gpg-sign --message 'fix: signed'
    run python3 "$script"
    [ "$status" -eq 0 ]
    [[ $output == *'✅ Signed: "fix: signed"'* ]]
}

@test "reports why an unsigned commit fails, without failing" {
    git commit --quiet --allow-empty --message 'fix: unsigned'
    run python3 "$script"
    [ "$status" -eq 0 ]
    [[ $output == *'❌ Signed: "fix: unsigned"'* ]]
    [[ $output == *'commit has no signature'* ]]
}
