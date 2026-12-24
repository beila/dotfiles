#!/usr/bin/env bash

set -u

SCRIPT=${1:-"$(cd "$(dirname "$0")" && pwd)/agent-fallback"}
LOGGER=${2:-"$(cd "$(dirname "$SCRIPT")" && pwd)/logger/log.sh"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/test-agent-fallback.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/output" "$tmp/work"
printf 'do the task' > "$tmp/prompt"
printf '' > "$tmp/calls"

make_agent() {
    local name=$1 body=$2
    {
        echo '#!/usr/bin/env bash'
        printf 'echo %q >> %q\n' "$name" "$tmp/calls"
        printf '%s\n' "$body"
    } > "$tmp/bin/$name"
    chmod +x "$tmp/bin/$name"
}

run_fallback() {
    LOG_ROOT="$tmp/logs" \
    LOG_NOTIFY_MODE=never \
    AGENT_FALLBACK_LOG_ROOT_KEEP=1 \
    AGENT_FALLBACK_LOGGER="$LOGGER" \
    AGENT_TEST_ARGS="$tmp/codex-args" \
    AGENT_FALLBACK_CODEX="$tmp/bin/codex" \
    AGENT_FALLBACK_CLAUDE="$tmp/bin/claude" \
    AGENT_FALLBACK_KIRO="$tmp/bin/kiro" \
        "$SCRIPT" \
        --cwd "$tmp/work" \
        --prompt-file "$tmp/prompt" \
        --output-dir "$tmp/output" \
        --timeout 10 \
        --task-name "test generation" \
        --failure-message "Test generation failed" "$@"
}

report_error() {
    LOG_ROOT="$tmp/logs" \
    AGENT_FALLBACK_LOG_ROOT_KEEP=1 \
    AGENT_FALLBACK_LOGGER="$LOGGER" \
        "$SCRIPT" \
        --task-name "test report" \
        --log-context "test-report" \
        --report-error "$1"
}

make_agent codex 'echo "Please sign in" >&2; exit 1'
make_agent claude 'echo "compiler failed" >&2; exit 2'
make_agent kiro 'echo "generated"; exit 0'
selected=$(run_fallback)
[ "$selected" = kiro ] || { echo "expected kiro, got $selected" >&2; exit 1; }
[ "$(tr '\n' ' ' < "$tmp/calls")" = "codex claude kiro " ] || exit 1

: > "$tmp/calls"
make_agent codex 'printf "%5000s\n" ""; echo "warning: Midway session expired but stdin is not a terminal" >&2; exit 0'
make_agent kiro 'echo "generated"; exit 0'
selected=$(run_fallback)
[ "$selected" = kiro ] || { echo "expected kiro after Codex auth warning, got $selected" >&2; exit 1; }
[ "$(tr '\n' ' ' < "$tmp/calls")" = "codex claude kiro " ] || exit 1

: > "$tmp/calls"
make_agent codex 'echo "Investigated authentication error handling" >&2; printf "%5000s\n" ""; exit 0'
selected=$(run_fallback)
[ "$selected" = codex ] || { echo "generic auth prose must not defer Codex" >&2; exit 1; }
[ "$(cat "$tmp/calls")" = codex ] || exit 1

# The fake Codex writes its answer to the file after -o, as the real CLI does.
codex_answer='out=""; for arg in "$@"; do [ "$previous" = -o ] && out=$arg; previous=$arg; done'
: > "$tmp/calls"
make_agent codex 'printf "%s\n" "$*" > "${AGENT_TEST_ARGS:?}"; previous=""; '"$codex_answer"'; echo "generated" > "$out"; exit 0'
make_agent claude 'echo "must not run" >&2; exit 2'
selected=$(run_fallback)
[ "$selected" = codex ] || exit 1
[ "$(cat "$tmp/calls")" = codex ] || exit 1
! rg -q -- '-s workspace-write' "$tmp/codex-args" || exit 1
! rg -q -- '--skip-git-repo-check' "$tmp/codex-args" || exit 1

mkdir -p "$tmp/work/.jj"
selected=$(run_fallback)
[ "$selected" = codex ] || exit 1
rg -q -- '--skip-git-repo-check' "$tmp/codex-args" || exit 1
selected=$(run_fallback --mode text)
[ "$selected" = codex ] || exit 1
rg -q -- '--skip-git-repo-check' "$tmp/codex-args" || exit 1
rg -q -- '-s read-only' "$tmp/codex-args" || exit 1
# A sandbox mount point leaves an empty .git directory in a jj workspace.
mkdir -p "$tmp/work/.git"
selected=$(run_fallback)
[ "$selected" = codex ] || exit 1
rg -q -- '--skip-git-repo-check' "$tmp/codex-args" || exit 1
: > "$tmp/work/.git/HEAD"
selected=$(run_fallback)
[ "$selected" = codex ] || exit 1
! rg -q -- '--skip-git-repo-check' "$tmp/codex-args" || exit 1
rm "$tmp/work/.git/HEAD"
rmdir "$tmp/work/.git" "$tmp/work/.jj"

: > "$tmp/calls"
make_agent codex 'printf "%5000s\nrate limit documentation\n" ""; exit 0'
selected=$(run_fallback)
[ "$selected" = codex ] || exit 1
[ "$(cat "$tmp/calls")" = codex ] || exit 1

: > "$tmp/calls"
make_agent codex 'echo "Please sign in" >&2; exit 1'
make_agent claude 'echo "API Error: Request rejected (429) - Too many tokens" >&2; exit 1'
make_agent kiro 'echo "temporarily unavailable" >&2; exit 1'
run_fallback >/dev/null 2>"$tmp/error"
[ "$?" -eq 75 ] || exit 1
[ "$(tr '\n' ' ' < "$tmp/calls")" = "codex claude kiro " ] || exit 1
[ ! -s "$tmp/error" ] || exit 1

: > "$tmp/calls"
make_agent codex 'echo "must not run" >&2; exit 2'
make_agent claude 'echo "unavailable" >&2; exit 2'
make_agent kiro 'echo "generated"; exit 0'
selected=$(run_fallback --skip codex)
[ "$selected" = kiro ] || exit 1
[ "$(tr '\n' ' ' < "$tmp/calls")" = "claude kiro " ] || exit 1

: > "$tmp/calls"
make_agent codex 'echo "must not run" >&2; exit 2'
make_agent claude 'echo "must not run" >&2; exit 2'
make_agent kiro 'echo "must not run" >&2; exit 2'
run_fallback \
    --skip codex \
    --skip claude \
    --skip kiro \
    --prior-error "codex: Midway session expired" \
    --prior-error "codex: result validation failed" \
    >/dev/null 2>"$tmp/error"
[ "$?" -eq 1 ] || exit 1
rg -q "Test generation failed: caller: codex: result validation failed" "$tmp/logs"
! rg -q "Midway session expired" "$tmp/logs" || exit 1

# A text task gets the next agent after an empty answer with exit status 0.
: > "$tmp/calls"
make_agent codex 'echo "this conversation cannot be continued" >&2; exit 0'
make_agent claude 'printf "  \n"; exit 0'
make_agent kiro 'echo "generated"; exit 0'
selected=$(run_fallback --mode text)
[ "$selected" = kiro ] || { echo "expected kiro after empty answers, got $selected" >&2; exit 1; }
[ "$(tr '\n' ' ' < "$tmp/calls")" = "codex claude kiro " ] || exit 1
[ "$(cut -f1 "$tmp/output/agent-fallback-errors.tsv" | tr '\n' ' ')" = "codex claude " ] || exit 1
rg -q "returned an empty answer" "$tmp/output/agent-fallback-errors.tsv" || exit 1

: > "$tmp/calls"
make_agent kiro 'exit 0'
run_fallback --mode text >/dev/null 2>"$tmp/error"
[ "$?" -eq 1 ] || { echo "empty answers from all agents must fail" >&2; exit 1; }
rg -q "kiro: returned an empty answer" "$tmp/logs" || exit 1

# A full task writes its result in files. The caller examines them.
: > "$tmp/calls"
make_agent codex 'exit 0'
selected=$(run_fallback)
[ "$selected" = codex ] || { echo "a full task must keep Codex, got $selected" >&2; exit 1; }
[ "$(cat "$tmp/calls")" = codex ] || exit 1

: > "$tmp/calls"
make_agent codex 'sleep 30'
make_agent claude 'echo "{\"code\":\"conversation_blocked\"}" >&2; exit 1'
make_agent kiro 'echo "generated"; exit 0'
selected=$(run_fallback --timeout 1)
[ "$selected" = kiro ] || { echo "expected kiro after a timeout and a block, got $selected" >&2; exit 1; }
[ "$(tr '\n' ' ' < "$tmp/calls")" = "codex claude kiro " ] || exit 1
rg -q "conversation_blocked" "$tmp/output/agent-fallback-errors.tsv" || exit 1

report_error "request 123456 failed" >/dev/null 2>&1
[ "$?" -eq 1 ] || exit 1
rg -q "request 123456 failed" "$tmp/logs"

echo "agent-fallback tests passed"
