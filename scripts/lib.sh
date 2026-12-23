# shellcheck shell=bash
# Helpers for the deploy script: errors, input checks, env-vars and replica counts.

fail() {
    local message=${2//\%/%25}
    # The runner reads a raw or "%" encoded line break in the message as a new line.
    message=${message//$'\r'/%0D}
    printf '::error title=%s::%s\n' "$1" "${message//$'\n'/%0A}"
    exit 1
}

require() {
    [ -n "$2" ] || fail "Inputs" "Input $1 is required."
}

# Values that reach an SSH config or a command line may hold only these characters.
validate_name() {
    local label=$1 value=$2 pattern=$3
    require "$label" "$value"
    [[ $value =~ $pattern ]] || fail "Inputs" "Input $label has a value that is not allowed. Check its format and range."
}

# The server names the services, and a name reaches messages and command lines.
check_service_name() {
    [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || fail "Services" "The server sent a service name that is not allowed."
}

# Runs a command with each KEY=VALUE line exported for Compose interpolation.
# Values are taken verbatim. Call it only in a subshell: the command is already
# expanded, so no line can then change a variable of the calling script.
# With the command "true" this only validates the lines.
load_env_vars() {
    __text=$1
    shift
    while IFS= read -r __line || [ -n "$__line" ]; do
        __line=${__line%$'\r'}
        case $__line in
            '' | '#'*) continue ;;
        esac
        # The line itself may be a secret, so no message repeats it.
        [[ $__line =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || fail "Variables" "A line in env-vars is not KEY=VALUE."
        __key=${__line%%=*}
        case $__key in
            PATH | HOME | IFS | CLOUDFLARED_IMAGE | __* | BASH* | SHELL* | LD_* | DOCKER_* | GITHUB_* | RUNNER_* | INPUT_*)
                fail "Variables" "env-vars may not set the reserved name $__key."
                ;;
        esac
        # Unsetting drops the integer and array attributes, so a value such as
        # a[$(cmd)] is never evaluated. A read-only name cannot be unset.
        unset -v "$__key" 2> /dev/null || fail "Variables" "env-vars may not set the read-only name $__key."
        export "$__key=${__line#*=}"
    done <<< "$__text"
    "$@"
}

with_env_vars() (
    load_env_vars "$@"
)

# True when a "docker stack services" replica column shows the wanted count.
# Jobs read "0/1 (1/1 completed)"; services may read "3/3 (max 1 per node)".
converged() {
    local counts
    case $1 in
        *'completed)') counts=${1#*\(} ;;
        *) counts=$1 ;;
    esac
    counts=${counts%% *}
    [[ $counts == */* ]] && [ "${counts%/*}" = "${counts#*/}" ]
}
