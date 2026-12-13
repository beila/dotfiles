#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER=$ROOT/xwindow/bin/midway-remote-status
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP
export XDG_RUNTIME_DIR="$TMP/runtime" MIDWAY_STATUS_COMMAND="$TMP/local-checker"
export XDG_CONFIG_HOME="$TMP/config"
export LOCAL_CODE=0 SSH_CODE=0
unset MIDWAY_REMOTE_STATUS_FILE DISPLAY WAYLAND_DISPLAY
cache=$XDG_RUNTIME_DIR/midway-remote-status-${UID}.tsv
mkdir "$TMP/bin"
REAL_TIMEOUT=$(command -v timeout)
export REAL_TIMEOUT PATH="$TMP/bin:$PATH"

cat > "$MIDWAY_STATUS_COMMAND" <<'EOF'
#!/usr/bin/env bash
[[ $# == 1 && $1 == --session-only ]] || exit 64
printf x >> "$TMP/local-calls"
cat "$TMP/local-output"
exit "$LOCAL_CODE"
EOF
cat > "$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
printf x >> "$TMP/ssh-calls"
printf '%s\n' "$@" > "$TMP/ssh-args"
printf 'private SSH diagnostic\n' >&2
if [[ ${SLOW_SSH:-0} == 1 ]]; then sleep 3; fi
cat "$TMP/ssh-output"
exit "$SSH_CODE"
EOF
cat > "$TMP/bin/timeout" <<'EOF'
#!/usr/bin/env bash
[[ $1 == --kill-after=* && $2 =~ ^[1-9][0-9]*s$ && $3 == ssh ]] || exit 64
if [[ ${SLOW_SSH:-0} == 1 ]]; then
    shift 2
    exec "$REAL_TIMEOUT" --kill-after=1s 0.2s "$@"
fi
exec "$REAL_TIMEOUT" "$@"
EOF
chmod +x "$MIDWAY_STATUS_COMMAND" "$TMP/bin/ssh" "$TMP/bin/timeout"

remote() {
    SSH_CODE=$1
    shift
    printf '%s\t%s\t%s\t%s\t%s\n' "$@" > "$TMP/ssh-output"
}

start_case() {
    if (( $# )); then
        export MIDWAY_REMOTE_STATUS_FILE="$TMP/$1/status.tsv"
        cache=$MIDWAY_REMOTE_STATUS_FILE
    fi
    : > "$TMP/local-calls"
    : > "$TMP/ssh-calls"
    LOCAL_CODE=0
    printf 'valid\t99000\t1000\tserver\t0\n' > "$TMP/local-output"
    remote 0 valid 2200 1000 server 1800
}

tick() {
    MIDWAY_NOW=$1 "$HELPER" --poll c > "$TMP/out" 2> "$TMP/err"
    [[ ! -s $TMP/out && ! -s $TMP/err ]]
}

expect_calls() {
    local actual_local actual_ssh
    actual_local=$(wc -c < "$TMP/local-calls")
    actual_ssh=$(wc -c < "$TMP/ssh-calls")
    if (( actual_local != $1 || actual_ssh != $2 )); then
        printf 'Expected %s local and %s SSH calls, got %s and %s\n' "$1" "$2" "$actual_local" "$actual_ssh" >&2
        exit 1
    fi
}

expect_read() {
    local when=$1 expected_code code=0
    shift
    case $1 in valid) expected_code=0 ;; unknown) expected_code=2 ;; *) expected_code=1 ;; esac
    MIDWAY_NOW=$when "$HELPER" > "$TMP/read" || code=$?
    if (( code != expected_code )); then
        printf 'At %s expected %s (exit %s), got exit %s\n' "$when" "$1" "$expected_code" "$code" >&2
        cat "$TMP/read" >&2
        exit 1
    fi
    (IFS=$'\t'; printf '%s\n' "$*") > "$TMP/expected"
    diff -u "$TMP/expected" "$TMP/read"
}

start_case
expect_read 1000 unknown 0 0 stale 0
LOCAL_CODE=1 tick 1000
expect_read 1000 unknown 0 0 workstation-session 0
tick 1299
expect_calls 1 0
SSH_CODE=255 tick 1300
expect_read 1599 unknown 0 0 ssh 0
expect_read 1600 unknown 0 0 stale 0
expect_calls 2 1
printf 'invalid\t5000\t1600\tserver\t0\n' > "$TMP/local-output"
LOCAL_CODE=1 tick 1600
expect_read 1600 unknown 0 0 workstation-session 0
printf 'unknown\t5000\t1900\tnetwork\t0\n' > "$TMP/local-output"
LOCAL_CODE=2 tick 1900
expect_read 1900 unknown 0 0 workstation-session 0
printf 'shell noise\n' > "$TMP/local-output"
tick 2200
expect_read 2200 unknown 0 0 workstation-session 0
expect_calls 5 1

# The ten-minute check detects renewal before either cookie expires.
start_case renewal
remote 0 valid 80000 10000 server 50000
tick 10000
remote 0 valid 100000 10600 server 65000
before=$(stat -c '%i %Y' "$cache")
for when in 10060 10300 10599; do tick "$when"; done
[[ $(stat -c '%i %Y' "$cache") == "$before" ]]
expect_read 10599 valid 80000 10000 server 50000 observed
expect_read 10600 valid 80000 10000 server 50000 estimated
expect_calls 1 1
tick 10600
expect_read 10601 valid 100000 10600 server 65000 observed
expect_calls 2 2
SSH_CODE=255 tick 11200
tick 11499
expect_read 11499 valid 100000 10600 server 65000 estimated
expect_calls 3 3

# A login can change the session before the next scheduled SSH check.
start_case explicit_refresh
remote 0 valid 18000 1000 server 9000
tick 1000
remote 0 valid 80000 1005 server 60000
tick 1005
expect_read 1005 valid 18000 1000 server 9000 observed
MIDWAY_NOW=1005 "$HELPER" --refresh c
expect_read 1005 valid 80000 1005 server 60000 observed
# shellcheck disable=SC2016
rg -Fxq 'exec "$HOME/.dotfiles/bin/midway-status" --refresh' "$TMP/ssh-args"
tick 1065
expect_calls 2 2
LOCAL_CODE=1 MIDWAY_NOW=1066 "$HELPER" --refresh c
expect_read 1066 valid 80000 1005 server 60000 estimated
expect_calls 3 2

# The temporary interval applies to deletion and renewal on the remote host.
start_case fast_poll
tick 1000
mkdir -p "$XDG_CONFIG_HOME/midway-status"
override=$XDG_CONFIG_HOME/midway-status/one-minute-polling
touch "$override"
remote 1 missing 0 0 local 0
tick 1059
expect_calls 1 1
tick 1060
expect_read 1060 missing 0 1060 local 0 observed
remote 0 valid 5000 1120 server 4000
tick 1119
expect_calls 2 2
tick 1120
expect_read 1120 valid 5000 1120 server 4000 observed
rm -- "$override"
tick 1180
tick 1719
expect_calls 3 3
remote 0 valid 5000 1720 server 4000
tick 1720
expect_calls 4 4

# A retry cannot extend an earlier observation or erase its cookie deadlines.
start_case outage
remote 0 valid 2200 1250 server 1800
tick 1250
tick 1740
tick 1799
expect_read 1799 valid 2200 1250 server 1800 observed
expect_read 1800 invalid 2200 1250 aea-cookie 1800 estimated
expect_calls 1 1
exec 3< "$cache"
cp -- "$cache" "$TMP/before"
SSH_CODE=255 tick 1800
cmp "$TMP/before" /dev/fd/3
exec 3<&-
[[ $(stat -c %a "$cache") == 600 ]]
expect_read 1820 invalid 2200 1250 aea-cookie 1800 estimated
tick 2099
expect_calls 2 2
LOCAL_CODE=2 tick 2100
tick 2200
expect_read 2200 expired 2200 1250 local 1800 estimated
expect_calls 3 2
remote 2 unknown 9000 2400 network 8000
tick 2400
expect_read 2699 expired 2200 1250 local 1800 estimated
remote 0 valid 11000 2700 server 10000
tick 2700
expect_read 2700 valid 11000 2700 server 10000 observed
expect_calls 5 4

# A rejected posture still has a known AEA cookie deadline.
start_case posture
remote 1 invalid 3800 3000 aea-posture 3300
tick 3000
tick 3299
expect_read 3299 invalid 3800 3000 aea-posture 3300 observed
expect_read 3300 invalid 3800 3000 aea-cookie 3300 estimated
remote 1 invalid 3800 3300 aea-cookie 3300
tick 3300
tick 3799
expect_read 3799 invalid 3800 3300 aea-cookie 3300 observed
expect_read 3800 expired 3800 3300 local 3300 estimated
expect_calls 2 2
remote 1 expired 3800 0 local 3300
tick 3800
expect_read 3800 expired 3800 3800 local 3300 observed
tick 4099
expect_read 4100 expired 3800 3800 local 3300 estimated
expect_calls 3 3

# A future cookie timestamp cannot reverse a confirmed failure.
for state in missing invalid; do
    start_case "$state"
    if [[ $state == missing ]]; then expiry=0 reason=local; else expiry=9000 reason=server; fi
    remote 1 "$state" "$expiry" 0 "$reason" 8000
    tick 1000
    tick 1299
    expect_read 1299 "$state" "$expiry" 1000 "$reason" 8000 observed
    remote 2 unknown 18000 1300 network 16000
    tick 1300
    expect_read 1310 "$state" "$expiry" 1000 "$reason" 8000 estimated
    expect_calls 2 2
done

start_case cookie
remote 2 unknown 0 950 network 0
tick 700
expect_read 700 unknown 0 0 ssh 0
remote 2 unknown 2000 995 network 1500
tick 1000
expect_read 1000 valid 2000 995 local 1500 estimated
tick 1299
expect_calls 2 2
remote 2 unknown 2400 1300 response 1700
tick 1300
expect_read 1300 valid 2400 1300 local 1700 estimated
SSH_CODE=255 tick 1600
expect_read 1700 invalid 2400 1300 aea-cookie 1700 estimated
expect_read 2400 expired 2400 1300 local 1700 estimated
expect_calls 4 4

# A legacy record has five fields. Its file time dates a missing or expired result.
start_case legacy
mkdir -p -- "${cache%/*}"
printf 'missing\t0\t0\tlocal\t0\n' > "$cache"
touch -d @1000 "$cache"
expect_read 1010 missing 0 1000 local 0 observed
expect_read 1300 missing 0 1000 local 0 estimated
printf 'valid\t9000\t1000\tserver\t1400\n' > "$cache"
touch -d @1050 "$cache"
tick 1399
expect_read 1399 valid 9000 1000 server 1400 observed
expect_read 9000 expired 9000 1000 local 1400 estimated
expect_read 1049 unknown 0 0 stale 0
expect_calls 0 0
printf 'valid\t9000\t1000\tserver\t7000\tuntrusted\n' > "$cache"
touch -d @1050 "$cache"
expect_read 1050 unknown 0 0 stale 0
printf 'unknown\t9000\t1000\tssh\t0\testimated\n' > "$cache"
touch -d @1050 "$cache"
expect_read 1050 unknown 0 0 stale 0
tick 1050
expect_read 1050 valid 2200 1000 server 1800 observed
expect_calls 1 1

start_case malformed
when=1000
for output in $'banner\nvalid\t2200\t1000\tserver\t1800' $'valid\t2200\t1000\tserver\t1800\n' \
    $'valid\t2200\t1000\tserver\t1800\tobserved' $'valid\t2200\t1000\tsecret-token\t1800' \
    $'valid\t\t2200\t1000\tserver\t1800' $'valid\t2200\tbad\tserver\t1800' \
    $'invalid\t2200\t1000\tserver\t1800'; do
    printf '%s\n' "$output" > "$TMP/ssh-output"
    tick "$when"
    expect_read "$when" unknown 0 0 ssh 0
    cmp "$TMP/read" "$cache"
    (( when += 300 ))
done
printf 'valid\t2200\t1000\tserver\t1800\0\n' > "$TMP/ssh-output"
tick "$when"
expect_read "$when" unknown 0 0 ssh 0
(( when += 300 ))
remote 0 valid 50000 "$when" server 45000
SLOW_SSH=1 tick "$when"
expect_read "$when" unknown 0 0 ssh 0
mapfile -t ssh_args < "$TMP/ssh-args"
# shellcheck disable=SC2016
[[ ${ssh_args[-2]} == c && ${ssh_args[-1]} == 'exec "$HOME/.dotfiles/bin/midway-status"' ]]
rg -Fxq -- '-nT' "$TMP/ssh-args"
rg -Fxq 'BatchMode=yes' "$TMP/ssh-args"
rg -qx 'ConnectTimeout=[1-9][0-9]*' "$TMP/ssh-args"

start_case concurrent
tick 1000 &
first=$!
tick 1000 &
second=$!
wait "$first"
wait "$second"
expect_read 1000 valid 2200 1000 server 1800 observed
expect_calls 1 1

mkdir "$TMP/directory"
if MIDWAY_REMOTE_STATUS_FILE="$TMP/directory" MIDWAY_NOW=1000 "$HELPER" --poll c 2>/dev/null; then
    exit 1
fi

printf 'midway remote status tests passed\n'
