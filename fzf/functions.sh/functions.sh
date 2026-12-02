# shellcheck shell=bash disable=SC2016,SC2296,SC2298
# JJ / GIT heart FZF
# ------------------
# _j*     — jj implementations
# _git_*  — git implementations
_fzf_functions_sh="${${(%):-%x}:a}"
# _g*     — dispatchers: jj-first, git-fallback
# Test: zsh test_toggle_query.sh (run after any change)

is_in_git_repo() {
  git rev-parse HEAD > /dev/null 2>&1
}

is_in_jj_repo() {
  _jj_pin_operation
}

fzf_down() {
  # Custom pickers use the full terminal outside zellij. Inside zellij, the
  # wrapper still provides its own floating-pane viewport.
  # ctrl-/ preview-layout cycle and the --reverse-aware vertical position
  # (top vs bottom) both live in fzf-zellij — see the binding logic there.
  # FZF_DEFAULT_OPTS provides the down,50% default for the --reverse case
  # (the most common one: ctrl-e/ctrl-t built-in widgets, fzf-tab, and most
  # of our log dispatchers); fzf-zellij flips that to up,50% when --reverse
  # is absent so prompt and preview always anchor opposite ends of the
  # screen.
  "${_fzf_functions_sh%/functions.sh/functions.sh}/fzf-zellij" -- \
    --no-height --border --no-mouse "$@"
}

# --- helpers (git) ---

_gf_remove_status() {
    cut -c4-
}
_gf_remove_original_name() {
    sed "s/.* -> //"
}
_gf_remove_quote() {
    sed 's/^"\(.*\)"$/\1/'
}
_gf_show_diff() {
    DFT_COLOR=always DFT_DISPLAY=inline git diff --color=always --cached HEAD "$@"
    DFT_COLOR=always DFT_DISPLAY=inline git diff --color=always "$@"
}
_gf_get_file() {
    _gf_remove_status | _gf_remove_original_name | _gf_remove_quote
}

_git_log_fzf() {
  fzf_down --ansi --no-sort --reverse --multi --bind 'ctrl-s:toggle-sort' \
    --header 'Press CTRL-S to toggle sort' \
    --preview 'grep -o "[a-f0-9]\{7,\}" <<< {} | head -1 | xargs git show --abbrev-commit --decorate --remerge-diff --patch-with-stat --color=always' |
  grep -o "[a-f0-9]\{7,\}" |
  head -1
}

# --- helpers (jj) ---

# Snapshot once and return the exact resulting operation. Every picker keeps
# this value locally exported so fzf preview shells and become targets inherit
# the same repository view.
_jj_snapshot_operation() {
  jj --quiet operation log --no-graph --limit 1 --color=never \
    -T 'self.id() ++ "\n"' 2>/dev/null
}

_jj_pin_operation() {
  [[ -n "${JJ_FZF_OPERATION:-}" ]] ||
    JJ_FZF_OPERATION=$(_jj_snapshot_operation)
  [[ -n "$JJ_FZF_OPERATION" ]]
}

# shellcheck disable=SC2120
# Extract the jj change ID from an fzf line. The oneline templates put the id
# in the 2nd TAB field (see fzf_oneline in jj config.toml), so cut -f2 — robust
# against the graph area's variable leading spaces and ANSI colour, unlike the
# old "first lowercase word after the graph" regex which mis-fired on file
# lines and space-containing graph columns (merges/elisions).
# `-s` (--only-delimited) is CRUCIAL: graph-only rows (merge/elision connectors
# like "│ │" or "~") have NO tab, and without -s `cut -f2` would echo the whole
# row, so the preview would run `jj -r "│ │"` → "Failed to parse revset". With
# -s those rows yield an empty id and the preview's `[ -z "$id" ] && exit 0`
# guard suppresses it.
_jj_extract_id='cut -s -f2 <<< {} | sed "s/\x1b\[[0-9;]*m//g"'
# 3rd TAB field is the file path on `jj log -s` file lines, empty on commit
# lines. Used by the preview to diff just that file. -s for the same reason.
_jj_extract_path='cut -s -f3 <<< {} | sed "s/\x1b\[[0-9;]*m//g"'

