# shellcheck shell=bash
# --at-op ignores the working copy. jj reports the detached operation ID on stderr.
jj_detached_operation() {
    local parent=$1 output id
    shift
    output=$(LC_ALL=C jj --color=never --config ui.quiet=false --at-op "$parent" --no-integrate-operation "$@" 2>&1) || return 1
    id=${output##*'Operation left uncommitted because --no-integrate-operation was requested: '}
    [[ $id != "$output" && $id =~ ^[0-9a-f]+$ ]] || return 1
    printf '%s\n' "$id"
}
