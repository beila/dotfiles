#!/usr/bin/env bash
set -euo pipefail

sync_repo=$(cd "$(dirname "$0")" && pwd)/sync_repo
test_root=$(mktemp -d "${TMPDIR:-/tmp}/sync_repo_snapshot.XXXXXX")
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
if [[ $1 = new && ${SNAPSHOT_TEST_EDIT_NEW:-0} = 1 ]]; then
    printf 'concurrent edit\n' >working-file
fi
if [[ $1 = new && -n ${SNAPSHOT_TEST_MARKER_NEW:-} ]]; then
    mkdir -p -- "$SNAPSHOT_TEST_MARKER_NEW"
fi
if [[ $1 = workspace && $2 = update-stale && -n ${SNAPSHOT_TEST_UPDATE_REV:-} ]]; then
    "$SNAPSHOT_TEST_JJ" "$@" || exit $?
    exec "$SNAPSHOT_TEST_JJ" --ignore-working-copy log --no-graph -r @ -T commit_id >"$SNAPSHOT_TEST_UPDATE_REV"
fi
if [[ $1 = new && ${SNAPSHOT_TEST_MOVE_NEW:-0} = 1 ]]; then
    "$SNAPSHOT_TEST_JJ" new sibling -m 'other work' || exit 1
fi
exec "$SNAPSHOT_TEST_JJ" "$@"
STUB
for tool in claude kiro-cli ollama; do
    ln -s /bin/false "$test_root/bin/$tool"
done
# Select the file list fallback without starting or contacting a model server.
printf '#!/bin/sh\ncase "$*" in */api/tags) exit 0;; esac\nexit 1\n' >"$test_root/bin/curl"
chmod +x "$test_root/bin/jj" "$test_root/bin/hostnamectl" "$test_root/bin/curl"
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

# Describing the ancestor rewrites the snapshot again before the push.
printf 'ancestor\n' >ancestor-file
jj new
printf 'sibling\n' >sibling-file
sibling=$(jj log --no-graph -r @ -T commit_id)
mv sibling-file snapshot-file
jj bookmark create sibling -r "$sibling"
jj rebase -r sibling -d @--
sibling=$(jj log --no-graph -r sibling -T commit_id)
[[ $(jj log --no-graph -r @ -T 'divergent && !empty && !description') = true ]] || fail 'expected divergent WIP'
[[ $(jj log --no-graph -r sibling -T 'divergent && !empty && !description') = true ]] || fail 'expected undescribed sibling'
snapshot=$(jj log --no-graph -r @ -T commit_id)

sync_run divergent-wip || { cat "$test_root/divergent-wip.out" >&2; fail 'divergent WIP sync failed'; }
tip=$(jj log --no-graph -r @- -T commit_id)
[[ $(git rev-parse "$tip^{tree}") = "$(git rev-parse "$snapshot^{tree}")" ]] || fail 'wrong snapshot tree'
[[ $(jj log --no-graph -r @- -T 'description.first_line()') = 'Change snapshot-file' ]] || fail 'described the wrong diff'
[[ $(jj log --no-graph -r @-- -T 'description.first_line()') = 'Change ancestor-file' ]] || fail 'missing ancestor rewrite'
[[ $(git --git-dir="$remote" rev-parse testhost/default) = "$tip" ]] || fail 'wrong workspace snapshot after rewrite'
[[ $(git --git-dir="$remote" rev-parse main) = "$tip" ]] || fail 'wrong main after rewrite'
[[ $(jj log --no-graph -r sibling -T commit_id) = "$sibling" ]] || fail 'changed local sibling'
[[ $(git --git-dir="$remote" rev-parse testhost/sibling) = "$sibling" ]] || fail 'wrong sibling backup'

printf 'pending edit\n' >pending-file
pending=$(jj log --no-graph -r @ -T change_id)
SNAPSHOT_TEST_EDIT_NEW=1 sync_run concurrent-edit || { cat "$test_root/concurrent-edit.out" >&2; fail 'concurrent edit sync failed'; }
[[ $(jj log --no-graph -r @- -T change_id) = "$pending" ]] || fail 'snapshotted a different change'
[[ $(jj log --no-graph -r @- -T 'description.first_line()') = 'Change pending-file,working-file' ]] || fail 'described the stale diff'
[[ $(jj file show -r @- working-file) = 'concurrent edit' ]] || fail 'lost the concurrent edit locally'
tip=$(jj log --no-graph -r @- -T commit_id)
[[ $(git --git-dir="$remote" rev-parse testhost/default) = "$tip" ]] || fail 'wrong snapshot for concurrent edit'
[[ $(git --git-dir="$remote" show testhost/default:working-file) = 'concurrent edit' ]] || fail 'lost the concurrent edit on the remote'
[[ $(git --git-dir="$remote" rev-parse main) = "$tip" ]] || fail 'wrong main for concurrent edit'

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
printf 'pending elsewhere\n' >pending-file
before_move=$(jj log --no-graph -r @ -T commit_id)
refs >"$test_root/before-move"
rc=0
SNAPSHOT_TEST_MOVE_NEW=1 sync_run moved-workspace || rc=$?
[[ $rc = 1 ]] || fail "moved workspace exited $rc"
expect_log moved-workspace '\[ERROR\].*SNAPSHOT-FAIL jj new'
[[ $(jj log --no-graph -r @ -T 'description.first_line()') = 'other work' ]] || fail 'moved the new working copy'
[[ $(jj file show -r "$before_move" pending-file) = 'pending elsewhere' ]] || fail 'lost pending work'
diff -u "$test_root/before-move" <(refs)
echo 'PASS: snapshot failures, divergent snapshots, concurrent edits, and remote discovery'

