#!/usr/bin/env zsh
set -eu

if [[ ${1:-} == --pick ]]; then
  source "${0:A:h}/functions.sh"
  fzf_down() {
    local preview=${argv[${argv[(I)--preview]}+1]}
    command fzf "$@" --sync --bind "result:execute-silent($preview > \"\$fixture/preview\" 2>&1)+accept"
  }
  "$view" "" "$query" > "$fixture/selected"
  exit
fi

export fixture=$(mktemp -d) picker_test=${0:A}
trap 'rm -rf -- "$fixture"' EXIT
export SHELL=$(command -v zsh) TERM=xterm-256color FZF_DEFAULT_OPTS=
jj git init --quiet "$fixture/repo"
cd "$fixture/repo"
jj describe --quiet -m current-workspace-target
jj workspace add --quiet --name 'pro2: review' "$fixture/path with spaces"
jj -R "$fixture/path with spaces" describe --quiet -m linked-workspace-target
jj -R "$fixture/path with spaces" bookmark create --quiet review-tip

check_picker() {
  export view=$1 query=$2
  timeout 10 script -qec 'stty rows 24 cols 100; zsh -f "$picker_test" --pick' /dev/null </dev/null >/dev/null
  if ! rg -Fq -- "$3" "$fixture/preview"; then
    cat "$fixture/preview" >&2
    return 1
  fi
  [[ $(<"$fixture/selected") == "$4" ]]
}

check_picker _jbb 'pro2: review' linked-workspace-target 'pro2: review'
check_picker _jbb default current-workspace-target default
jj config set --repo templates.workspace_list 'concat("custom row ", name, "\n")'
check_picker _jbb 'custom row default' current-workspace-target default
check_picker _jb review-tip linked-workspace-target review-tip
check_picker _jbr review-tip linked-workspace-target review-tip
