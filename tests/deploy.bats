#!/usr/bin/env bats
# docker, ssh, timeout and uname are stubbed, so no Swarm or tunnel is needed.
# shellcheck disable=SC2016 # stubs and expected text hold a literal $.

bats_require_minimum_version 1.5.0

setup() {
    root=$BATS_TEST_DIRNAME/..
    stubs=$BATS_TEST_TMPDIR/bin
    export RUNNER_TEMP=$BATS_TEST_TMPDIR/run
    export GITHUB_OUTPUT=$BATS_TEST_TMPDIR/output
    export GITHUB_STEP_SUMMARY=$BATS_TEST_TMPDIR/summary
    export LOG=$BATS_TEST_TMPDIR/log
    export REPLICAS='1/1' UPDATE_STATE=''
    mkdir -p "$stubs" "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/app"
    : > "$LOG"

    cat > "$stubs/docker" << 'EOF'
#!/usr/bin/env bash
echo "docker $*" >> "$LOG"
case "$*" in
    *"info --format"*) echo "active true" ;;
    *"stack deploy"*) echo "IMAGE_TAG=${IMAGE_TAG-} KEY=${INPUT_SSH_PRIVATE_KEY-unset} services=${services-}" >> "$LOG" ;;
    *"{{.Name}} {{.Replicas}}"*) echo "demo_web $REPLICAS" ;;
    *"stack services"*"{{.Name}}"*) echo demo_web ;;
    *"service inspect"*)
        # The state appears only after the deploy, as a new update would.
        if grep -q "stack deploy" "$LOG" && [ -n "$UPDATE_STATE" ]; then echo "$UPDATE_STATE now"; fi ;;
esac
EOF
    printf '#!/usr/bin/env bash\necho "ssh $*" >> "$LOG"\n' > "$stubs/ssh"
    printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$stubs/timeout"
    printf '#!/usr/bin/env bash\necho Linux\n' > "$stubs/uname"
    chmod +x "$stubs"/*
    PATH=$stubs:$PATH

    echo 'services: {}' > "$BATS_TEST_TMPDIR/app/compose.yaml"
    export INPUT_SSH_HOST=ssh.example.com INPUT_SSH_USERNAME=deploy
    export INPUT_SSH_PRIVATE_KEY=private-key-value INPUT_SSH_KNOWN_HOSTS='ssh.example.com ssh-ed25519 AAAA'
    export INPUT_STACK_NAME=demo INPUT_COMPOSE_FILES=compose.yaml
    export INPUT_WORKING_DIRECTORY=$BATS_TEST_TMPDIR/app
    export INPUT_TIMEOUT=1 POLL_INTERVAL=1
}

deploy() {
    run bash "$root/scripts/deploy.sh"
}

@test "deploys, reports services and removes its files" {
    export INPUT_ENV_VARS=$'# comment\n\nIMAGE_TAG=a=b $c'
    deploy
    [ "$status" -eq 0 ]
    grep -qx 'services=demo_web' "$GITHUB_OUTPUT"
    grep -q 'IMAGE_TAG=a=b $c KEY=unset' "$LOG"
    grep -q 'succeeded' "$GITHUB_STEP_SUMMARY"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
}

@test "env-vars cannot replace the validated inputs" {
    export INPUT_ENV_VARS=$'stack_name=evil\nremote=evil\ncompose_args=evil'
    deploy
    [ "$status" -eq 0 ]
    grep -q 'stack deploy .*compose.yaml demo$' "$LOG"
    run ! grep -q evil "$LOG"
}

@test "env-vars never run command text held by a special bash variable" {
    for name in RANDOM SRANDOM OPTIND HISTCMD; do
        export INPUT_ENV_VARS="$name=a[\$(touch $BATS_TEST_TMPDIR/ran-$name)]"
        deploy
        [ "$status" -eq 0 ]
        [ ! -e "$BATS_TEST_TMPDIR/ran-$name" ]
    done
}

@test "env-vars may not set a read-only name" {
    export INPUT_ENV_VARS='UID=0'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"read-only name UID"* ]]
}

@test "a variable named like a script array reaches Compose" {
    export INPUT_ENV_VARS='services=web'
    deploy
    [ "$status" -eq 0 ]
    grep -q 'services=web$' "$LOG"
}

@test "refuses a line that is not KEY=VALUE without echoing it" {
    export INPUT_ENV_VARS='secret-value'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"not KEY=VALUE"* ]]
    [[ $output != *secret-value* ]]
}

@test "logs in only when registry credentials are given" {
    export INPUT_REGISTRY=ghcr.io INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    deploy
    [ "$status" -eq 0 ]
    grep -q 'login ghcr.io --username bot --password-stdin' "$LOG"
    run ! grep -q 'token-value' "$LOG"
}

@test "does not log in by default or to a public registry" {
    for INPUT_REGISTRY in '' docker.io registry.k8s.io; do
        export INPUT_REGISTRY
        : > "$LOG"
        deploy
        [ "$status" -eq 0 ]
        run ! grep -q ' login ' "$LOG"
    done
}

@test "logs in to Docker Hub without a hostname" {
    export INPUT_REGISTRY=docker.io INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    deploy
    [ "$status" -eq 0 ]
    grep -q ' login --username bot --password-stdin' "$LOG"
}

@test "accepts another registry with a port" {
    export INPUT_REGISTRY=registry.example.com:5000 INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    deploy
    [ "$status" -eq 0 ]
    grep -q 'login registry.example.com:5000 --username bot' "$LOG"
}

@test "rejects a registry that is not a hostname" {
    export INPUT_REGISTRY=--help
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *registry* ]]
}

@test "rejects a registry that needs credentials and has none" {
    export INPUT_REGISTRY=ghcr.io
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *registry-username* ]]
}

@test "rejects a host that could add an SSH directive" {
    export INPUT_SSH_HOST=$'a.example.com\nProxyCommand evil'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *ssh-host* ]]
}

@test "rejects a reserved variable without echoing its value" {
    export INPUT_ENV_VARS='DOCKER_HOST=secret-value'
    deploy
    [ "$status" -eq 1 ]
    [[ $output != *secret-value* ]]
}

@test "rejects half of an Access token" {
    export INPUT_CF_ACCESS_CLIENT_ID=id
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *cf-access-client-secret* ]]
}

@test "rejects a missing Compose file" {
    export INPUT_COMPOSE_FILES=$'compose.yaml\nmissing.yaml'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *missing.yaml* ]]
}

@test "fails and cleans up when the stack does not converge" {
    export REPLICAS='0/1'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Not converged"* ]]
    grep -q 'failed' "$GITHUB_STEP_SUMMARY"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
}

@test "fails when this update rolled back" {
    export UPDATE_STATE=rollback_completed
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"rollback_completed"* ]]
}

@test "replica columns" {
    . "$root/scripts/lib.sh"
    converged '3/3 (max 1 per node)'
    converged '0/1 (1/1 completed)'
    converged '0/0'
    run ! converged '2/3 (max 1 per node)'
    run ! converged '0/1 (0/1 completed)'
    run ! converged ''
}
