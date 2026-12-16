#!/usr/bin/env bash
set -euo pipefail

sync_repo=$(cd "$(dirname "$0")" && pwd)/sync_repo
test_root=$(mktemp -d /tmp/sync_repo_snapshot.XXXXXX)
trap 'rm -rf -- "$test_root"' EXIT
cd "$test_root"
export JJ_CONFIG="$test_root/jj.toml" XDG_STATE_HOME="$test_root/state"
export XDG_CONFIG_HOME="$test_root/config" XDG_CACHE_HOME="$test_root/cache" XDG_DATA_HOME="$test_root/data"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_ALLOW_PROTOCOL=file
export LOG_NOTIFY_MODE=never LOG_KEEP_THRESHOLD=DEBUG SYNC_LOG_ROOT_KEEP=1
export SYNC_REPO_MIN_FREE_MB=0
cat >"$JJ_CONFIG" <<'TOML'
[user]
name = "Snapshot Test"
email = "snapshot@example.invalid"
TOML

fail() { echo "FAIL: $*" >&2; exit 1; }
sync_run() {
    LOG_ROOT="$test_root/logs/$1" bash "$sync_repo" "$PWD" >"$test_root/$1.out" 2>&1
}
refs() { git --git-dir="$remote" for-each-ref --format='%(refname) %(objectname)'; }
expect_log() { rg -q "$2" "$test_root/logs/$1" || fail "$1 missing $2"; }

remote="$test_root/origin.git"
git init -q --bare -b main "$remote"
jj git init --colocate repo
cd repo
jj git remote add origin "$remote"
printf 'base\n' >tracked
jj describe -m base
jj new -m topic
base=$(jj log --no-graph -r @- -T commit_id)
git push -q "$remote" "$base:refs/heads/main" "$base:refs/heads/topic"
printf 'listed\n' >topic-file
jj new -m 'working copy'
jj bookmark set topic -r @-
topic=$(jj log --no-graph -r topic -T commit_id)
refs >"$test_root/before"

export SNAPSHOT_TEST_JJ
SNAPSHOT_TEST_JJ=$(command -v jj)
export SNAPSHOT_TEST_TRACE="$test_root/list.trace"
mkdir "$test_root/bin"
printf '#!/bin/sh\necho testhost\n' >"$test_root/bin/hostnamectl"
cat >"$test_root/bin/jj" <<'STUB'
#!/usr/bin/env bash
if [[ " $* " == *" git remote list "* ]]; then
    echo "$*" >>"$SNAPSHOT_TEST_TRACE"
    [[ ${SNAPSHOT_TEST_FAIL_LIST:-0} = 0 ]] || exit 1
fi
if [[ $1 = new && ${SNAPSHOT_TEST_LOCK_NEW:-0} = 1 ]]; then
    touch .git/index.lock
fi
exec "$SNAPSHOT_TEST_JJ" "$@"
STUB
chmod +x "$test_root/bin/jj" "$test_root/bin/hostnamectl"
export PATH="$test_root/bin:$PATH"

blocked() {
    local rc=0
    sync_run "$1" || rc=$?
    [[ $rc = 1 ]] || fail "$1 exited $rc"
    expect_log "$1" "\[ERROR\].*SNAPSHOT-FAIL jj $2 .*index\.lock"
    [[ ! -s "$SNAPSHOT_TEST_TRACE" ]] || fail "$1 reached remote discovery"
    if rg -q 'REMOTE-LIST-FAIL|NO-SYNC-CONFIG' "$test_root/logs/$1"; then
        fail "$1 misclassified the snapshot failure"
    fi
    [[ -e .git/index.lock ]] || fail "$1 removed the Git lock"
    diff -u "$test_root/before" <(refs)
}

printf 'pending\n' >working-file
touch .git/index.lock
blocked local-blocked log
rm .git/index.lock
sync_run local-recovered
expect_log local-recovered '\[INFO\].*NO-SYNC-CONFIG'
[[ $(jj file show -r @- working-file) = pending ]] || fail 'missing local edit'
diff -u "$test_root/before" <(refs)
jj describe -m 'next edit'
printf 'retry\n' >working-file
touch .git/index.lock
jj --ignore-working-copy config set --repo sync.remote-bookmark main@origin
jj --ignore-working-copy config set --repo sync.bookmarks topic@origin
jj --ignore-working-copy config set --repo sync.snapshot-url "$remote"
blocked configured-blocked log
rm .git/index.lock
SNAPSHOT_TEST_LOCK_NEW=1 blocked concurrent-lock new
rm .git/index.lock

sync_run recovered
diff -u <(printf '%s\n' '--ignore-working-copy git remote list' '--ignore-working-copy git remote list') "$SNAPSHOT_TEST_TRACE"
[[ $(git --git-dir="$remote" show main:working-file) = retry ]] || fail 'missing edit on main'
[[ $(git --git-dir="$remote" rev-parse topic) = "$topic" ]] || fail 'wrong listed bookmark'
[[ $(git --git-dir="$remote" rev-parse testhost/default) = "$(git --git-dir="$remote" rev-parse main)" ]] || fail 'wrong workspace snapshot'

# Keep both versions of the parent visible, as after an interrupted describe.
printf 'after recovery\n' >working-file
jj describe -m 'before rewrite'
jj new
old=$(jj log --no-graph -r @- -T commit_id)
jj describe -r @- -m 'after rewrite'
jj bookmark create retained -r "$old"
[[ $(jj log --no-graph -r @- -T divergent) = true ]] || fail 'expected a divergent parent'
parent=$(jj log --no-graph -r @- -T commit_id)
sync_run divergent-parent
[[ $(git --git-dir="$remote" rev-parse testhost/default) = "$parent" ]] || fail 'skipped divergent parent'

SNAPSHOT_TEST_FAIL_LIST=1 sync_run list-error
expect_log list-error '\[ERROR\].*REMOTE-LIST-FAIL main@origin: jj git remote list failed'
expect_log list-error '\[ERROR\].*REMOTE-LIST-FAIL sync.bookmarks: jj git remote list failed'

cat >"$test_root/fail-get-url" <<'STUB'
#!/usr/bin/env bash
[[ " $* " != *" remote get-url "* ]] || exit 1
exec git "$@"
STUB
chmod +x "$test_root/fail-get-url"
GIT_EXECUTABLE="$test_root/fail-get-url" sync_run url-error
expect_log url-error '\[ERROR\].*REMOTE-LIST-FAIL main@origin: git remote URL lookup failed'
expect_log url-error '\[ERROR\].*REMOTE-LIST-FAIL topic@origin: git remote URL lookup failed'

jj git remote remove origin
sync_run missing
expect_log missing "\[INFO\].*SKIP main@origin: remote 'origin' not configured"
expect_log missing "\[INFO\].*SKIP topic@origin: remote 'origin' not configured"
if rg -q 'REMOTE-LIST-FAIL' "$test_root/logs/missing"; then
    fail 'missing remote reported as a lookup failure'
fi
echo 'PASS: blocked snapshots, recovery, and both remote discovery paths'