# fzf wrapper for jj log views. Extraction is delegated to fzf's own
# --accept-nth: each caller passes the field index of the ID (e.g. =2 for
# change-id which sits after the graph char). This keeps the chosen ID inside
# fzf, so when `become` swaps fzf for another leaf, no outer pipe-tail can
# mangle the swapped leaf's output (the original bug behind the y-pair
# toggle: `_jyy → become(_jy)` would print "minutes" because op-log lines
# went through the change-id letter regex).
# Preview command for the jj log views. Reads the hidden tab fields of the
# focused line ({2}=change id, {3}=path) and branches three ways:
#   • files view OFF (prompt is "log> "): one `jj show` whose template adds
#     diff.summary() between the commit details and the normal full patch.
#   • files view ON ("log+files> "), commit line (no path) → header + desc only
#     (builtin_log_detailed via `jj log`), NO file list — the file names are
#     already in the fzf list, so repeating them in the preview is noise.
#   • files view ON, file line (path set) → header + desc, then ONLY that
#     file's diff.
# $FZF_PROMPT is set by fzf for child processes; the ctrl-s toggle flips it
# between "log> " and "log+files> " (see _jh/_jhh).
# The picker has already snapshotted and exported JJ_FZF_OPERATION. Preview,
# focus lookup, and reload commands stay on that exact operation.
# Do not name a variable "path": fzf runs this in $SHELL, and zsh ties "path"
# to PATH.
_jj_log_preview="\
id=\$($_jj_extract_id); file=\$($_jj_extract_path);
[ -z \"\$id\" ] && exit 0;
if [ -n \"\$file\" ]; then
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"\$JJ_FZF_OPERATION\" --quiet log --no-graph --color=always -r \"\$id\" -T builtin_log_detailed;
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"\$JJ_FZF_OPERATION\" --quiet diff --color=always -r \"\$id\" -- \"\$file\";
elif [[ \$FZF_PROMPT == log+files* ]]; then
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"\$JJ_FZF_OPERATION\" --quiet log --no-graph --color=always -r \"\$id\" -T builtin_log_detailed;
else
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"\$JJ_FZF_OPERATION\" --quiet show --color=always \"\$id\" \
    -T 'builtin_log_detailed ++ diff.summary() ++ \"\\n\"';
fi"

_jj_log_fzf() {
  # --delimiter/--with-nth=1: show & search only field 1 (the visible graph +
  # commit/file text); fields 2 (change id) and 3 (path) are hidden data the
  # extractors and preview read (see _jj_log_preview).
  fzf_down --ansi --no-sort --reverse --multi --delimiter='\t' --with-nth=1 "$@" \
    --preview "$_jj_log_preview"
}

_dim_jj_op_ids() {
  # Replace blue operation IDs (ansi 38;5;4) with dim gray, and fully reset after
  sed "s/\x1b\[38;5;4m\([0-9a-f]*\)\x1b\[39m/\x1b[2;90m\1\x1b[0m/g"
}

# --- files ---

_jf() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet diff --name-only 2>/dev/null |
    fzf_down -m \
      --preview 'JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet diff --color=always -- {}'
}

_git_f() {
# shellcheck disable=SC2016,SC2154
  git -c color.status=always status --ignore-submodules="${_git_status_ignore_submodules}" --short |
    fzf_down -m --ansi --nth 2..,.. \
      --preview-window=right,70% \
      --preview "$(functions _gf_remove_status _gf_remove_original_name _gf_remove_quote _gf_show_diff _gf_get_file)"'
        file=$(_gf_get_file <<< {})
        if [[ "$(_gf_show_diff --no-ext-diff "$file")" ]]; then _gf_show_diff "$file"
        else; bat "$file" 2>/dev/null || cat "$file" 2>/dev/null || ls -l --color=always "$file" ; fi' |
    _gf_get_file
}

_gf() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jf; elif is_in_git_repo; then _git_f; fi }

# --- file browser (ctrl-f toggle between tracked and all files) ---

