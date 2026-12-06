#!/usr/bin/env bash
# Test only: replace the fixed /tmp root with a fresh directory in test outputs.
set -Eeuo pipefail
export LC_ALL=C
source_script=$1
bootstrap=$(dirname -- "$source_script")/linux-bootstrap.sh
fixture=$2
mkdir -p -- "$fixture"
fixture=$(cd "$fixture" && pwd -P)
[[ $fixture == */7_*/outputs/* ]] || { printf 'Unsafe test fixture\n' >&2; exit 2; }
root=$fixture/asset-integrity-check
script=$fixture/session.sh
sed "s|^root=/tmp/asset-integrity-check$|root='$root'|" "$source_script" > "$script"
run_id=1234567890abcdef1234567890abcdef
environment=${5:-IT1}
log=$fixture/wire.txt
parent=''
upload_fd=''
finish_test() {
    if [[ -n $upload_fd ]]; then exec {upload_fd}>&-; upload_fd=''; fi
    if [[ -n $parent ]]; then kill -TERM "$parent" 2>/dev/null || :; wait "$parent" 2>/dev/null || :; fi
}
trap finish_test EXIT
wait_for() {
    local pattern=$1 n
    for n in {1..100}; do grep -q "$pattern" "$log" 2>/dev/null && return 0; sleep .1; done
    cat "$log" >&2; printf 'Did not receive %s\n' "$pattern" >&2; return 1
}
wait_removed() {
    local n
    for n in {1..150}; do [[ -e $root || -L $root ]] || return 0; sleep .1; done
    printf 'Temporary directory remained: %s\n' "$root" >&2; return 1
}
start_session() {
    local hash=$1 limit=${2:-60} upload=${3:-20}
    : > "$log"
    # Exercise the cleanup supervisor directly.
    base64 "$script" | base64 -d | bash -s -- "$run_id" "$environment" "$hash" "$limit" "$upload" > "$log" 2>&1 &
    parent=$!
    wait_for "^MC_READY:$run_id"
}
start_bootstrap() {
    local hash=$1 limit=$2 upload=$3 transport=$4 mode=${5:-complete}
    local encoded checksum length offset sequence=0
    : > "$log"
    rm -f -- "$fixture/upload.pipe"
    mkfifo "$fixture/upload.pipe"
    encoded=$(base64 -w0 "$script")
    length=${#encoded}
    checksum=$(printf '%s' "$encoded" | sha256sum | cut -d' ' -f1)
    if [[ $mode == truncated ]]; then encoded=${encoded:0:length-160}; fi
    if [[ $mode == corrupt ]]; then encoded="A${encoded:1}"; fi
    bash -c "$(cat "$bootstrap")" -- "$run_id" "$checksum" "$length" "$environment" "$hash" "$limit" "$upload" "$transport" < "$fixture/upload.pipe" > "$log" 2>&1 &
    parent=$!
    exec {upload_fd}> "$fixture/upload.pipe"
    wait_for "^MC_BOOT_READY:$run_id$"
    for ((offset=0; offset<${#encoded}; offset+=160)); do
        printf '%s\n' "${encoded:offset:160}" >&"$upload_fd"
        sequence=$((sequence+1))
        wait_for "^MC_BOOT_ACK:$run_id:$sequence$"
    done
    printf 'MC_BOOT_END:%s\n' "$run_id" >&"$upload_fd"
    [[ $mode == complete ]] || return 0
    wait_for "^MC_READY:$run_id"
}
start_terminal_session() {
    start_bootstrap "$1" "${2:-60}" "${3:-20}" terminal
}
send_payload() {
    local payload=$1 line sequence=0
    while IFS= read -r line; do
        printf '%s\n' "$line" >&"$upload_fd"
        sequence=$((sequence+1))
        wait_for "^MC_UP_ACK:$run_id:$sequence$"
    done < <(base64 -w160 "$payload")
    printf 'MC_UPLOAD_END:%s\n' "$run_id" >&"$upload_fd"
    exec {upload_fd}>&-; upload_fd=''
}
await_failure() {
    local rc=0
    wait "$parent" || rc=$?
    parent=''
    (( rc != 0 ))
    ! grep -q '^MC_DONE:' "$log"
}
if [[ ${3:-} == collect || ${3:-} == collect-terminal ]]; then
    # Integration driver for the real SQL/FILE/S3 collector and archive decoder.
    payload=$4
    if [[ $3 == collect-terminal ]]; then
        start_terminal_session "$(sha256sum "$payload" | cut -d' ' -f1)" 600 500
        send_payload "$payload"
    else
        start_session "$(sha256sum "$payload" | cut -d' ' -f1)" 120 20
        cp -- "$payload" "$root/payload.tar.gz"
    fi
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
printf 'MC_HASH:%064d\n' 0
WORKER
tar -czf "$fixture/payload.tar.gz" -C "$fixture/payload" .
hash=$(sha256sum "$fixture/payload.tar.gz" | cut -d' ' -f1)

start_bootstrap "$hash" 60 20 scp
exec {upload_fd}>&-; upload_fd=''
cp "$fixture/payload.tar.gz" "$root/payload.tar.gz"
wait "$parent"; parent=''
[[ ! -e $root && ! -L $root ]]
[[ $(tail -n 2 "$log") == "MC_CLEANED:$run_id"$'\nMC_DONE: IT1' ]]
printf 'PASS: successful collection removes the entire root before completion\n'

for mode in truncated corrupt; do
    start_bootstrap "$hash" 60 20 terminal "$mode"
    exec {upload_fd}>&-; upload_fd=''
    await_failure
    [[ ! -e $root && ! -L $root ]]
    ! grep -q '^MC_READY:' "$log"
    reason='supervisor transfer incomplete'
    if [[ $mode == corrupt ]]; then reason='supervisor checksum mismatch'; fi
    grep -Fxq "MC_BOOT_ABORT:$run_id: $reason" "$log"
    printf 'PASS: %s supervisor transfer is rejected before creating Linux work files\n' "$mode"
done

export TEST_SESSION_ACTION=failure
start_session "$hash"
cp "$fixture/payload.tar.gz" "$root/payload.tar.gz"
await_failure
[[ ! -e $root ]]; grep -q "^MC_CLEANED:$run_id" "$log"
printf 'PASS: collector failure removes payload, credentials and work files\n'

unset TEST_SESSION_ACTION
start_session "$hash" 10 1
await_failure
[[ ! -e $root ]]; grep -q "^MC_CLEANED:$run_id" "$log"
printf 'PASS: interrupted SCP/upload timeout removes the root\n'

printf 'not an archive' > "$fixture/bad.tar.gz"
start_session "$(sha256sum "$fixture/bad.tar.gz" | cut -d' ' -f1)"
cp "$fixture/bad.tar.gz" "$root/payload.tar.gz"
await_failure
[[ ! -e $root ]]; grep -q "^MC_CLEANED:$run_id" "$log"
printf 'PASS: extraction failure removes the root\n'

for signal in HUP TERM KILL; do
    export TEST_SESSION_ACTION=slow
    start_session "$hash"
    cp "$fixture/payload.tar.gz" "$root/payload.tar.gz"
    wait_for '^TEST_WORKER_READY'
    kill -"$signal" "$parent"
    await_failure
    wait_removed
    # A removed root must not have surviving workers able to recreate it.
    sleep 1
    [[ ! -e $root ]]
    printf 'PASS: %s stops workers and removes the root\n' "$signal"
done
unset TEST_SESSION_ACTION

export TEST_SESSION_ACTION=slow
start_session "$hash" 3 2
cp "$fixture/payload.tar.gz" "$root/payload.tar.gz"
wait_for '^TEST_WORKER_READY'
await_failure
wait_removed
printf 'PASS: watchdog enforces the session deadline and removes the root\n'
unset TEST_SESSION_ACTION

# A pre-existing directory belongs to nobody known to this invocation.
mkdir "$root"; printf keep > "$root/unrelated.txt"
rc=0
bash "$script" "$run_id" IT1 "$hash" > "$log" 2>&1 || rc=$?
(( rc != 0 )); [[ $(cat "$root/unrelated.txt") == keep ]]
rm "$root/unrelated.txt"; rmdir "$root"
printf 'PASS: an unknown existing directory is rejected without deleting files\n'

export TEST_SESSION_ACTION=cleanup-failure
start_session "$hash"
cp "$fixture/payload.tar.gz" "$root/payload.tar.gz"
await_failure
grep -q '^MC_CLEANUP_FAILED:' "$log"
! grep -q '^MC_CLEANED:' "$log"
[[ -e $root/work/credential-test.txt ]]
# Restore our test marker; remove only the known fixture created above.
printf '%s\n' "$run_id" > "$root/.session"
[[ $root == "$fixture/asset-integrity-check" && ! -L $root ]]
rm -rf -- "$root"
printf 'PASS: cleanup failure cannot report success or a false cleanup acknowledgement\n'

unset TEST_SESSION_ACTION
start_terminal_session "$hash"
send_payload "$fixture/payload.tar.gz"
wait "$parent"; parent=''
[[ ! -e $root ]]; grep -q "^MC_UPLOADED:$run_id" "$log"
[[ $(tail -n 2 "$log") == "MC_CLEANED:$run_id"$'\nMC_DONE: IT1' ]]
printf 'PASS: terminal upload reaches the final shell and cleans up before completion\n'

start_terminal_session "$hash"
printf 'invalid chunk!\n' >&"$upload_fd"
exec {upload_fd}>&-; upload_fd=''
await_failure
[[ ! -e $root ]]; grep -q '^MC_ERROR: invalid upload chunk' "$log"
printf 'PASS: malformed terminal upload fails and removes all temporary files\n'

start_terminal_session "$hash"
exec {upload_fd}>&-; upload_fd=''
await_failure
[[ ! -e $root ]]; grep -q '^MC_ERROR: payload upload interrupted' "$log"
printf 'PASS: terminal EOF removes the upload directory\n'

start_terminal_session "$hash"
send_payload "$fixture/bad.tar.gz"
await_failure
[[ ! -e $root ]]; grep -q '^MC_ERROR: payload hash mismatch' "$log"
printf 'PASS: terminal upload hash mismatch cannot report success\n'

start_terminal_session "$hash"
kill -KILL "$parent"
exec {upload_fd}>&-; upload_fd=''
await_failure
wait_removed
printf 'PASS: watchdog removes files after terminal receiver SIGKILL\n'
rm -f -- "$fixture/upload.pipe"
