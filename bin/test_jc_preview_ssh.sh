#!/usr/bin/env bash
# Exercise the workstation launcher with an isolated zmx session and a loopback SSH server.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d)
export JC_TEST_DIR=$work JC_TEST_BRIDGE=$root/clipboard-bridge ZMX_DIR=$work/zmx
unset ZMX_SESSION
session="jc-preview-test-$$"
socket=$("$root/clipboard-bridge" prepare "$session")
export JC_TEST_SOCKET=$socket
http_pid=''
sshd_pid=''
zmx_pid=''
cleanup() {
    touch "$work/exit"
    if [[ -n $zmx_pid ]]; then wait "$zmx_pid" || true; fi
    if [[ -n $sshd_pid ]]; then kill "$sshd_pid" 2>/dev/null || true; fi
    if [[ -n $http_pid ]]; then kill "$http_pid" 2>/dev/null || true; fi
    rm -rf -- "$work"
    rm -f -- "$socket"
}
trap cleanup EXIT
wait_for() {
    for _ in {1..200}; do
        if "$@"; then return 0; fi
        sleep 0.05
    done
    printf 'Timed out waiting for %s\n' "$*" >&2
    return 1
}

mkdir -p "$work/site" "$work/bin"
printf 'first response\n' > "$work/site/index.html"
python3 -u -m http.server 0 --bind 127.0.0.1 --directory "$work/site" >"$work/http.log" 2>&1 &
http_pid=$!
wait_for rg -q ' port [0-9]+' "$work/http.log"
app_port=$(awk '/Serving HTTP/ {print $6; exit}' "$work/http.log")
ssh_port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
ssh-keygen -q -t ed25519 -N '' -f "$work/host"
ssh-keygen -q -t ed25519 -N '' -f "$work/client"
cat > "$work/sshd.conf" <<EOF
ListenAddress 127.0.0.1
Port $ssh_port
HostKey $work/host
PidFile $work/sshd.pid
AuthorizedKeysFile $work/client.pub
PasswordAuthentication no
KbdInteractiveAuthentication no
StrictModes no
MaxSessions 0
AllowTcpForwarding local
PermitOpen 127.0.0.1:$app_port
EOF
printf '[127.0.0.1]:%s %s\n' "$ssh_port" "$(cat "$work/host.pub")" > "$work/known_hosts"
cat > "$work/client.conf" <<EOF
Host jc-preview-test
    HostName 127.0.0.1
    Port $ssh_port
    IdentityFile $work/client
    IdentitiesOnly yes
    UserKnownHostsFile $work/known_hosts
    StrictHostKeyChecking yes
EOF
export JC_TEST_SSH
JC_TEST_SSH=$(command -v ssh)
cat > "$work/bin/ssh" <<'EOF'
#!/bin/sh
if test "$1" = -F; then exec "$JC_TEST_SSH" "$@"; fi
if test "$2" = -S; then printf '%s\n' "$3" > "$JC_TEST_DIR/control"; fi
exec "$JC_TEST_SSH" -F "$JC_TEST_DIR/client.conf" "$@"
EOF
chmod +x "$work/bin/ssh"
sshd=$(command -v sshd)
start_sshd() {
    "$sshd" -D -e -f "$work/sshd.conf" >> "$work/sshd.log" 2>&1 &
    sshd_pid=$!
    wait_for rg -q 'Server listening' "$work/sshd.log" || { cat "$work/sshd.log" >&2; return 1; }
}
start_sshd

cat > "$work/local-shell" <<'EOF'
set -eu
export PATH="$JC_TEST_DIR/bin:$PATH"
attach_bridge() {
    "$JC_TEST_BRIDGE" serve "$JC_TEST_SOCKET" --ssh-control "$JC_TEST_DIR/unused" --preview-host jc-preview-test &
    bridge=$!
}
attach_bridge
while ! test -f "$JC_TEST_DIR/detach" && ! test -f "$JC_TEST_DIR/exit"; do sleep 0.05; done
kill "$bridge"
wait "$bridge" || true
touch "$JC_TEST_DIR/detached"
while ! test -f "$JC_TEST_DIR/reattach"; do
    if test -f "$JC_TEST_DIR/exit"; then exit; fi
    sleep 0.05
done
attach_bridge
while ! test -f "$JC_TEST_DIR/exit"; do sleep 0.05; done
kill "$bridge"
wait "$bridge" || true
EOF
printf -v attach '%q ' zmx attach "$session" bash "$work/local-shell"
script -qefc "$attach" /dev/null </dev/null > "$work/zmx.log" 2>&1 &
zmx_pid=$!
wait_for test -S "$socket"
preview_url() { ZMX_SESSION=$session SSH_CONNECTION=test "$root/jc-preview" "$app_port"; }
url=$(preview_url)
fetch() { curl --noproxy '*' --silent --show-error --fail --max-time 8 "$url"; }
[[ $(fetch) == 'first response' ]]
touch "$work/detach"
wait_for test -f "$work/detached"
[[ $(fetch) == 'first response' ]]
kill "$sshd_pid"
wait "$sshd_pid" || true
sshd_pid=
"$JC_TEST_SSH" -F /dev/null -S "$(< "$work/control")" -O exit localhost
if fetch 2>/dev/null; then exit 1; fi
: > "$work/sshd.log"
start_sshd
printf 'reconnected\n' > "$work/site/index.html"
[[ $(fetch) == reconnected ]]
"$root/clipboard-bridge" prepare "$session" >/dev/null
touch "$work/reattach"
wait_for test -S "$socket"
[[ $(preview_url) == "$url" ]]
touch "$work/exit"
wait "$zmx_pid"
zmx_pid=
wait_for test ! -S "$(< "$work/control")"
if fetch 2>/dev/null; then exit 1; fi
printf 'PASS: same live URL after detach and SSH loss; shell exit closed the preview\n'
