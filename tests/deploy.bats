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
phase=before
if grep -q "stack deploy" "$LOG" && [[ $* != *"stack deploy"* ]]; then phase=after; fi
# FAIL_ON is a glob over the arguments; FAIL_WHEN limits it to one side of the deploy.
# shellcheck disable=SC2053
if [ -n "${FAIL_ON-}" ] && [[ $* == $FAIL_ON ]] && [ "${FAIL_WHEN:-$phase}" = "$phase" ]; then
    exit 1
fi
# SHOUT_ON is a glob over the arguments: that call writes a workflow command to stderr.
# shellcheck disable=SC2053
if [ -n "${SHOUT_ON-}" ] && [[ $* == $SHOUT_ON ]]; then
    echo '::add-mask::from-docker' >&2
fi
if [ -n "${HOLD-}" ] && [[ $* == *"{{.Name}} | {{.Replicas}}"* ]]; then
    : > "$HOLD/reached"
    for _ in {1..100}; do
        [ ! -e "$HOLD/release" ] || break
        sleep 0.1
    done
fi
case "$*" in
    *"ps --all"*) echo "${LEFTOVERS-}" ;;
    *"stack ps"*) echo "demo_web.1 Rejected: no such image" ;;
    *"info --format"*) echo "${SWARM_STATE:-active true}" ;;
    *"stack deploy"*) echo "IMAGE_TAG=${IMAGE_TAG-} KEY=${INPUT_SSH_PRIVATE_KEY-unset} services=${services-}" >> "$LOG" ;;
    *"{{.Name}} {{.Replicas}}"*) [ "$REPLICAS" = none ] || echo "demo_web $REPLICAS" ;;
    *"stack services"*"{{.Name}}"*) echo demo_web ;;
    *"service inspect"*)
        # The state appears only after the deploy, as a new update would.
        if [ -n "${OLD_STATE-}" ]; then
            echo "$OLD_STATE then"
        elif [ "$phase" = after ] && [ -n "$UPDATE_STATE" ]; then
            echo "$UPDATE_STATE now"
        fi ;;
esac
EOF
    cat > "$stubs/ssh" << 'EOF'
#!/usr/bin/env bash
echo "ssh $*" >> "$LOG"
# Keep what the script wrote for ssh, because the cleanup removes it.
if [ "$1" = -F ] && [ -f "$(dirname "$2")/cloudflared.env" ]; then
    cp "$2" "$(dirname "$2")/cloudflared.env" "$BATS_TEST_TMPDIR/"
fi
if [ -n "${SSH_SAYS-}" ]; then echo "$SSH_SAYS" >&2; fi
exit "${SSH_STATUS:-0}"
EOF
    printf '#!/usr/bin/env bash\nshift\nexec "$@"\n' > "$stubs/timeout"
    printf '#!/usr/bin/env bash\necho "${OS_NAME:-Linux}"\n' > "$stubs/uname"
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
    [[ $output == *"Input registry has a value that is not allowed"* ]]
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

@test "a failed image pull is named" {
    export FAIL_ON='pull *'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not pull the cloudflared image"* ]]
    run ! grep -q '^ssh ' "$LOG"
}

@test "a failed tunnel shows the SSH log" {
    export SSH_STATUS=255 SSH_SAYS='tunnel-handshake-refused'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not connect"*"tunnel-handshake-refused"* ]]
}

@test "a later failure shows the SSH log too" {
    export SSH_SAYS='channel open failed' FAIL_ON='*stack deploy*'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"channel open failed"* ]]
}

@test "an unreachable Docker stops before the deploy" {
    export FAIL_ON='*info --format*'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not reach Docker"* ]]
    run ! grep -q 'stack deploy' "$LOG"
}

@test "a host that is not a manager stops before the deploy" {
    export SWARM_STATE='active false'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"not a Swarm manager"* ]]
    run ! grep -q 'stack deploy' "$LOG"
}

@test "a refused login stops before the deploy" {
    export INPUT_REGISTRY=ghcr.io INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    export FAIL_ON='* login *'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"refused the login"* ]]
    run ! grep -q 'stack deploy' "$LOG"
}

@test "a failed service listing before the deploy stops it" {
    export FAIL_ON='*stack services --format {{.Name}} demo' FAIL_WHEN=before
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not list the services of demo"* ]]
    run ! grep -q 'stack deploy' "$LOG"
}