marker_blocked() {
    local name=$1 rc=0
    sync_run "$name" || rc=$?
    if [[ $rc != 1 ]]; then
        git --git-dir="$remote" diff --name-status "$base" main >&2
        fail "$name exited $rc"
    fi
    expect_log "$name" 'SNAPSHOT-FAIL.*instapaper-picker/\.git'
    [[ $(cat "$article") = edited ]] || fail "$name changed the hidden file"
    [[ $(cat outside) = pending ]] || fail "$name lost the other edit"
    [[ -d $marker ]] || fail "$name removed the marker"
    [[ ! -s $SNAPSHOT_TEST_TRACE ]] || fail "$name reached remote discovery"
    diff -u "$test_root/marker-refs" <(refs)
}

test_empty_marker() (
    local remote="$test_root/marker.git" base marker article pending update_rev tip parent
    export SNAPSHOT_TEST_TRACE="$test_root/marker.trace"
    cd "$test_root"
    git init -q --bare -b main "$remote"
    jj git init --colocate marker-repo
    cd marker-repo
    jj git remote add origin "$remote"
    jj config set --repo sync.remote-bookmark main@origin
    jj config set --repo sync.snapshot-url "$remote"
    marker=instapaper-picker/.git
    article=$'instapaper-picker/archive/first\narticle'
    mkdir -p instapaper-picker/archive nested/subdir gitfile retired
    printf 'original\n' >"$article"
    touch outside retired/remove-me nested/subdir/tracked gitfile/tracked
    jj describe -m base
    jj new -m 'pending work'
    base=$(jj log --no-graph -r @- -T commit_id)
    git push -q "$remote" "$base:refs/heads/main" "$base:refs/heads/testhost/default"
    refs >"$test_root/marker-refs"
    pending=$(jj log --no-graph -r @ -T change_id)

    printf 'pending\n' >outside
    printf 'edited\n' >"$article"
    rm retired/remove-me
    mkdir "$marker" retired/.git
    SNAPSHOT_TEST_UPDATE_REV="$test_root/update-rev" marker_blocked marker-present
    update_rev=$(cat "$test_root/update-rev")
    [[ $(git show "$base:$article") = original ]] || fail 'article missing from the base'
    [[ $(git show "$update_rev:outside") = pending ]] || fail 'missing update-stale snapshot'
    [[ -z $(git ls-tree "$update_rev" -- "$article") ]] || fail 'update-stale still sees the hidden file'
    [[ $(jj --ignore-working-copy log --no-graph -r @ -T change_id) = "$pending" ]] || fail 'finalized the masked change'
    marker_blocked marker-still-present

    rmdir "$marker"
    git init -q nested
    mkdir nested/subdir/.git
    git init -q --separate-git-dir="$test_root/inner.git" gitfile
    sync_run marker-cleared
    tip=$(git --git-dir="$remote" rev-parse main)
    [[ $(git --git-dir="$remote" rev-parse "$tip^") = "$base" ]] || fail 'published an intermediate deletion'
    [[ $(git --git-dir="$remote" show "$tip:$article") = edited ]] || fail 'lost the hidden edit on recovery'
    [[ $(git --git-dir="$remote" show "$tip:outside") = pending ]] || fail 'lost the other edit on recovery'
    [[ $(git --git-dir="$remote" ls-tree "$tip" -- retired nested gitfile) = '' ]] || fail 'lost a legitimate removal'
    [[ -f nested/.git/HEAD && -f nested/subdir/tracked && -f gitfile/.git && -f gitfile/tracked ]] || fail 'changed a nested repository'
    [[ $(git --git-dir="$remote" rev-parse testhost/default) = "$tip" ]] || fail 'wrong recovered workspace snapshot'
    echo 'PASS: update-stale phantom deletions, recovery, real removal and nested Git repository'

    jj workspace add --no-colocate --name linked -r @- "$test_root/linked"
    cd "$test_root/linked"
    mkdir .git
    base=$tip
    refs >"$test_root/marker-refs"
    : >"$SNAPSHOT_TEST_TRACE"
    printf 'another edit\n' >linked-file
    pending=$(jj log --no-graph -r @ -T change_id)
    SNAPSHOT_TEST_MARKER_NEW=$marker marker_blocked marker-at-new
    [[ $(jj --ignore-working-copy log --no-graph -r @ -T change_id) = "$pending" ]] || fail 'jj new finalized the deletions'
    rmdir "$marker"
    sync_run marker-race-cleared
    tip=$(git --git-dir="$remote" rev-parse testhost/linked)
    [[ $(git --git-dir="$remote" rev-parse "$tip^") = "$base" ]] || fail 'race published an intermediate deletion'
    [[ $(git --git-dir="$remote" show "$tip:linked-file") = 'another edit' ]] || fail 'lost the linked edit'
    [[ $(git --git-dir="$remote" show "$tip:$article") = edited ]] || fail 'race published the deletions'
    [[ $(git --git-dir="$remote" rev-parse main) = "$tip" ]] || fail 'wrong main after the race'
    echo 'PASS: jj new marker race and recovery in a linked workspace'

    # Resume at an empty child after another command finalized the deletions.
    refs >"$test_root/marker-refs"
    : >"$SNAPSHOT_TEST_TRACE"
    mkdir "$marker"
    jj new
    parent=$(jj --ignore-working-copy log -r @- --no-graph -T commit_id)
    marker_blocked marker-parent
    [[ $(jj --ignore-working-copy log -r @- --no-graph -T commit_id) = "$parent" ]] || fail 'rewrote the masked parent'
    echo 'PASS: resumed sync blocks an already finalized parent while the marker exists'
)
test_empty_marker
