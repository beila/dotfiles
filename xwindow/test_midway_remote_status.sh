#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER=$ROOT/xwindow/bin/midway-remote-status
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export TMP
export XDG_RUNTIME_DIR="$TMP/runtime" MIDWAY_STATUS_COMMAND="$TMP/local-checker"
unset MIDWAY_REMOTE_STATUS_FILE
cache=$XDG_RUNTIME_DIR/midway-remote-status-${UID}.tsv
mkdir "$TMP/bin"
export PATH="$TMP/bin:$PATH"
export LOCAL_CODE=0 SSH_CODE=0

cat > "$MIDWAY_STATUS_COMMAND" <<'EOF'
#!/usr/bin/env bash
[[ $# == 1 && $1 == --session-only ]] || exit 64
printf x >> "$TMP/local-calls"
cat "$TMP/local-output"
exit "$LOCAL_CODE"
EOF
cat > "$TMP/bin/ssh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$TMP/ssh-args"
printf 'private SSH diagnostic\n' >&2
if [[ ${SLOW_SSH:-0} == 1 ]]; then sleep 3; fi
cat "$TMP/ssh-output"
exit "$SSH_CODE"
EOF
chmod +x "$MIDWAY_STATUS_COMMAND" "$TMP/bin/ssh"

expect_read() {
    local code=0
    "$HELPER" > "$TMP/read" || code=$?
    if [[ $code != "$1" ]]; then
        printf 'Expected reader exit %s, got %s\n' "$1" "$code" >&2
        exit 1
    fi
    diff -u <(printf '%s\n' "$2") "$TMP/read"
}

expect_poll() {
    "$HELPER" --poll c > "$TMP/out" 2> "$TMP/err"
    [[ ! -s $TMP/out && ! -s $TMP/err ]]
    expect_read "$@"
    cmp "$TMP/read" "$cache"
}

valid=$'valid\t2200\t1000\tserver\t1800'
invalid=$'invalid\t2200\t1000\taea-posture\t1800'
expired=$'expired\t999\t0\tlocal\t1800'
missing=$'missing\t0\t0\tlocal\t0'
unknown=$'unknown\t2200\t1000\tnetwork\t1800'
workstation=$'unknown\t0\t0\tworkstation-session\t0'
ssh_failure=$'unknown\t0\t0\tssh\t0'
stale=$'unknown\t0\t0\tstale\t0'

expect_read 2 "$stale"
for record in "$invalid" "$unknown" "$valid" 'shell noise'; do
    printf '%s\n' "$record" > "$TMP/local-output"
    case $record in
        "$invalid"|"$valid") LOCAL_CODE=1 ;;
        "$unknown") LOCAL_CODE=2 ;;
        *) LOCAL_CODE=0 ;;
    esac
    expect_poll 2 "$workstation"
done
[[ ! -e $TMP/ssh-args ]]

LOCAL_CODE=0
printf '%s\n' "$valid" > "$TMP/local-output"
for record in "$valid" "$invalid" "$expired" "$missing" "$unknown"; do
    case $record in
        "$valid") SSH_CODE=0 ;;
        "$unknown") SSH_CODE=2 ;;
        *) SSH_CODE=1 ;;
    esac
    printf '%s\n' "$record" > "$TMP/ssh-output"
    expect_poll "$SSH_CODE" "$record"
done
mapfile -t ssh_args < "$TMP/ssh-args"
# shellcheck disable=SC2016
[[ ${ssh_args[-2]} == c && ${ssh_args[-1]} == 'exec "$HOME/.dotfiles/bin/midway-status"' ]]
rg -Fxq -- '-nT' "$TMP/ssh-args"
rg -Fxq 'BatchMode=yes' "$TMP/ssh-args"
rg -qx 'ConnectTimeout=[1-9][0-9]*' "$TMP/ssh-args"

export MIDWAY_REMOTE_STATUS_FILE="$TMP/custom/status.tsv"
cache=$MIDWAY_REMOTE_STATUS_FILE
SSH_CODE=0
for output in "$invalid" "$unknown" $'banner\n'"$valid" "$valid"$'\n' "$valid"$'\t extra' \
    $'valid\t2200\t1000\tsecret-token\t1800' $'valid\t\t2200\t1000\tserver\t1800' \
    $'valid\t2200\tbad\tserver\t1800'; do
    printf '%s\n' "$output" > "$TMP/ssh-output"
    expect_poll 2 "$ssh_failure"
done
printf '%s\0\n' "$valid" > "$TMP/ssh-output"
expect_poll 2 "$ssh_failure"
printf '%s\n' "$valid" > "$TMP/ssh-output"
SSH_CODE=255 expect_poll 2 "$ssh_failure"

# A short test deadline exercises a stalled SSH connection.
REAL_TIMEOUT=$(command -v timeout)
export REAL_TIMEOUT
cat > "$TMP/bin/timeout" <<'EOF'
#!/usr/bin/env bash
[[ $1 == --kill-after=* && $2 =~ ^[1-9][0-9]*s$ && $3 == ssh ]] || exit 64
shift 2
exec "$REAL_TIMEOUT" --kill-after=1s 0.2s "$@"
EOF
chmod +x "$TMP/bin/timeout"
SLOW_SSH=1 expect_poll 2 "$ssh_failure"

# An open reader retains the previous complete record after publication.
exec 3< "$cache"
expect_poll 0 "$valid"
diff -u <(printf '%s\n' "$ssh_failure") /dev/fd/3
exec 3<&-
[[ $(stat -c %a "$cache") == 600 ]]

printf '%s\n' "$invalid" > "$TMP/ssh-output"
SSH_CODE=1 expect_poll 1 "$invalid"
: > "$TMP/ssh-args"
: > "$TMP/local-calls"
printf '#!/bin/sh\necho 1000\n' > "$TMP/bin/date"
chmod +x "$TMP/bin/date"
touch -d @850 "$cache"
expect_read 1 "$invalid"
touch -d @849 "$cache"
expect_read 2 "$stale"
touch -d @1001 "$cache"
expect_read 2 "$stale"
printf '%s\n%s\n' "$invalid" "$valid" > "$cache"
touch -d @1000 "$cache"
expect_read 2 "$stale"
[[ ! -s $TMP/ssh-args && ! -s $TMP/local-calls ]]

mkdir "$TMP/directory"
if MIDWAY_REMOTE_STATUS_FILE="$TMP/directory" "$HELPER" --poll c 2>/dev/null; then
    exit 1
fi

printf 'midway remote status tests passed\n'
