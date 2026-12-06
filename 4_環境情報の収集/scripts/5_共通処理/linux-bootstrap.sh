#!/usr/bin/env bash
# Receive and verify the supervisor in memory before creating Linux work files.
set -euo pipefail
run_id=$1
expected_hash=$2
expected_length=$3
shift 3

abort_bootstrap() {
    printf 'MC_BOOT_ABORT:%s: %s\n' "$run_id" "$1"
    exit 2
}

terminal_state=''
if [[ -t 0 ]]; then
    terminal_state=$(stty -g) || abort_bootstrap 'could not read terminal settings'
    trap 'stty "$terminal_state" 2>/dev/null || :' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    stty -echo || abort_bootstrap 'could not disable terminal echo'
fi

printf 'MC_BOOT_READY:%s\n' "$run_id"
encoded=''
sequence=0
while :; do
    IFS= read -r -t 30 chunk || abort_bootstrap 'supervisor transfer interrupted'
    chunk=${chunk%$'\r'}
    [[ $chunk != "MC_BOOT_END:$run_id" ]] || break
    [[ $chunk =~ ^[A-Za-z0-9+/=]{1,160}$ ]] || abort_bootstrap 'invalid supervisor chunk'
    encoded+=$chunk
    (( ${#encoded} <= expected_length )) || abort_bootstrap 'supervisor transfer exceeded its expected size'
    sequence=$((sequence+1))
    printf 'MC_BOOT_ACK:%s:%s\n' "$run_id" "$sequence"
done
(( ${#encoded} == expected_length )) || abort_bootstrap 'supervisor transfer incomplete'
checksum=$(printf '%s' "$encoded" | sha256sum) || abort_bootstrap 'could not check the supervisor'
[[ ${checksum%% *} == "$expected_hash" ]] || abort_bootstrap 'supervisor checksum mismatch'
supervisor=$(printf '%s' "$encoded" | base64 -d) || abort_bootstrap 'could not decode the supervisor'
bash -n <<< "$supervisor" || abort_bootstrap 'invalid supervisor shell syntax'

if [[ -n $terminal_state ]]; then
    stty "$terminal_state" || abort_bootstrap 'could not restore terminal settings'
    trap - EXIT HUP INT TERM
fi
# Keep stdin attached to the final terminal for the two-hop payload upload.
exec bash -c "$supervisor" -- "$run_id" "$@"