@test "a failed inspect before the deploy stops it" {
    export FAIL_ON='*service inspect*' FAIL_WHEN=before
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not inspect the service demo_web"* ]]
    run ! grep -q 'stack deploy' "$LOG"
}

@test "a failed deploy shows the tasks" {
    export FAIL_ON='*stack deploy*'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"no such image"*"stack deploy failed"* ]]
    grep -q 'stack ps --no-trunc demo$' "$LOG"
}

@test "a failed service listing after the deploy is named" {
    export FAIL_ON='*{{.Name}} {{.Replicas}} demo' FAIL_WHEN=after
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not list the services of demo"* ]]
}

@test "a failed inspect after the deploy is named" {
    export FAIL_ON='*service inspect*' FAIL_WHEN=after
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Could not inspect the service demo_web"* ]]
}

@test "a failing container removal still cleans up and keeps the status" {
    export LEFTOVERS=abc123 FAIL_ON='rm --force *'
    deploy
    [ "$status" -eq 0 ]
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
    grep -q 'rm --force abc123' "$LOG"
    export REPLICAS='0/1'
    deploy
    [ "$status" -eq 1 ]
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
}

@test "a TERM during the summary still cleans up" {
    export HOLD=$BATS_TEST_TMPDIR
    bash "$root/scripts/deploy.sh" > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    pid=$!
    for _ in {1..100}; do
        [ ! -e "$HOLD/reached" ] || break
        sleep 0.1
    done
    [ -e "$HOLD/reached" ]
    # The key and the token are already gone while the summary waits on the manager.
    [ -z "$(find "$RUNNER_TEMP" -name id -o -name cloudflared.env)" ]
    kill -TERM "$pid"
    : > "$HOLD/release"
    wait "$pid"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
    grep -q 'succeeded' "$GITHUB_STEP_SUMMARY"
}

@test "a rollback from an earlier deployment is ignored" {
    export OLD_STATE=rollback_completed
    deploy
    [ "$status" -eq 0 ]
}

@test "fails when this update paused" {
    export UPDATE_STATE=paused
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"demo_web is paused"* ]]
}

@test "a stack without services fails" {
    export REPLICAS=none
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"has no services"* ]]
}

@test "the Access token is in the env file and on no command line" {
    export INPUT_CF_ACCESS_CLIENT_ID=token-id INPUT_CF_ACCESS_CLIENT_SECRET=token-secret
    deploy
    [ "$status" -eq 0 ]
    grep -qx 'TUNNEL_SERVICE_TOKEN_ID=token-id' "$BATS_TEST_TMPDIR/cloudflared.env"
    grep -qx 'TUNNEL_SERVICE_TOKEN_SECRET=token-secret' "$BATS_TEST_TMPDIR/cloudflared.env"
    run ! grep -qE 'token-(id|secret)' "$LOG" "$BATS_TEST_TMPDIR/ssh_config"
}

@test "refuses an Access token that holds a newline" {
    export INPUT_CF_ACCESS_CLIENT_ID=token-id INPUT_CF_ACCESS_CLIENT_SECRET=$'secret\nOTHER=1'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"holds a newline"* ]]
}

@test "the SSH config keeps host keys strict and never pulls in the proxy" {
    deploy
    [ "$status" -eq 0 ]
    grep -qx ' *StrictHostKeyChecking yes' "$BATS_TEST_TMPDIR/ssh_config"
    grep -q 'ProxyCommand docker run .*--pull never ' "$BATS_TEST_TMPDIR/ssh_config"
}

@test "rejects a bad value in each guarded input" {
    for pair in ssh-username='a b' stack-name=-x docker-socket=relative.sock timeout=0; do
        input=${pair%%=*}
        variable=INPUT_$(tr 'a-z-' 'A-Z_' <<< "$input")
        run env "$variable=${pair#*=}" bash "$root/scripts/deploy.sh"
        [ "$status" -eq 1 ]
        [[ $output == *"Input $input has a value that is not allowed. Check its format and range."* ]]
    done
}

@test "refuses a runner that is not Linux" {
    export OS_NAME=Darwin
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"Linux runners only"* ]]
}