_file_browse() {
  local preview='bat --style=numbers --color=always -- {} 2>/dev/null || cat {}'
  local -x JJ_FZF_OPERATION=
  if is_in_jj_repo; then
    JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" file list 2>/dev/null |
      fzf_down -m --prompt 'tracked> ' \
        --header '☐ all files (ctrl-f)' \
        --preview "$preview" \
        --bind 'ctrl-f:transform:[[ $FZF_PROMPT == tracked* ]] &&
          echo "change-prompt(all> )+change-header(☑ all files (ctrl-f))+reload(fd --type f --hidden --no-ignore)" ||
          echo "change-prompt(tracked> )+change-header(☐ all files (ctrl-f))+reload(JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"$JJ_FZF_OPERATION\" file list)"'
  elif is_in_git_repo; then
    git ls-files 2>/dev/null |
      fzf_down -m --prompt 'tracked> ' \
        --header '☐ all files (ctrl-f)' \
        --preview "$preview" \
        --bind 'ctrl-f:transform:[[ $FZF_PROMPT == tracked* ]] &&
          echo "change-prompt(all> )+change-header(☑ all files (ctrl-f))+reload(fd --type f --hidden --no-ignore)" ||
          echo "change-prompt(tracked> )+change-header(☐ all files (ctrl-f))+reload(git ls-files)"'
  else
    fd --type f --hidden --no-ignore 2>/dev/null |
      fzf_down -m --prompt 'all> ' --preview "$preview"
  fi
}

# --- bookmarks / branches ---

_jb() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local pos_bind=()
  [[ -n "${1:-}" ]] && pos_bind=(--bind "result:pos($(($1+1)))+unbind(result)")
  # Preview uses unique_boundary() revset alias (see jj config.toml)
  # Preprocessing: indented lines ("  @hj ...") are remote tracking info;
  # prefix them with the parent bookmark name so they become "nix@hj ..."
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet bookmark list --color=always 2>/dev/null |
    awk '{if(/^ /){gsub(/^ +/,""); $1=parent $1} else {parent=$1; gsub(/:$/,"",parent); gsub(/\033\[[0-9;]*m/,"",parent)} print}' |
    fzf_down --ansi --multi --delimiter=':?[[:space:]]+|:$' --accept-nth=1 --preview-window right:70% \
      --header '☐ workspaces (ctrl-b) · ☐ remotes (ctrl-r)' \
      "${pos_bind[@]}" ${2:+--query="$2"} \
      --bind "ctrl-b:become(zsh -c 'source \"\$0\"; _jbb \"\$@\"' ${(q)_fzf_functions_sh} {n} {q})" \
      --bind "ctrl-r:become(zsh -c 'source \"\$0\"; _jbr \"\$@\"' ${(q)_fzf_functions_sh} {n} {q})" \
      --preview 'name={1}; JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -r "unique_boundary($name, bookmarks() | remote_bookmarks())"'
}

# _jb with --all-remotes: every tracked + untracked remote bookmark, even
# those whose target matches local. Toggled from _jb via ctrl-r (become).
_jbr() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local pos_bind=()
  [[ -n "${1:-}" ]] && pos_bind=(--bind "result:pos($(($1+1)))+unbind(result)")
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet bookmark list --all-remotes --color=always 2>/dev/null |
    awk '{if(/^ /){gsub(/^ +/,""); $1=parent $1} else {parent=$1; gsub(/:$/,"",parent); gsub(/\033\[[0-9;]*m/,"",parent)} print}' |
    fzf_down --ansi --multi --delimiter=':?[[:space:]]+|:$' --accept-nth=1 --preview-window right:70% \
      --header '☐ workspaces (ctrl-b) · ☑ remotes (ctrl-r)' \
      "${pos_bind[@]}" ${2:+--query="$2"} \
      --bind "ctrl-b:become(zsh -c 'source \"\$0\"; _jbb \"\$@\"' ${(q)_fzf_functions_sh} {n} {q})" \
      --bind "ctrl-r:become(zsh -c 'source \"\$0\"; _jb \"\$@\"' ${(q)_fzf_functions_sh} {n} {q})" \
      --preview 'name={1}; JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -r "unique_boundary($name, bookmarks() | remote_bookmarks())"'
}

_git_b() {
# shellcheck disable=SC2016
  git branch -a --color=always | grep -v '/HEAD\s' | sort |
  fzf_down --ansi --multi --tac --preview-window right:70% \
    --preview 'git log --oneline --graph --date=short --color=always --pretty="format:%C(auto)%ad %h%d %s" $(sed s/^..// <<< {} | cut -d" " -f1)' |
  sed 's/^..//' | cut -d' ' -f1 |
  sed 's#^remotes/##'
}

_gb() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jb; elif is_in_git_repo; then _git_b; fi }

