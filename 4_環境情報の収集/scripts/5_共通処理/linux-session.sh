#!/usr/bin/env bash
# Sent in memory before upload: cleanup must cover interrupted transfers as well.
set -Eeuo pipefail
umask 077
export LC_ALL=C
root=/tmp/asset-integrity-check
run_id=${1:?Missing session ID}
environment=${2:?Missing environment}
archive_hash=${3:?Missing payload hash}
expected_host=${4:?Missing host}
time_limit=${5:-3600}
upload_limit=${6:-120}
transport=${7:-scp}
[[ $run_id =~ ^[a-f0-9]{32}$ && $environment =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]
[[ $archive_hash =~ ^[a-f0-9]{64}$ && $time_limit =~ ^[0-9]+$ && $upload_limit =~ ^[0-9]+$ ]]
(( time_limit >= 1 && time_limit <= 3600 && upload_limit >= 1 && upload_limit <= time_limit ))
[[ $transport == scp || $transport == terminal ]]
for tool in bash base64 sha256sum tar rm stat hostname nohup sleep; do
    command -v "$tool" >/dev/null || { printf 'MC_ABORT: missing %s\n' "$tool"; exit 2; }
done
if [[ $transport == terminal ]]; then
    for tool in stty tty; do command -v "$tool" >/dev/null || { printf 'MC_ABORT: missing %s\n' "$tool"; exit 2; }; done
fi
[[ $(hostname -f) == "$expected_host" ]] || { printf 'MC_ABORT: unexpected host\n'; exit 2; }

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
restore_terminal() {
    if [[ -n $terminal_path && -n $terminal_state ]]; then
        stty "$terminal_state" < "$terminal_path" 2>/dev/null || :
    fi
}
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
    restore_terminal
}

# mkdir is exclusive. Never remove another run's directory or a pre-existing link.
if ! mkdir -m 700 -- "$root"; then
    printf 'MC_ABORT: temporary directory already exists or cannot be created: %s\n' "$root"
    exit 2
fi
if ! printf '%s\n' "$run_id" > "$root/.session"; then
    rm -f -- "$root/.session"
    rmdir -- "$root"
    exit 2
fi
watchdog=''
worker=''
terminal_path=''
terminal_state=''
finish() {
    local rc=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n $watchdog ]]; then kill "$watchdog" 2>/dev/null; wait "$watchdog" 2>/dev/null; fi
    if ! stop_workers; then
        restore_terminal
        printf 'MC_CLEANUP_FAILED: could not stop collection processes: %s\n' "$root"
        exit 3
    fi
    [[ -z $worker ]] || wait "$worker" 2>/dev/null
    if ! remove_root; then
        restore_terminal
        printf 'MC_CLEANUP_FAILED: could not remove %s\n' "$root"
        exit 3
    fi
    restore_terminal
    printf 'MC_CLEANED:%s\n' "$run_id"
    if (( rc == 0 )); then printf 'MC_DONE: %s\n' "$environment"
    else printf 'MC_ABORT: collection stopped (exit %s); temporary directory removed\n' "$rc"; fi
    exit "$rc"
}
trap finish EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ $transport == terminal && -t 0 ]]; then
    terminal_path=$(tty)
    terminal_state=$(stty -g)
fi
export root run_id terminal_path terminal_state
export -f process_identity session_alive restore_terminal find_workers stop_workers remove_root watch_session
identity=$(process_identity "$$")
nohup bash -c 'watch_session "$@"' -- "$$" "$identity" "$time_limit" </dev/null >/dev/null 2>&1 &
watchdog=$!
kill -0 "$watchdog"
if [[ -n $terminal_state ]]; then stty -echo; fi
printf 'MC_READY:%s\n' "$run_id"
started=$SECONDS
if [[ $transport == terminal ]]; then
    # Nested SSH changes the shell target, while Tera Term SCP stays on hop one.
    # Receive over the existing terminal so hop one needs no tool files at all.
    sequence=0
    : > "$root/payload.b64"
    while :; do
        remaining=$((upload_limit - SECONDS + started))
        (( remaining > 0 )) || { printf 'MC_ERROR: payload upload timed out\n'; exit 2; }
        IFS= read -r -t "$remaining" line || { printf 'MC_ERROR: payload upload interrupted\n'; exit 2; }
        line=${line%$'\r'}
        [[ $line != "MC_UPLOAD_END:$run_id" ]] || break
        [[ $line =~ ^[A-Za-z0-9+/=]{1,160}$ ]] || { printf 'MC_ERROR: invalid upload chunk\n'; exit 2; }
        printf '%s\n' "$line" >> "$root/payload.b64"
        sequence=$((sequence+1))
        printf 'MC_UP_ACK:%s:%s\n' "$run_id" "$sequence"
    done
    base64 -d "$root/payload.b64" > "$root/payload.tar.gz"
    [[ $(sha256sum "$root/payload.tar.gz" | cut -d' ' -f1) == "$archive_hash" ]] || { printf 'MC_ERROR: payload hash mismatch\n'; exit 2; }
    printf 'MC_UPLOADED:%s\n' "$run_id"
else
    while [[ ! -f $root/payload.tar.gz || $(sha256sum "$root/payload.tar.gz" | cut -d' ' -f1) != "$archive_hash" ]]; do
        (( SECONDS - started < upload_limit )) || { printf 'MC_ERROR: payload upload timed out\n'; exit 2; }
        sleep 1
    done
fi
mkdir -m 700 -- "$root/payload"
tar -xzf "$root/payload.tar.gz" -C "$root/payload"
ASSET_CHECK_RUN_ID=$run_id ASSET_CHECK_RUN_ROOT=$root bash "$root/payload/scripts/linux/collect-linux.sh" "$environment" &
worker=$!
wait "$worker"
