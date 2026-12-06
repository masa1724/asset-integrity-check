#!/usr/bin/env bash
# Keep the SSH session open while independent SFTP connections transfer the files.
set -Eeuo pipefail
umask 077
export LC_ALL=C
run_id=${1:?Missing session ID}
environment=${2:?Missing environment}
archive_hash=${3:?Missing payload hash}
time_limit=${4:-3600}
[[ $run_id =~ ^[a-f0-9]{32}$ && $environment =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]
[[ $archive_hash =~ ^[a-f0-9]{64}$ && $time_limit =~ ^[0-9]+$ ]]
(( time_limit >= 1 && time_limit <= 3600 ))
root=/tmp/asset-integrity-check-$run_id
for tool in bash sha256sum tar rm nohup sleep; do
    command -v "$tool" >/dev/null || { printf 'MC_ABORT: missing %s\n' "$tool" >&2; exit 2; }
done

process_identity() {
    local line rest
    [[ -r /proc/$1/stat ]] || return 1
    IFS= read -r line < "/proc/$1/stat" || return 1
    rest=${line##*) }
    # stat fields 3 (state) and 22 (start time); a zombie is no longer running.
    set -- $rest
    [[ $1 != Z && $1 != X ]] || return 1
    printf '%s' "${20}"
}
session_alive() { [[ $(process_identity "$1") == "$2" ]]; }
find_workers() {
    local proc entry found_id found_root
    for proc in /proc/[0-9]*; do
        [[ -O $proc && -r $proc/environ ]] || continue
        found_id=0; found_root=0
        {
            while IFS= read -r -d '' entry; do
                [[ $entry != "ASSET_CHECK_RUN_ID=$run_id" ]] || found_id=1
                [[ $entry != "ASSET_CHECK_RUN_ROOT=$root" ]] || found_root=1
            done < "$proc/environ"
        } 2>/dev/null || continue
        (( found_id && found_root )) && printf '%s\n' "${proc##*/}"
    done
    return 0
}
stop_workers() {
    local attempt pid
    local -a pids
    for attempt in 1 2 3 4 5; do
        mapfile -t pids < <(find_workers)
        (( ${#pids[@]} )) || return 0
        for pid in "${pids[@]}"; do kill -TERM "$pid" 2>/dev/null || :; done
        sleep 1
    done
    mapfile -t pids < <(find_workers)
    for pid in "${pids[@]}"; do kill -KILL "$pid" 2>/dev/null || :; done
    sleep 1
    [[ -z $(find_workers) ]]
}
remove_root() {
    local marker
    [[ ! -e $root && ! -L $root ]] && return 0
    [[ -d $root && ! -L $root && -O $root && -f $root/.session && ! -L $root/.session ]] || return 1
    IFS= read -r marker < "$root/.session" || return 1
    [[ $marker == "$run_id" ]] || return 1
    cd / || return 1
    rm -rf -- "$root" || return 1
    [[ ! -e $root && ! -L $root ]]
}
watch_session() {
    local parent=$1 identity=$2 limit=$3 started=$SECONDS
    # Separate nohup process: survives SSH disconnect and supervisor SIGKILL.
    while session_alive "$parent" "$identity"; do
        if (( SECONDS - started >= limit )); then
            kill -TERM "$parent" 2>/dev/null || :
            sleep 10
            if session_alive "$parent" "$identity"; then kill -KILL "$parent" 2>/dev/null || :; fi
            break
        fi
        sleep 1
    done
    stop_workers && remove_root
}

# mkdir is exclusive. Never remove another run's directory or a pre-existing link.
if ! mkdir -m 700 -- "$root"; then
    printf 'MC_ABORT: temporary directory already exists or cannot be created: %s\n' "$root" >&2
    exit 2
fi
if ! printf '%s\n' "$run_id" > "$root/.session"; then
    rm -f -- "$root/.session"
    rmdir -- "$root"
    exit 2
fi
watchdog=''
worker=''
listener=''
finish() {
    local rc=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n $listener ]]; then kill "$listener" 2>/dev/null; wait "$listener" 2>/dev/null; fi
    if [[ -n $watchdog ]]; then kill "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null; fi
    if ! stop_workers; then
        printf 'MC_CLEANUP_FAILED: could not stop collection processes: %s\n' "$root" >&2
        exit 3
    fi
    [[ -z $worker ]] || wait "$worker" 2>/dev/null
    if ! remove_root; then
        printf 'MC_CLEANUP_FAILED: could not remove %s\n' "$root" >&2
        exit 3
    fi
    printf 'MC_CLEANED:%s\n' "$run_id"
    if (( rc == 0 )); then printf 'MC_DONE: %s\n' "$environment"
    else printf 'MC_ABORT: collection stopped (exit %s); temporary directory removed\n' "$rc" >&2; fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
export root run_id
export -f process_identity session_alive find_workers stop_workers remove_root watch_session
identity=$(process_identity "$$")
nohup bash -c 'watch_session "$@"' -- "$$" "$identity" "$time_limit" </dev/null >/dev/null 2>&1 &
watchdog=$!
kill -0 "$watchdog"
printf 'MC_READY:%s\n' "$run_id"
if ! IFS= read -r action || [[ $action != collect ]]; then
    printf 'MC_ERROR: payload upload interrupted\n' >&2
    exit 2
fi
checksum=$(sha256sum < "$root/payload.tar.gz")
if [[ ${checksum%% *} != "$archive_hash" ]]; then
    printf 'MC_ERROR: payload hash mismatch\n' >&2
    exit 2
fi

# EOF interrupts the collector while Windows is waiting or downloading.
supervisor_pid=$BASHPID
exec 3<&0
(
    if ! IFS= read -r action || [[ $action != finish ]]; then
        kill -TERM "$supervisor_pid" 2>/dev/null || :
        exit 2
    fi
) <&3 &
listener=$!
exec 3<&-
mkdir -m 700 -- "$root/payload"
tar -xzf "$root/payload.tar.gz" -C "$root/payload"
worker_options=()
# The SSH command may lack the PATH set by the user's login profile.
if ! command -v sqlcmd >/dev/null 2>&1; then worker_options+=(--login); fi
ASSET_CHECK_RUN_ID=$run_id ASSET_CHECK_RUN_ROOT=$root bash "${worker_options[@]}" "$root/payload/scripts/linux/collect-linux.sh" "$environment" </dev/null >&2 &
worker=$!
wait "$worker"
checksum=$(sha256sum < "$root/work/result.tar.gz")
checksum=${checksum%% *}
printf 'MC_RESULT:%s:%s\n' "$run_id" "${checksum^^}"
wait "$listener"
listener=''
