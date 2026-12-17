# Source this for set_host. The caller defines usage.

# Sets HOST, the asset host to publish to, from the caller's trailing arguments. It's blank for --local.
function set_host() {
    if [ "$#" -eq 1 ] && [ "$1" = "--local" ]; then
        HOST=""
        return
    fi

    if [ "$#" -eq 2 ] && [ "$1" = "--host" ]; then
        HOST=$2
    elif [ "$#" -eq 0 ]; then
        local bin_env
        bin_env="$(git rev-parse --show-toplevel)/.bin-env"
        if [ -f "$bin_env" ]; then
            source "$bin_env"
        fi
        HOST="${ASSET_HOST:-}"
    else
        usage
        exit 1
    fi

    if [ -z "$HOST" ]; then
        echo "Nowhere to publish to: set ASSET_HOST in .bin-env, or pass --host or --local" >&2
        exit 1
    fi
}
