#!/usr/bin/env bash
# Deploy a Swarm stack over SSH through a cloudflared tunnel.
# The remote Docker socket is forwarded into a private directory, so nothing
# in ~/.ssh, the checkout or the job environment changes.
set -euo pipefail
umask 077

# shellcheck source=scripts/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

readonly CLOUDFLARED_IMAGE=cloudflare/cloudflared:2026.12.2@sha256:1984c699f48667554b8249e4f4953bf3d217ec20a9f6974a3770fb79712087e4

# Move the inputs into unexported variables so Compose files cannot interpolate them.
ssh_host=${INPUT_SSH_HOST-}
ssh_username=${INPUT_SSH_USERNAME-}
ssh_private_key=${INPUT_SSH_PRIVATE_KEY-}
ssh_known_hosts=${INPUT_SSH_KNOWN_HOSTS-}
cf_client_id=${INPUT_CF_ACCESS_CLIENT_ID-}
cf_client_secret=${INPUT_CF_ACCESS_CLIENT_SECRET-}
stack_name=${INPUT_STACK_NAME-}
compose_files=${INPUT_COMPOSE_FILES-}
working_directory=${INPUT_WORKING_DIRECTORY:-.}
env_vars=${INPUT_ENV_VARS-}
registry=${INPUT_REGISTRY:-docker.io}
registry_username=${INPUT_REGISTRY_USERNAME-}
registry_password=${INPUT_REGISTRY_PASSWORD-}
docker_socket=${INPUT_DOCKER_SOCKET:-/var/run/docker.sock}
timeout_seconds=${INPUT_TIMEOUT:-600}
# Not an input: tests set it to poll faster.
poll_interval=${POLL_INTERVAL:-10}
unset "${!INPUT_@}"

[ "$(uname -s)" = Linux ] || fail "Runner" "This action supports Linux runners only."
for tool in docker ssh timeout; do
    command -v "$tool" > /dev/null || fail "Runner" "The runner has no $tool command."
done

validate_name ssh-host "$ssh_host" '^[A-Za-z0-9][A-Za-z0-9.-]*$'
validate_name ssh-username "$ssh_username" '^[A-Za-z0-9_][A-Za-z0-9._-]*$'
validate_name stack-name "$stack_name" '^[A-Za-z0-9][A-Za-z0-9_.-]*$'
validate_name docker-socket "$docker_socket" '^/[A-Za-z0-9._/-]+$'
validate_name timeout "$timeout_seconds" '^[1-9][0-9]{0,4}$'
[[ $poll_interval =~ ^[1-9][0-9]{0,2}$ ]] || fail "Inputs" "POLL_INTERVAL must be a number of seconds."
require ssh-private-key "$ssh_private_key"
require ssh-known-hosts "$ssh_known_hosts"
if [ -n "$cf_client_id$cf_client_secret" ]; then
    require cf-access-client-id "$cf_client_id"
    require cf-access-client-secret "$cf_client_secret"
    [[ $cf_client_id$cf_client_secret != *[$'\r\n']* ]] || fail "Inputs" "A Cloudflare Access token input holds a newline."
fi
validate_name registry "$registry" '^[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?$'
login=true
if [ -z "$registry_username$registry_password" ]; then
    # Docker Hub is the default, and the others serve public images only.
    case $registry in
        docker.io | mcr.microsoft.com | lscr.io | registry.k8s.io) login=false ;;
    esac
fi
if [ "$login" = true ]; then
    require registry-username "$registry_username"
    require registry-password "$registry_password"
fi

cd -- "$working_directory" || fail "Inputs" "Input working-directory does not exist."
compose_args=()
while IFS= read -r file || [ -n "$file" ]; do
    file=${file%$'\r'}
    [ -n "$file" ] || continue
    [ -f "$file" ] || fail "Compose files" "Not found: $file"
    compose_args+=(--compose-file "$file")
