#!/usr/bin/env bats
# The hook runs from a copy in a temporary repository, with pnpm stubbed.
# shellcheck disable=SC2016 # the stub holds a literal $.

setup() {
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export HOME=$BATS_TEST_TMPDIR/home
    repo=$BATS_TEST_TMPDIR/repo
    mkdir -p "$HOME" "$repo/.husky" "$BATS_TEST_TMPDIR/bin"
    cp "$BATS_TEST_DIRNAME/../.husky/commit_msg.py" "$repo/.husky/"
    echo '{"packageManager": "pnpm@12.30.1"}' > "$repo/package.json"
    printf '#!/usr/bin/env bash\nexit "${LINT_STATUS:-0}"\n' > "$BATS_TEST_TMPDIR/bin/pnpm"
    chmod +x "$BATS_TEST_TMPDIR/bin/pnpm"
    PATH=$BATS_TEST_TMPDIR/bin:$PATH
    cd "$repo" || return
    git init --quiet
    echo 'test@example.com ssh-ed25519 AAAAkey' > signers
    git config commit.gpgsign true
    git config gpg.format ssh
    git config user.signingkey 'key::ssh-ed25519 AAAAkey'
    git config gpg.ssh.allowedSignersFile "$repo/signers"
}

hook() {
    echo "$1" > message
    run python3 .husky/commit_msg.py message
}

@test "accepts a good message with signing set up" {
    hook 'fix: repair it'
    [ "$status" -eq 0 ]
}

@test "rejects what commitlint rejects" {
    export LINT_STATUS=1
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"commitlint failed"* ]]
}

@test "rejects a subject in the past tense" {
    hook 'fix: repaired it'
    [ "$status" -eq 1 ]
    [[ $output == *"must be imperative"* ]]
}

@test "rejects a header over 72 characters" {
    hook "fix: $(printf 'x%.0s' {1..68})"
    [ "$status" -eq 1 ]
    [[ $output == *"header is 73 characters"* ]]
}

@test "accepts every true spelling of commit.gpgsign" {
    for value in yes on 1 TRUE; do
        git config commit.gpgsign "$value"
        hook 'fix: repair it'
        [ "$status" -eq 0 ]
    done
}

@test "rejects signing that is switched off" {
    git config commit.gpgsign no
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"commit.gpgsign is not true"* ]]
}

@test "rejects a missing signing key" {
    git config --unset user.signingkey
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"user.signingkey is not set"* ]]
}

@test "rejects a missing allowed signers setting or file" {
    git config --unset gpg.ssh.allowedSignersFile
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"allowedSignersFile is not set"* ]]
    git config gpg.ssh.allowedSignersFile "$repo/nowhere"
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"allowed signers file not found"* ]]
}

@test "rejects a signing key file that cannot be read" {
    git config user.signingkey "$repo/nowhere"
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"cannot read signing key"* ]]
}

@test "rejects a key that is not an allowed signer" {
    git config user.signingkey 'key::ssh-ed25519 AAAAother'
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"not in the allowed signers file"* ]]
}

@test "rejects an unknown argument" {
    run python3 .husky/commit_msg.py --nope message
    [ "$status" -eq 1 ]
    [[ $output == usage:* ]]
}

@test "rejects a Co- trailer in any letter case" {
    for trailer in Co-Authored-By co-authored-by CO-AUTHORED-BY; do
        hook "fix: repair it"$'\n\n'"$trailer: a <a@example.com>"
        [ "$status" -eq 1 ]
        [[ $output == *"Co- trailers are not allowed"* ]]
    done
}

@test "OpenPGP signing needs no signing key" {
    git config --unset gpg.format
    git config --unset user.signingkey
    hook 'fix: repair it'
    [ "$status" -eq 0 ]
}

@test "rejects an empty signing key file" {
    : > empty.pub
    git config user.signingkey "$repo/empty.pub"
    hook 'fix: repair it'
    [ "$status" -eq 1 ]
    [[ $output == *"signing key is empty"* ]]
}

@test "the config check says it checked the setup" {
    hook 'fix: repair it'
    [[ $output == *"Signing Setup:"* ]]
    [[ $output != *"Signed:"* ]]
}

@test "commitlint rejects a body or a footer" {
    root=$BATS_TEST_DIRNAME/..
    for message in $'fix: repair it\n\nbecause' $'fix: repair it\n\nBREAKING CHANGE: renamed'; do
        run "$root/node_modules/.bin/commitlint" --cwd "$root" <<< "$message"
        [ "$status" -ne 0 ]
    done
    run "$root/node_modules/.bin/commitlint" --cwd "$root" <<< 'fix!: repair it'
    [ "$status" -eq 0 ]
}
