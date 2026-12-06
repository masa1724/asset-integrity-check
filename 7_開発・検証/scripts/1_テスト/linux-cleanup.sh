#!/usr/bin/env bash
# Exercise the real SSH-session script with a local FIFO and simulated SFTP copies.
set -Eeuo pipefail
export LC_ALL=C
source_script=$1
fixture=$2
mkdir -p -- "$fixture"
fixture=$(cd "$fixture" && pwd -P)
[[ $fixture == */7_*/outputs/* ]] || { printf 'Unsafe test fixture\n' >&2; exit 2; }
root=$fixture/asset-integrity-check
script=$fixture/session.sh
sed "s|^root=/tmp/asset-integrity-check-.*$|root='$root'|" "$source_script" > "$script"
run_id=1234567890abcdef1234567890abcdef
environment=${5:-IT1}
log=$fixture/wire.txt
parent=''
control=''
close_control() {
    if [[ -n $control ]]; then exec {control}>&-; control=''; fi
}
finish_test() {
    close_control
    if [[ -n $parent ]]; then kill -TERM "$parent" 2>/dev/null || :; wait "$parent" 2>/dev/null || :; fi
}
trap finish_test EXIT
wait_for() {
    local pattern=$1 n
    for ((n=0; n<1200; n++)); do
        grep -Eq -- "$pattern" "$log" 2>/dev/null && return 0
        kill -0 "$parent" 2>/dev/null || break
        sleep .1
    done
    return 1
}
wait_removed() {
    local n
    for n in {1..150}; do [[ -e $root || -L $root ]] || return 0; sleep .1; done
    printf 'Temporary directory remained: %s\n' "$root" >&2; return 1
}
start_session() {
    local hash=$1 limit=${2:-60} fifo=$fixture/control.pipe
    : > "$log"
    rm -f -- "$fifo"
    mkfifo "$fifo"
    bash "$script" "$run_id" "$environment" "$hash" "$limit" < "$fifo" > "$log" 2>&1 &
    parent=$!
    exec {control}> "$fifo"
    if ! wait_for "^MC_READY:$run_id$"; then cat "$log" >&2; return 1; fi
}
upload() {
    cp -- "$1" "$root/payload.tar.gz"
    printf 'collect\n' >&"$control"
}
download() {
    local checksum
    wait_for "^MC_RESULT:$run_id:[0-9A-F]{64}$" || return 1
    cp -- "$root/work/result.tar.gz" "$fixture/result.tar.gz" || return 1
    checksum=$(sha256sum < "$fixture/result.tar.gz") || return 1
    checksum=${checksum%% *}
    grep -Fxq "MC_RESULT:$run_id:${checksum^^}" "$log" || return 1
    printf 'finish\n' >&"$control"
    close_control
}
await_failure() {
    local rc=0
    wait "$parent" || rc=$?
    parent=''
    close_control
    (( rc != 0 ))
    ! grep -q '^MC_DONE:' "$log"
}
if [[ ${3:-} == collect ]]; then
    payload=$4
    start_session "$(sha256sum "$payload" | cut -d' ' -f1)" 180
    upload "$payload"
    download || close_control
    rc=0; wait "$parent" || rc=$?; parent=''
    cat "$log"
    [[ ! -e $root && ! -L $root ]]
    exit "$rc"
fi

mkdir -p "$fixture/payload/scripts/linux"
cat > "$fixture/payload/scripts/linux/collect-linux.sh" <<'WORKER'
#!/usr/bin/env bash
set -e
mkdir "$ASSET_CHECK_RUN_ROOT/work"
printf secret > "$ASSET_CHECK_RUN_ROOT/work/credential-test.txt"
case ${TEST_SESSION_ACTION:-success} in
    failure) exit 23;;
    slow) printf 'TEST_WORKER_READY\n'; sleep 90 & wait;;
    cleanup-failure) printf changed > "$ASSET_CHECK_RUN_ROOT/.session";;
esac
printf 'test archive\n' > "$ASSET_CHECK_RUN_ROOT/work/result.tar.gz"
WORKER
payload=$fixture/payload.tar.gz
tar -czf "$payload" -C "$fixture/payload" .
hash=$(sha256sum "$payload" | cut -d' ' -f1)

start_session "$hash"
upload "$payload"
download
wait "$parent"; parent=''
[[ ! -e $root && ! -L $root ]]
[[ $(tail -n 2 "$log") == "MC_CLEANED:$run_id"$'\nMC_DONE: IT1' ]]
printf 'PASS: download verified and temporary directory removed before success\n'

export TEST_SESSION_ACTION=failure
start_session "$hash"
upload "$payload"
await_failure
[[ ! -e $root ]]; grep -q "^MC_CLEANED:$run_id" "$log"
printf 'PASS: collector failure removes payload and work files\n'
unset TEST_SESSION_ACTION

start_session "$hash"
close_control
await_failure
[[ ! -e $root ]]; grep -q '^MC_ERROR: payload upload interrupted' "$log"
printf 'PASS: interrupted upload removes the root\n'

printf 'not an archive' > "$fixture/bad.tar.gz"
start_session "$hash"
upload "$fixture/bad.tar.gz"
await_failure
[[ ! -e $root ]]; grep -q '^MC_ERROR: payload hash mismatch' "$log"

start_session "$(sha256sum "$fixture/bad.tar.gz" | cut -d' ' -f1)"
upload "$fixture/bad.tar.gz"
await_failure
[[ ! -e $root ]]
printf 'PASS: corrupt uploads and extraction errors clean up\n'

export TEST_SESSION_ACTION=slow
for signal in EOF HUP TERM KILL; do
    start_session "$hash"
    upload "$payload"
    wait_for '^TEST_WORKER_READY'
    if [[ $signal == EOF ]]; then close_control; else kill -"$signal" "$parent"; fi
    await_failure
    wait_removed
    printf 'PASS: %s interrupts the collection and removes the root\n' "$signal"
done
start_session "$hash" 3
upload "$payload"
wait_for '^TEST_WORKER_READY'
await_failure
wait_removed
printf 'PASS: watchdog enforces the session deadline\n'
unset TEST_SESSION_ACTION

start_session "$hash"
upload "$payload"
wait_for "^MC_RESULT:$run_id:"
close_control
await_failure
[[ ! -e $root ]]
printf 'PASS: interrupted download removes the root and never reports completion\n'

mkdir "$root"; printf keep > "$root/unrelated.txt"
rc=0
bash "$script" "$run_id" IT1 "$hash" > "$log" 2>&1 || rc=$?
(( rc != 0 )); [[ $(cat "$root/unrelated.txt") == keep ]]
rm "$root/unrelated.txt"; rmdir "$root"
printf 'PASS: an unknown directory is never removed\n'

export TEST_SESSION_ACTION=cleanup-failure
start_session "$hash"
upload "$payload"
download
await_failure
grep -q '^MC_CLEANUP_FAILED:' "$log"
! grep -q '^MC_CLEANED:' "$log"
[[ -e $root/work/credential-test.txt ]]
printf '%s\n' "$run_id" > "$root/.session"
[[ $root == "$fixture/asset-integrity-check" && ! -L $root ]]
rm -rf -- "$root"
rm -f -- "$fixture/control.pipe"
printf 'PASS: a cleanup failure never reports completion\n'