done <<< "$compose_files"
[ ${#compose_args[@]} -gt 0 ] || fail "Compose files" "Input compose-files names no file."

with_env_vars "$env_vars" true

work=$(mktemp -d "${RUNNER_TEMP:-/tmp}/swarm.XXXXXX")
socket=$work/docker.sock
label=swarm-deploy=${work##*.}
services=()
stop_token=

# Bash runs a trap only between foreground commands, so anything slow runs in the
# background. The explicit redirect keeps the caller's standard input, and the
# saved output is closed so that the SSH master does not hold it open.
run() {
    local rc=0
    "$@" <&0 3>&- 4>&- &
    wait "$!" || rc=$?
    return "$rc"
}

# The runner would read a "::" line from the server as a workflow command.
quoted() {
    local rc=0
    stop_token=swarm-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
    printf '::stop-commands::%s\n' "$stop_token"
    # Both streams, or the runner could read a stderr line outside the block.
    "$@" 2>&1 || rc=$?
    resume_commands
    return "$rc"
}

resume_commands() {
    [ -z "$stop_token" ] || printf '\n::%s::\n' "$stop_token"
    stop_token=
}

# Docker errors can carry the server's text. Callers redirect standard output, so
# the quoted block goes to the saved descriptor.
guarded() {
    local rc=0
    run "$@" 2> "$work/err" || rc=$?
    [ ! -s "$work/err" ] || quoted cat "$work/err" >&3
    return "$rc"
}

# A private client config keeps the registry login off anything the runner shares.
remote=(env -u DOCKER_CONTEXT -u DOCKER_TLS_VERIFY -u DOCKER_CERT_PATH "DOCKER_CONFIG=$work/config" docker -H "unix://$socket")

write_summary() {
    local result=$1 listing
    [ -n "${GITHUB_STEP_SUMMARY-}" ] || return 0
    listing=
    # A cancelled step has seconds left, too few to ask the manager.
    if [ "$result" != cancelled ] && { [ -S "$socket" ] || [ ${#services[@]} -gt 0 ]; }; then
        listing=$(timeout 60 "${remote[@]}" stack services --format '| {{.Name}} | {{.Replicas}} |' "$stack_name" 2> /dev/null) || listing=
    fi
    {
        printf '### Deploy of %s: %s\n' "$stack_name" "$result"
        [ -z "$listing" ] || printf '\n| Service | Replicas |\n| --- | --- |\n%s\n' "$listing"
    } >> "$GITHUB_STEP_SUMMARY"
}

# A cancelled command may still be writing, so give it two seconds before commands
# resume. Ask bash what runs: a signal can land before any variable records it.
stop_jobs() {
    local pid pids tenths
    pids=$(jobs -pr)
    [ -n "$pids" ] || return 0
    # shellcheck disable=SC2086 # one argument per process ID
    kill $pids 2> /dev/null
    for ((tenths = 0; tenths < 20; tenths++)); do
        [ -n "$(jobs -pr)" ] || return 0
        sleep 0.1
    done
    # GNU timeout leads a process group, and killing it alone leaves its command running.
    for pid in $(jobs -pr); do
        kill -KILL -- "-$pid" "$pid" 2> /dev/null
    done
}

# Every step of the cleanup may find nothing to undo, so none may stop the rest.
cleanup() {
    local status=$? leftovers result=failed
    set +e
    exec 1>&3 2>&4
    # A second signal, such as the runner's TERM after INT, must not cut this short.
    trap '' INT TERM
    stop_jobs
    resume_commands
    # The key and the token are not needed past this point, so they go first.
    rm -f "$work/id" "$work/cloudflared.env"
    # Later tunnel errors land in the log too, not only a failed connect.
    if [ "$status" -ne 0 ] && [ -s "$work/ssh.log" ]; then quoted cat "$work/ssh.log"; fi
    case $status in
        0) result=succeeded ;;
        130 | 143) result=cancelled ;;
    esac
    write_summary "$result"
    [ ! -S "$work/control" ] || ssh -F "$work/ssh_config" -O exit swarm > /dev/null 2>&1
    leftovers=$(timeout 60 docker ps --all --quiet --filter "label=$label" 2> /dev/null)
    # shellcheck disable=SC2086 # one argument per container ID
    [ -z "$leftovers" ] || timeout 60 docker rm --force $leftovers > /dev/null 2>&1
    rm -rf "$work"
    exit "$status"
}
# A trap that fires during a redirected command inherits that command's output,
# so cleanup returns to the step's own.
exec 3>&1 4>&2
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir "$work/config"
# With no entry here, docker login may pick a credential helper on the host.
printf '%s\n' '{"auths":{"placeholder.invalid":{}}}' > "$work/config/config.json"
printf '%s\n' "${ssh_private_key//$'\r'/}" > "$work/id"
printf '%s\n' "${ssh_known_hosts//$'\r'/}" > "$work/known_hosts"
: > "$work/cloudflared.env"
if [ -n "$cf_client_id" ]; then
    # An env file keeps the service token off every command line.
    printf 'TUNNEL_SERVICE_TOKEN_ID=%s\nTUNNEL_SERVICE_TOKEN_SECRET=%s\n' \
        "$cf_client_id" "$cf_client_secret" > "$work/cloudflared.env"
fi

cat > "$work/ssh_config" << EOF
Host swarm
    HostName $ssh_host
    User $ssh_username
    IdentityFile "$work/id"
    IdentitiesOnly yes
    UserKnownHostsFile "$work/known_hosts"
    GlobalKnownHostsFile /dev/null
    StrictHostKeyChecking yes
    BatchMode yes
    ConnectTimeout 30
    ServerAliveInterval 30
    ControlPath "$work/control"
    ProxyCommand docker run --rm --interactive --pull never --label $label --env-file '$work/cloudflared.env' $CLOUDFLARED_IMAGE access ssh --hostname %h
EOF

echo "::group::Open the tunnel"
guarded timeout 300 docker pull --quiet "$CLOUDFLARED_IMAGE" > /dev/null ||
    fail "SSH tunnel" "Could not pull the cloudflared image."
# The background client must not hold the step's output open, so it logs to a file.
if ! run timeout 120 ssh -F "$work/ssh_config" -f -N -M -o ExitOnForwardFailure=yes \
    -L "$socket:$docker_socket" swarm > "$work/ssh.log" 2>&1; then
    fail "SSH tunnel" "Could not connect. Check the tunnel, the Access token, the key and the pinned host key."
fi
guarded timeout 60 "${remote[@]}" info --format '{{.Swarm.LocalNodeState}} {{.Swarm.ControlAvailable}}' > "$work/out" ||
    fail "Swarm manager" "Could not reach Docker. Check the SSH user's access to $docker_socket."
state=$(< "$work/out")
[ "$state" = "active true" ] || fail "Swarm manager" "The host is not a Swarm manager."
echo "::endgroup::"

if [ "$login" = true ]; then
    # Without a registry argument Docker logs in to Docker Hub.
    [ "$registry" != docker.io ] || registry=
    guarded timeout 60 "${remote[@]}" login ${registry:+"$registry"} --username "$registry_username" --password-stdin \
        <<< "$registry_password" > /dev/null || fail "Registry login" "The registry refused the login."
fi

# A failed update status counts only when it started during this deployment.
status_format='{{if .UpdateStatus}}{{.UpdateStatus.State}} {{.UpdateStatus.StartedAt}}{{end}}'
: > "$work/before"
# A stack that does not exist yet lists nothing and succeeds.
guarded timeout 60 "${remote[@]}" stack services --format '{{.Name}}' "$stack_name" > "$work/out" ||
    fail "Baseline" "Could not list the services of $stack_name."
existing=$(< "$work/out")
for name in $existing; do
    check_service_name "$name"
    guarded timeout 30 "${remote[@]}" service inspect --format "$status_format" "$name" > "$work/out" ||
        fail "Baseline" "Could not inspect the service $name."
    before=$(< "$work/out")
    printf '%s %s\n' "$name" "$before" >> "$work/before"
done

deadline=$(($(date +%s) + timeout_seconds))

echo "::group::Deploy $stack_name"
# run starts a subshell for the variables, and exec turns that same process into
# the one that cleanup stops.
quoted run load_env_vars "$env_vars" exec timeout "$timeout_seconds" "${remote[@]}" stack deploy --detach=false \
    --with-registry-auth "${compose_args[@]}" "$stack_name" || {
        quoted run timeout 60 "${remote[@]}" stack ps --no-trunc "$stack_name" || true
        fail "Deploy" "docker stack deploy failed or timed out."
    }
echo "::endgroup::"

show_tasks() {
    quoted run timeout 60 "${remote[@]}" service ps --no-trunc --format '{{.Name}} {{.CurrentState}} {{.Error}}' "$1" || true
}

echo "::group::Verify convergence"
while :; do
    guarded timeout 60 "${remote[@]}" stack services --format '{{.Name}} {{.Replicas}}' "$stack_name" > "$work/out" ||
        fail "Verify" "Could not list the services of $stack_name."
    listing=$(< "$work/out")
    services=()
    pending=()
    while read -r name replicas; do
        [ -n "$name" ] || continue
        check_service_name "$name"
        services+=("$name")
        guarded timeout 30 "${remote[@]}" service inspect --format "$status_format" "$name" < /dev/null > "$work/out" ||
            fail "Verify" "Could not inspect the service $name."
        status=$(< "$work/out")
        # Cut at any whitespace, so the server cannot add a line to the error.
        update_state=${status%%[[:space:]]*}
        case $update_state in
            updating | rollback_started) pending+=("$name") ;;
            paused | rollback_*)
                if ! grep -qxF -- "$name $status" "$work/before"; then
                    show_tasks "$name" < /dev/null
                    fail "Update failed" "$name is $update_state."
                fi
                converged "$replicas" || pending+=("$name")
                ;;
            *) converged "$replicas" || pending+=("$name") ;;
        esac
    done <<< "$listing"
    [ ${#services[@]} -gt 0 ] || fail "Verify" "The stack has no services."
    [ ${#pending[@]} -gt 0 ] || break
    if [ "$(date +%s)" -ge "$deadline" ]; then
        for name in "${pending[@]}"; do show_tasks "$name"; done
        fail "Not converged" "Not converged in ${timeout_seconds}s: ${pending[*]}"
    fi
    run sleep "$poll_interval"
done
quoted printf '%s\n' "$listing"
echo "::endgroup::"

printf 'services=%s\n' "${services[*]}" >> "${GITHUB_OUTPUT:-/dev/null}"