# --- workspaces / worktrees ---

_jbb() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local display_template pos_bind=()
  [[ -n "${1:-}" ]] && pos_bind=(--bind "result:pos($(($1+1)))+unbind(result)")
  display_template=$(JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet config get templates.workspace_list) || return
  # Use the raw workspace name for selection. jj quotes the symbol in the display.
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet workspace list --color=always \
    -T 'target.commit_id() ++ "\t" ++ name.substr(0) ++ "\t" ++ ('"$display_template"')' 2>/dev/null |
    fzf_down --ansi --multi --delimiter='\t' --with-nth=3.. --accept-nth=2 --preview-window right:70% \
      --header '☑ workspaces (ctrl-b)' \
      "${pos_bind[@]}" ${2:+--query="$2"} \
      --bind "ctrl-b:become(zsh -c 'source \"\$0\"; _jb \"\$@\"' ${(q)_fzf_functions_sh} {n} {q})" \
      --preview 'JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -r ::{1}'
}

_git_bb() {
# shellcheck disable=SC2016
  git worktree list |
    fzf_down --ansi --multi --tac --preview-window right:70% \
        --preview 'git -C $(awk "{print \$1}" <<< {}) diff --stat --color=always
          git log --date=short --format="%C(green)%C(bold)%ad %C(auto)%d %s (%an)" --color=always "$(awk "{print \$2}" <<< {})" "^$(git merge-base "$(awk "{print \$2}" <<< {})" "origin/HEAD")^@"' |
    cut -d' ' -f1
}

_gbb() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jbb; elif is_in_git_repo; then _git_bb; fi }

# --- tags ---

_jt() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  # Preview uses unique_boundary() revset alias (see jj config.toml)
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet tag list --color=always 2>/dev/null |
    fzf_down --ansi --multi --preview-window right:70% \
      --preview 'name=$(awk "{gsub(/:$/,\"\",\$1); gsub(/\033\[[0-9;]*m/,\"\",\$1); print \$1}" <<< {})
        JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -r "unique_boundary($name, tags())"' |
    awk '{gsub(/:$/,"",$1); print $1}'
}

_git_t() {
  git tag --sort -version:refname |
  fzf_down --multi --preview-window right:70% \
    --preview 'git show --abbrev-commit --decorate --remerge-diff --patch-with-stat --color=always {}'
}

_gt() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jt; elif is_in_git_repo; then _git_t; fi }

# --- log upstream ---

# Extract jj change ID from an fzf line: 2nd TAB field (see _jj_extract_id and
# fzf_oneline in jj config.toml). Robust against graph spaces / ANSI / file lines.
# `-s` so graph-only connector rows (no tab) yield empty, not the whole row.
_jj_change_id='cut -s -f2 <<< {} | sed "s/\x1b\[[0-9;]*m//g"'

# Find line number of a change ID in jj log output (head -500 for SIGPIPE early exit)
_jj_find_pos() { JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log -T "${3:-fzf_oneline}" ${2:+-r "$2"} 2>/dev/null | head -500 | grep -n -m1 "$1" | cut -d: -f1; }

# TAB field index (with --delimiter='\t') of the change ID. The oneline
# templates emit "<display>\t<change-id>\t<path>\t<commit-id>", so the change id
# is tab field 2 on both commit and `jj log -s` file lines. fzf's --accept-nth=2
# extracts it directly — no pipe-tail extractor — so the `become` toggle can't
# mangle the swapped leaf's output, and the variable-width graph area
# (merge/elision spaces) no longer shifts the field as it did with whitespace
# splitting. This is the default Enter behaviour of _jh/_jhh.
_jj_change_field=2

# fzf placeholder for the git COMMIT id (tab field 4, `commit_id.shortest(7)` →
# min 7-char unique hex prefix; see fzf_oneline in jj config.toml). ctrl-x in _jh/_jhh yanks this
# instead of the change id, for the times you need the underlying git hash
# (e.g. pasting into a non-jj tool). `{+4}` (not {4}) so multi-select yields one
# commit id per selected row; --ansi strips the field's colour, like Enter does.
# Consumed via _jj_commit_revset (become) so the hash flows straight to the
# zsh widget's stdout, the same exit path as the ctrl-h toggle's become.
_jj_commit_field='{+4}'