@test "names a missing tool" {
    for missing in docker ssh timeout; do
        # Only these commands exist, so a real docker or ssh cannot stand in.
        only=$BATS_TEST_TMPDIR/without-$missing
        mkdir "$only"
        ln -s "$(command -v bash)" "$(command -v dirname)" "$only/"
        cp "$stubs"/* "$only/"
        rm "$only/$missing"
        run env PATH="$only" "$BASH" "$root/scripts/deploy.sh"
        [ "$status" -eq 1 ]
        [[ $output == *"no $missing command"* ]]
    done
}

@test "rejects a working directory that does not exist" {
    export INPUT_WORKING_DIRECTORY=$BATS_TEST_TMPDIR/nowhere
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"working-directory does not exist"* ]]
}

@test "rejects an empty list of Compose files" {
    export INPUT_COMPOSE_FILES=
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"names no file"* ]]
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

@test "a working directory that starts with a dash is used" {
    mv "$BATS_TEST_TMPDIR/app" "$BATS_TEST_TMPDIR/-app"
    cd "$BATS_TEST_TMPDIR"
    export INPUT_WORKING_DIRECTORY=-app
    deploy
    [ "$status" -eq 0 ]
}

@test "a POLL_INTERVAL that is not a number stops before the tunnel" {
    export POLL_INTERVAL='1; true'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"POLL_INTERVAL must be a number of seconds"* ]]
    run ! grep -q '^ssh ' "$LOG"
}

@test "the summary lists the services in a table" {
    export HOLD=$BATS_TEST_TMPDIR
    : > "$HOLD/release"
    cat >> "$stubs/docker" << 'EOF'
case "$*" in *"{{.Name}} | {{.Replicas}}"*) echo '| demo_web | 1/1 |' ;; esac
EOF
    deploy
    [ "$status" -eq 0 ]
    grep -qx '| Service | Replicas |' "$GITHUB_STEP_SUMMARY"
    grep -qx '| demo_web | 1/1 |' "$GITHUB_STEP_SUMMARY"
}

@test "Compose files keep the order they are listed in" {
    echo 'services: {}' > "$BATS_TEST_TMPDIR/app/prod.yaml"
    export INPUT_COMPOSE_FILES=$'prod.yaml\ncompose.yaml'
    deploy
    [ "$status" -eq 0 ]
    grep -q -- '--compose-file prod.yaml --compose-file compose.yaml demo$' "$LOG"
}

@test "the action step hands its process to the script, so a cancel reaches it" {
    # The runner signals only the step's own shell.
    grep -qx ' *run: exec bash "$ACTION_PATH/scripts/deploy.sh"' "$root/action.yml"
}

@test "the private client config stops a host credential helper being picked" {
    cat >> "$stubs/docker" << 'EOF'
case "$*" in *' login '*) cat "$DOCKER_CONFIG/config.json" > "$BATS_TEST_TMPDIR/client.json" ;; esac
EOF
    export INPUT_REGISTRY=ghcr.io INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    deploy
    [ "$status" -eq 0 ]
    grep -qxF '{"auths":{"placeholder.invalid":{}}}' "$BATS_TEST_TMPDIR/client.json"
}

@test "a cancel during a long deploy stops it and cleans up at once" {
    export HOLD_DEPLOY=$BATS_TEST_TMPDIR
    sed -i.bak '2a\
if [ -n "${HOLD_DEPLOY-}" ] && [[ $* == *"stack deploy"* ]]; then echo $$ > "$HOLD_DEPLOY/pid"; exec sleep 30; fi
' "$stubs/docker"
    bash "$root/scripts/deploy.sh" > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    pid=$!
    for _ in {1..100}; do
        [ ! -s "$HOLD_DEPLOY/pid" ] || break
        sleep 0.1
    done
    started=$SECONDS
    kill -TERM "$pid"
    # The script exits with 143, so the wait itself reports a failure.
    wait "$pid" || true
    [ $((SECONDS - started)) -lt 10 ]
    run ! kill -0 "$(cat "$HOLD_DEPLOY/pid")"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
    grep -q 'cancelled' "$GITHUB_STEP_SUMMARY"
}

# Fails unless line $1 of the output sits inside a stop-commands block.
inside_stop_commands() {
    awk -v wanted="$1" '
        /^::stop-commands::/ { token = substr($0, 18); next }
        token != "" && $0 == "::" token "::" { token = ""; next }
        index($0, wanted) { found = 1; if (token == "") exit 1 }
        END { if (!found) exit 1 }
    ' <<< "$output"
}

@test "the SSH log cannot issue workflow commands" {
    export SSH_STATUS=255 SSH_SAYS='::add-mask::from-the-server'
    deploy
    [ "$status" -eq 1 ]
    inside_stop_commands '::add-mask::from-the-server'
    [[ $output == *"::error title=SSH tunnel::"* ]]
}

@test "task errors cannot issue workflow commands" {
    export FAIL_ON='*stack deploy*'
    deploy
    [ "$status" -eq 1 ]
    inside_stop_commands 'no such image'
}

@test "server text on stderr stays inside the quoted block" {
    cat >> "$stubs/docker" << 'EOF'
case "$*" in *"stack deploy"*) echo '::add-mask::from-stderr' >&2 ;; esac
EOF
    run --separate-stderr bash "$root/scripts/deploy.sh"
    [ "$status" -eq 0 ]
    [[ $stderr != *add-mask* ]]
    inside_stop_commands '::add-mask::from-stderr'
}

@test "a cancel during the tunnel connect still prints the SSH log" {
    export HOLD_SSH=$BATS_TEST_TMPDIR
    sed -i.bak '2a\
if [ -n "${HOLD_SSH-}" ] && [[ $* == *" -f -N -M "* ]]; then echo tunnel-is-waiting >&2; echo $$ > "$HOLD_SSH/pid"; exec sleep 30; fi
' "$stubs/ssh"
    # The size limit stops a log that feeds itself from filling the disk.
    (ulimit -f 2048 && exec bash "$root/scripts/deploy.sh") > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    pid=$!
    for _ in {1..100}; do
        [ ! -s "$HOLD_SSH/pid" ] || break
        sleep 0.1
    done
    kill -TERM "$pid"
    wait "$pid" || true
    grep -qx 'tunnel-is-waiting' "$BATS_TEST_TMPDIR/out"
    grep -q 'cancelled' "$GITHUB_STEP_SUMMARY"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
}

@test "the background SSH client does not hold the step's output open" {
    # The master outlives the call that starts it, with whatever it inherited.
    sed -i.bak '2a\
if [[ $* == *" -f -N -M "* ]]; then sleep 8 > /dev/null 2>&1 & fi
' "$stubs/ssh"
    started=$SECONDS
    deploy
    [ "$status" -eq 0 ]
    [ $((SECONDS - started)) -lt 6 ]
}

@test "Docker errors cannot issue workflow commands" {
    export INPUT_REGISTRY=ghcr.io INPUT_REGISTRY_USERNAME=bot INPUT_REGISTRY_PASSWORD=token-value
    for SHOUT_ON in 'pull *' '*info --format*' '* login *' '*stack services --format {{.Name}} demo' \
        '*{{.Name}} {{.Replicas}} demo' '*service inspect*'; do
        export SHOUT_ON
        : > "$LOG"
        run --separate-stderr bash "$root/scripts/deploy.sh"
        [ "$status" -eq 0 ]
        [[ $stderr != *add-mask* ]]
        inside_stop_commands '::add-mask::from-docker'
    done
}

@test "the final service listing cannot issue workflow commands" {
    cat >> "$stubs/docker" << 'EOF'
# A name is checked, so the text rides in the replica column, after a carriage return.
case "$*" in *"{{.Name}} {{.Replicas}}"*) printf 'demo_job 1/1 \r::add-mask::in-listing\n' ;; esac
EOF
    deploy
    [ "$status" -eq 0 ]
    inside_stop_commands '::add-mask::in-listing'
}

@test "an update status cannot add a line to the error" {
    export UPDATE_STATE=$'rollback_completed\n::add-mask::in-status'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"demo_web is rollback_completed."* ]]
    [[ $output != *in-status* ]]
}

@test "a cancel just after a command starts still stops it" {
    sed -i.bak '2a\
if [ -n "${HOLD_PULL-}" ] && [ "$1" = pull ]; then exec sleep 30; fi
' "$stubs/docker"
    # The signal lands before the script has done anything with the new process ID:
    # at the first command that reads $!, whichever that is.
    cat > "$BATS_TEST_TMPDIR/cancel.sh" << 'EOF'
set -T
cancel_on_first_job() {
    case $1 in
        *'$!'*)
            if [ ! -e "$BATS_TEST_TMPDIR/job" ]; then
                echo "$!" > "$BATS_TEST_TMPDIR/job"
                kill -TERM $$
            fi
            ;;
    esac
}
trap 'cancel_on_first_job "$BASH_COMMAND"' DEBUG
EOF
    HOLD_PULL=1 BASH_ENV=$BATS_TEST_TMPDIR/cancel.sh bash "$root/scripts/deploy.sh" > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    rc=0
    wait "$!" || rc=$?
    [ "$rc" -eq 143 ]
    job=$(cat "$BATS_TEST_TMPDIR/job")
    for _ in {1..20}; do
        kill -0 "$job" 2> /dev/null || break
        sleep 0.1
    done
    run ! kill -0 "$job"
}

# Makes "stack deploy" run the commands read from standard input, then cancels the
# script once the stub has written its process ID.
cancel_a_held_deploy() {
    {
        echo 'if [[ $* == *"stack deploy"* ]]; then'
        cat
        echo 'fi'
    } > "$BATS_TEST_TMPDIR/hold"
    sed -i.bak "2r $BATS_TEST_TMPDIR/hold" "$stubs/docker"
    bash "$root/scripts/deploy.sh" > "$BATS_TEST_TMPDIR/out" 2>&1 3>&- &
    pid=$!
    for _ in {1..100}; do
        [ ! -s "$BATS_TEST_TMPDIR/pid" ] || break
        sleep 0.1
    done
    kill -TERM "$pid"
    wait "$pid" || true
}

@test "a cancelled command cannot issue workflow commands on its way out" {
    cancel_a_held_deploy << 'EOF'
sleep 30 &
trap "kill $!; sleep 0.5; echo ::add-mask::after-term; exit 0" TERM
echo $$ > "$BATS_TEST_TMPDIR/pid"
wait
EOF
    sleep 1
    output=$(cat "$BATS_TEST_TMPDIR/out")
    inside_stop_commands '::add-mask::after-term'
}

@test "a command that ignores a cancel is killed" {
    started=$SECONDS
    cancel_a_held_deploy << 'EOF'
trap "" TERM
echo $$ > "$BATS_TEST_TMPDIR/pid"
exec sleep 30
EOF
    [ $((SECONDS - started)) -lt 10 ]
    run ! kill -0 "$(cat "$BATS_TEST_TMPDIR/pid")"
    [ -z "$(ls -A "$RUNNER_TEMP")" ]
}

@test "a command that ignores a cancel is killed along with its timeout" {
    # GNU timeout leads its own process group and runs the command as a child.
    cat > "$stubs/timeout" << 'EOF'
#!/usr/bin/env python3
import os, signal, subprocess, sys

os.setpgid(0, 0)
child = subprocess.Popen(sys.argv[2:])
signal.signal(signal.SIGTERM, lambda *_: child.send_signal(signal.SIGTERM))
sys.exit(child.wait())
EOF
    cancel_a_held_deploy << 'EOF'
trap "" TERM
echo $$ > "$BATS_TEST_TMPDIR/pid"
exec sleep 30
EOF
    job=$(cat "$BATS_TEST_TMPDIR/pid")
    for _ in {1..20}; do
        kill -0 "$job" 2> /dev/null || break
        sleep 0.1
    done
    run ! kill -0 "$job"
}

@test "a service name from the server cannot add a line to the log" {
    cat >> "$stubs/docker" << 'EOF'
# BAD_FOR is a glob over the arguments: that listing also names a hostile service.
if [[ $* == ${BAD_FOR-} ]]; then printf 'x\r::add-mask::from-name 0/1\n'; fi
EOF
    for BAD_FOR in '*{{.Name}} demo' '*{{.Replicas}} demo'; do
        export BAD_FOR
        : > "$LOG"
        deploy
        [ "$status" -eq 1 ]
        [[ $output == *"service name that is not allowed"* ]] || return 1
        [[ $output != *from-name* ]] || return 1
    done
}

@test "an update status cannot add a line to the annotation" {
    export UPDATE_STATE='rollback_completed%0AForged'
    deploy
    [ "$status" -eq 1 ]
    [[ $output == *"demo_web is rollback_completed%250AForged."* ]]
}
