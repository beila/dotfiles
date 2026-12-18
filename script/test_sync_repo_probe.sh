#!/usr/bin/env bash
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
test_root=$(mktemp -d)
trap 'rm -rf "$test_root"' EXIT
export LOG_REL_BASE="$test_root" LOG_NOTIFY_MODE=never LOG_KEEP_THRESHOLD=DEBUG SYNC_LOG_ROOT_KEEP=1
export XDG_STATE_HOME="$test_root/state"
export XDG_CONFIG_HOME="$test_root/config" JJ_CONFIG=/dev/null
export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export REAL_JJ
REAL_JJ=$(command -v jj)

mkdir "$test_root/bin"
cat > "$test_root/bin/jj" <<'SH'
#!/bin/sh
set -eu
case " $* " in
    *" -m rebase-probe "*)
        printf 'edit during probe creation\n' > "$checkout/notes"
        ;;
    *" resolve --tool=shim "*)
        if [ ! -e "$observed" ]; then
            "$REAL_JJ" --ignore-working-copy file show -r @ notes > "$observed"
            printf 'edit during attribute resolution\n' > "$checkout/notes"
            "$REAL_JJ" --ignore-working-copy new --no-edit 'root()' -m 'concurrent revision'
            "$REAL_JJ" --ignore-working-copy log --no-graph \
                -r 'description(substring:"concurrent revision")' -T commit_id > "$observed.revision"
        fi
        ;;
esac
exec "$REAL_JJ" "$@"
SH
chmod +x "$test_root/bin/jj"
export PATH="$test_root/bin:$PATH"

check() {
    if [[ "$2" != "$3" ]]; then
        printf 'FAIL %s: %s (expected %q, got %q)\n' "$mode" "$1" "$2" "$3" >&2
        cat "$test_root/$mode.out" >&2
        rg 'REBASE|SKIP|ERROR' "$LOG_ROOT" >&2 || true
        exit 1
    fi
}

for mode in remote-bookmark bookmarks; do
    export checkout="$test_root/local-$mode" observed="$test_root/observed-$mode"
    export LOG_ROOT="$test_root/logs-$mode"
    remote="$test_root/$mode.git"
    seed="$test_root/seed-$mode"
    git init --bare -q -b main "$remote"
    git init -q -b main "$seed"
    (
        cd "$seed"
        git config user.name Test
        git config user.email test@example.com
        printf 'events merge=union\nother merge=union\n' > .gitattributes
        printf 'base\n' | tee events other > notes
        git add .
        git commit -qm base
        git push -q "$remote" main
    )
    git clone -q "$remote" "$checkout"
    (
        cd "$checkout"
        jj git init --colocate >/dev/null 2>&1
        jj config set --repo user.name Test
        jj config set --repo user.email test@example.com
        jj config set --repo "sync.$mode" main@origin
        jj config set --repo ui.quiet true
        printf 'local\n' | tee -a events >> other
        jj describe -m 'local event' >/dev/null 2>&1
        jj bookmark set main -r @ >/dev/null 2>&1
        jj new >/dev/null 2>&1
    )
    (
        cd "$seed"
        printf 'remote\n' | tee -a events >> other
        git commit -qam 'remote event'
        git push -q "$remote" main
    )
    bash "$script_dir/sync_repo" "$checkout" > "$test_root/$mode.out" 2>&1
    cd "$checkout"
    check 'probe creation and reads leave the edit on disk' base "$(cat "$observed")"
    revision=$(cat "$observed.revision")
    [[ -n "$revision" ]]
    check 'the concurrent revision stays visible' "$revision" \
        "$(jj --ignore-working-copy log --no-graph -r 'description(substring:"concurrent revision")' -T commit_id)"
    check 'the temporary merge stays out of visible history' '' \
        "$(jj --ignore-working-copy log --no-graph -r 'description(substring:"rebase-probe")' -T commit_id)"
    check 'the working file keeps the latest edit' 'edit during attribute resolution' "$(cat notes)"
    check 'ordinary jj can read the working copy' 'edit during attribute resolution' "$(jj file show -r @ notes)"
    tip=$(git --git-dir="$remote" rev-parse main)
    check 'the real rebase reaches the remote' "$tip" "$(jj log --no-graph -r @- -T commit_id)"
    check 'the published tip excludes the intervening edits' base "$(git --git-dir="$remote" show main:notes)"
    for file in events other; do
        check "the real rebase resolved $file" $'base\nlocal\nremote' \
            "$(git --git-dir="$remote" show "main:$file" | sort)"
    done
    printf 'PASS %s\n' "$mode"
done