# Enter (change ids) and ctrl-x (commit ids) in the change-log pickers. A selection of
# consecutive rows gives one range: "<oldest>::<newest>" for jj, and "<parent of oldest>:<newest>"
# for the cr CLI. Other selections give one id on each line.
# The awk program is in a file for the same reason as _jj_align_files.
_jj_revset_awk_file="${_fzf_functions_sh%/functions.sh}/jj-selection-revset.awk"
_jj_enter_revset="enter:become(printf '%s\n' {+n} -- {+2} | awk -f $_jj_revset_awk_file)"
_jj_commit_revset="ctrl-x:become(printf '%s\n' {+n} -- $_jj_commit_field | awk -v cr_range=1 -f $_jj_revset_awk_file)"

# Print the fzf action for ctrl-d: open CodeDiff from the parent of the oldest selected
# commit to the newest selected commit. This is the same range rule as the Enter action
# of the Neovim JJ revision picker (lua/jj-diff-picker.lua).
# Print a change-header action with the error if the selection is not one ancestry range.
_jj_codediff_action() {
  local ids=() id
  for id in "$@"; do [[ -n "$id" ]] && ids+=("$id"); done
  (( ${#ids} )) || { echo "change-header(⚠ select at least one revision)"; return; }
  local rs="${(j: | :)ids}" roots heads parents
  _jj_codediff_ids() {
    JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --no-graph \
      -r "$1" -T 'commit_id ++ "\n"' 2>/dev/null
  }
  roots=("${(@f)$(_jj_codediff_ids "roots($rs)")}")
  heads=("${(@f)$(_jj_codediff_ids "heads($rs)")}")
  if (( ${#roots} != 1 || ${#heads} != 1 )) || [[ -z $roots[1] ]]; then
    echo "change-header(⚠ selected revisions do not form one ancestry range)"; return
  fi
  parents=("${(@f)$(_jj_codediff_ids "parents($roots[1])")}")
  if (( ${#parents} != 1 )) || [[ -z $parents[1] ]]; then
    echo "change-header(⚠ the oldest selected revision must have exactly one parent)"; return
  fi
  echo "execute(nvim -c 'CodeDiff $parents[1] $heads[1]')"
}
# Pass the ids as positional arguments. fzf quotes each {+4} value, and that quoting
# breaks when the value is inside the single-quoted zsh -c script.
_jj_codediff_bind="ctrl-d:transform(zsh -c 'source $_fzf_functions_sh; _jj_codediff_action \"\$@\"' _ $_jj_commit_field)"

# Command that fixes `jj log -s` file-line alignment, piped after the file-view
# `jj log` in _jj_log_reload. The gawk program lives in jj-align-files.awk (next
# to this file) — NOT inline — because the reload command crosses several shell
# hops (fzf transform → echo → fzf → sh -c) and an inline program's $1/$3 would
# be eaten by those shells, corrupting the script. A bare file path has no `$`
# to expand, so it survives intact. See that file for what the filter does.
_jj_align_files="gawk -f ${_fzf_functions_sh%/functions.sh}/jj-align-files.awk"

# Build the `jj log` reload command for a given template + revset. ctrl-s
# toggles the file view by swapping the template between `fzf_oneline` and
# `fzf_oneline ++ fzf_files_suffix` (`jj log -s`-style: one file per line). Each
# file line carries the change id/path in hidden tab fields (see fzf_files_suffix
# in jj config.toml) so --accept-nth=2 and the preview resolve the right commit
# and file when Enter is pressed on a file line. Output is piped through
# _jj_align_files to fix the first-line indent. Toggle state is held in the fzf
# prompt ("log> " vs "log+files> "), the same prompt-as-state pattern as
# _file_browse; ctrl-o reads it back so an insert keeps the current view.
_jj_log_reload() { printf "reload(JJ_SERIALIZED_READ_ONLY=1 jj --at-operation \"\$JJ_FZF_OPERATION\" --quiet log --color=always -T '%s' -r '%s' 2>/dev/null | %s)" "$1" "$2" "$_jj_align_files"; }

# shellcheck disable=SC2120
_jh() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  # rv = whatever `[revsets].log` resolves to IN THIS REPO, so `_jh` shows
  # exactly what a bare `jj log` shows. Read it dynamically (not hardcoded to
  # `log()`) because a repo can override revsets.log in its own .jj config —
  # e.g. IgnitionX redefines it, and a hardcoded alias diverged badly there.
  # Fall back to `log()` if the lookup fails (e.g. very old jj).
  local pos_bind=() rv
  rv=$(JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" config get revsets.log 2>/dev/null) || rv='log()'
  [[ -z "$rv" ]] && rv='log()'
  if [[ -n "${1:-}" ]]; then
    local pos; pos=$(_jj_find_pos "$1" "$rv")
    [[ -n "$pos" ]] && pos_bind=(--bind "result:pos($pos)+unbind(result)")
  fi
  local rl_plain rl_files
  rl_plain=$(_jj_log_reload 'fzf_oneline' "$rv")
  rl_files=$(_jj_log_reload 'fzf_oneline ++ fzf_files_suffix' "$rv")
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -T 'fzf_oneline' -r "$rv" 2>/dev/null | _jj_log_fzf \
    --prompt 'log> ' \
    --header '☐ full log (ctrl-h) files (ctrl-s) insert after (ctrl-o) commit-id (ctrl-x) codediff (ctrl-d)' \
    --accept-nth=$_jj_change_field --bind "$_jj_enter_revset" \
    "${pos_bind[@]}" ${2:+--query "$2"} \
    --bind 'ctrl-o:transform:id=$('"$_jj_change_id"'); if err=$(jj new --no-edit --after "$id" 2>&1); then [[ $FZF_PROMPT == log+files* ]] && echo "'"$rl_files"'" || echo "'"$rl_plain"'"; else echo "change-header(⚠ $err)"; fi' \
    --bind 'ctrl-s:transform:[[ $FZF_PROMPT == log+files* ]] && echo "change-prompt(log> )+'"$rl_plain"'" || echo "change-prompt(log+files> )+'"$rl_files"'"' \
    --bind "$_jj_commit_revset" --bind "$_jj_codediff_bind" \
    --bind "ctrl-h:become(FZF_ID=\$($_jj_change_id) zsh -c 'source $_fzf_functions_sh; _jhh \"\$FZF_ID\" {q}')"
}

_git_h() {
  git rev-parse "@{u}" || { echo "No upstream"; return; }
  all_parents_of_merge_base="$(git merge-base HEAD "@{u}")^@"
  # %ad (author date) not %cd (committer date): match the jj side, which shows
  # the author/creation timestamp via the commit_timestamp template override.
  git log --date=short --format="%C(green)%C(bold)%ad %C(auto)%h%d %s (%an)" --graph --color=always HEAD "@{u}" "^${all_parents_of_merge_base}"|
  _git_log_fzf
}

_jj_has_sync_remote_bookmark() {
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" \
    config get sync.remote-bookmark >/dev/null 2>&1
}

_gh() {
  local -x JJ_FZF_OPERATION=
  if is_in_jj_repo; then
    if _jj_has_sync_remote_bookmark; then _jhh; else _jh; fi
  elif is_in_git_repo; then
    _git_h
  fi
}

# --- log all ---

_jyy() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local pos_bind=()
  [[ -n "${1:-}" ]] && pos_bind=(--bind "result:pos($(($1+1)))+unbind(result)")
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -T 'fzf_oneline_author' -r 'all()' 2>/dev/null | _jj_log_fzf \
    --header '☐ op log (ctrl-y)' \
    --accept-nth=$_jj_change_field --bind "$_jj_enter_revset" \
    "${pos_bind[@]}" ${2:+--query "$2"} \
    --bind "ctrl-y:become(zsh -c 'source $_fzf_functions_sh; _jy {n} {q}')"
}

_git_yy() {
  git log --date=short --format="%C(green)%C(bold)%ad %C(auto)%h%d %s (%an)" --graph --color=always --all |
  _git_log_fzf
}

_gyy() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jyy; elif is_in_git_repo; then _git_yy; fi }

# --- log ---

# shellcheck disable=SC2120
_jhh() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local pos_bind=() rv='::workspace_view()'
  if [[ -n "${1:-}" ]]; then
    local pos; pos=$(_jj_find_pos "$1" "$rv" 'fzf_oneline_author')
    [[ -n "$pos" ]] && pos_bind=(--bind "result:pos($pos)+unbind(result)")
  fi
  local rl_plain rl_files
  rl_plain=$(_jj_log_reload 'fzf_oneline_author' "$rv")
  rl_files=$(_jj_log_reload 'fzf_oneline_author ++ fzf_files_suffix' "$rv")
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -T 'fzf_oneline_author' -r "$rv" 2>/dev/null | _jj_log_fzf \
    --prompt 'log> ' \
    --header '☑ full log (ctrl-h) files (ctrl-s) insert after (ctrl-o) commit-id (ctrl-x) codediff (ctrl-d)' \
    --accept-nth=$_jj_change_field --bind "$_jj_enter_revset" \
    "${pos_bind[@]}" ${2:+--query "$2"} \
    --bind 'ctrl-o:transform:id=$('"$_jj_change_id"'); if err=$(jj new --no-edit --after "$id" 2>&1); then [[ $FZF_PROMPT == log+files* ]] && echo "'"$rl_files"'" || echo "'"$rl_plain"'"; else echo "change-header(⚠ $err)"; fi' \
    --bind 'ctrl-s:transform:[[ $FZF_PROMPT == log+files* ]] && echo "change-prompt(log> )+'"$rl_plain"'" || echo "change-prompt(log+files> )+'"$rl_files"'"' \
    --bind "$_jj_commit_revset" --bind "$_jj_codediff_bind" \
    --bind "ctrl-h:become(FZF_ID=\$($_jj_change_id) zsh -c 'source $_fzf_functions_sh; _jh \"\$FZF_ID\" {q}')"
}

_git_hh() {
  git log --date=short --format="%C(green)%C(bold)%ad %C(auto)%h%d %s (%an)" --graph --color=always |
  _git_log_fzf
}

_ghh() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jhh; elif is_in_git_repo; then _git_hh; fi }

# --- reflog / operation log ---

# Op log lines have the hex op ID as the LAST field (template self.id().short()
# is appended last). --accept-nth=-1 picks it. Same rationale as _jh/_jhh
# above: extraction lives inside fzf, so the ctrl-y toggle (become-swap to
# _jyy and back) cannot mangle either leaf's output.
_jy() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  local pos_bind=()
  [[ -n "${1:-}" ]] && pos_bind=(--bind "result:pos($(($1+1)))+unbind(result)")
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet operation log --no-graph --color=always -T 'self.time().start().ago() ++ " " ++ self.tags().first_line().remove_prefix("args: ") ++ " " ++ self.id().short() ++ "\n"' 2>/dev/null |
    _dim_jj_op_ids |
    fzf_down --ansi --no-sort --reverse --multi \
      --accept-nth=-1 \
      --header '☑ op log (ctrl-y)' \
      "${pos_bind[@]}" ${2:+--query "$2"} \
      --bind "ctrl-y:become(zsh -c 'source $_fzf_functions_sh; _jyy {n} {q}')" \
      --preview 'grep -o "[0-9a-f]\{12,\}" <<< {} | tail -1 | xargs -I% env JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet operation show --color=always %'
}

_git_y() {
  git reflog --date=relative --color=always |
  _git_log_fzf
}

_gy() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jy; elif is_in_git_repo; then _git_y; fi }

# --- remotes ---

_jr() {
  local -x JJ_FZF_OPERATION=${JJ_FZF_OPERATION:-}
  _jj_pin_operation || return
  JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet git remote list 2>/dev/null |
    fzf_down --tac \
      --preview 'JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION" --quiet log --color=always -r "remote_bookmarks(remote=\"$(awk "{print \$1}" <<< {})\")"' |
    awk '{print $1}'
}

_git_r() {
  git remote -v | awk '{print $1 "\t" $2}' | uniq |
  fzf_down --tac \
    --preview 'git log --oneline --graph --date=short --pretty="format:%C(auto)%ad %h%d %s" {1}' |
  cut -d$'\t' -f1
}

_gr() { local -x JJ_FZF_OPERATION=; if is_in_jj_repo; then _jr; elif is_in_git_repo; then _git_r; fi }

# --- stash (git only) ---

_gs() {
  if is_in_git_repo; then
  git stash list | fzf_down --reverse -d: \
    --preview-window=right,70% \
    --preview 'DFT_COLOR=always DFT_DISPLAY=inline git show --abbrev-commit --decorate --remerge-diff --patch-with-stat --color=always {1} --ext-diff' |
  cut -d: -f1
  fi
}
