# fzf — Context for AI Agent

`~/.dotfiles/fzf/`. Sourced into zsh via `fzf.zsh`.

## fzf.zsh

Env vars, sources `fzf --zsh` dynamically. **Overrides the generated `__fzfcmd`** so the built-in widgets (Ctrl-T file picker / Alt-C cd / Ctrl-R history / Ctrl-E custom cd) launch through `fzf-zellij` when inside a zellij session and `FZF_ZELLIJ` is unset (i.e. not a nested `become` invocation), else plain `fzf`. The branch lives in `__fzfcmd` itself (not buried in fzf-zellij) so the call chain `Ctrl-T → fzf-file-widget → __fzfcmd` stays readable.

`zsh/repo-history/10-fzf.zsh` replaces the generated `fzf-history-widget` after this file defines `__fzf_defaults` and `__fzfcmd`. Global scope reads normal Zsh history, including commands from every repository. Repository scope reads the shared `.jj/repo` metadata history and adapts old absolute workspace roots.

Ctrl-R toggles scope. The widget has no Alt-S sort or Alt-R raw-display bindings; they had no visible effect and were removed. Both scopes retain multiline records, exact deduplication, the initial `LBUFFER` query, history ranking, preview, multi-select, vi-mode bindings, and fzf-zellij routing. Scope reloads use temporary inputs because the zellij child cannot access the parent shell's history array.

`FZF_CTRL_T_COMMAND` / `FZF_ALT_C_COMMAND` emit raw paths (one per line) — earlier versions piped each path through `xargs ls --color=always -d` to render `ls -l`-style rows, which clipped names to invisibility inside the narrow floating-pane list column.

**Previews are single-line** (no `\<newline>` continuations and no multi-line `if/elif/fi`): zsh's outer quoting munges line continuations during the `export` of these strings, and `fzf-zellij` forwards the result into a bash subshell that then chokes on `bash: syntax error near unexpected token '('`. Use `;` and `||` separators on one line. Preview branches at runtime: directory → eza `-1 -F --group-directories-first` (with icons when eza is on PATH, else `ls -1 -F`); file → bat 500 lines (else `cat`, else `file`). Names-first so the narrow pane doesn't dedicate half its width to perm/size/date columns.

`FZF_DEFAULT_OPTS` includes `change-preview-window(down,50%|hidden|)` as the default ctrl-/ binding (covers `--reverse` widgets — see fzf-zellij below for the layout-aware override).

After sourcing, binds Ctrl-E to `fzf-cd-widget`.

Test harnesses: `fzf/test_fzf_widgets.sh` verifies `__fzfcmd` routing and fallback execution. `zsh/repo-history/test_repo_history.sh` verifies the replacement history widget, scope action, multiline selection, and current-workspace adaptation.

## fzf-zellij

Drop-in `fzf-tmux` equivalent for zellij; runs fzf in a floating pane with FIFO stdin streaming and temp-file output.

**Adaptive default size**: ≥200 cols → 80%×85% (wide screens leave visible side context); else → 98%×92% (narrow laptops near-fullscreen since a thin margin would just waste columns). `-w`/`-h`/`-p` flags still override the defaults verbatim.

`FZF_ZELLIJ=1` env var prevents nested floating panes on `become` toggles and strips `--height`/`--min-height`. `zellij run` stdout is suppressed (otherwise prints pane name `terminal_##`); output post-processed to strip `\r` and residual `terminal_*` lines. `FZF_ZELLIJ_OUTPUT` exported for `become` targets via `_fzf_become` wrapper. Falls back to plain fzf outside zellij.

**Env propagation into the floating pane** is an explicit allowlist (`TERM`, `PATH`, `FZF_ZELLIJ`, `FZF_DEFAULT_OPTS`, `FZF_DEFAULT_COMMAND`, `BAT_THEME`, `JJ_FZF_OPERATION`). `FZF_DEFAULT_COMMAND` is load-bearing: built-in widgets (`fzf-cd-widget` / `fzf-file-widget`) set it from `FZF_ALT_C_COMMAND` / `FZF_CTRL_T_COMMAND` before invoking `__fzfcmd`; dropping it makes fzf fall back to its `--walker` and list cwd subdirectories. `JJ_FZF_OPERATION` keeps jj previews on the operation captured before the floating pane opened.

**`ctrl-/` vertical-position injection**: scans args + `FZF_DEFAULT_OPTS` env var (whitespace-normalised) for `--reverse` / `--layout=reverse` / `--layout=reverse-list`. When none found, appends a later `--bind ctrl-/:change-preview-window(up,50%|hidden|)` so non-reversed widgets put the vertical preview at the top (last `--bind` wins, overriding the `down,50%` default in `FZF_DEFAULT_OPTS`). Detection runs before the plain-fzf early-return so `FZF_ZELLIJ=1` (nested-via-`become`) and non-zellij fallback paths get the same behaviour.

**Vertical-position rule**: prompt and preview anchor opposite ends with the list in between (visual flow: prompt → list → preview). `--reverse` (prompt at top) → vertical preview at bottom (`down,50%`); default layout (prompt at bottom) → vertical preview at top (`up,50%`). `--tac` (input-order reversal) does NOT trigger the override. fzf-tab bypasses `fzf-zellij` entirely so it relies on the FZF_DEFAULT_OPTS default — correct because fzf-tab uses `--reverse` and wants `down,50%` anyway.

Test harness: `fzf/test_fzf_zellij.sh` (run with `bash fzf/test_fzf_zellij.sh` inside a zellij session).

## functions.sh/

- **`functions.sh`** — jj-first / git-fallback functions. `fzf_down()` passes `--no-height`, so all custom pickers fill the terminal outside zellij regardless of whether the shell is in a zmx session; zellij still supplies its own adaptive floating-pane viewport. Each `_g*` dispatcher delegates to `_j*` (jj) or `_git_*` (git). For jj repos, `_gh` starts the wider `_jhh` view directly when the effective `sync.remote-bookmark` config key exists; otherwise it starts `_jh`. The probe reuses the picker's pinned operation. `_jb`/`_jt` previews use `unique_boundary()` revset (see `jj.configsymlink/AGENTS.md`). `_jb` parses `jj bookmark list` output directly (indented remote-tracking lines like `  @hj …` get re-prefixed with the parent bookmark via awk so the row says `nix@hj …`). Toggles via `become`: `_jh`↔`_jhh` (ctrl-h), `_jb`↔`_jbb` (workspaces, ctrl-b), `_jb`↔`_jbr` (remote bookmarks via `--all-remotes`, ctrl-r; header checkbox `☐/☑ remotes` shows the state), `_jy`↔`_jyy` (op log, ctrl-y). `_jh` reads `jj config get revsets.log` at runtime for its revset, so it shows exactly what a bare `jj log` shows in that repo — including repos that override `[revsets].log` in their own config (hardcoding `log()` diverged in such repos); `_jhh` widens to `::workspace_view()` for the full ancestry. See `jj.configsymlink/AGENTS.md`. ctrl-o inserts empty revision after selected (`jj new --no-edit --after`), uses `transform:` colon form for error display. fzf query preserved across toggles via `{q}`→`--query`. **ctrl-s** (in `_jh`/`_jhh`) toggles a `jj log -s`-style file view by `reload`ing with the `fzf_files_suffix` template appended (`_jj_log_reload` builds the command). **ctrl-x** (in `_jh`/`_jhh`) yanks the **git commit id** instead of the change id: `_jj_commit_revset` = `become(printf '%s\n' {+n} -- {+4} | awk -v cr_range=1 -f functions.sh/jj-selection-revset.awk)` reads hidden tab field 4 (`commit_id.shortest(7)`; `--ansi` strips its colour) and writes straight to the widget's stdout — same exit path as the ctrl-h toggle's `become`. It uses the same consecutive-rows filter as Enter (below), but `cr_range=1` makes a consecutive selection print `<parent of oldest>:<newest>` for the `cr` CLI (`cr` takes an exclusive-start `base:tip` commit range). The awk program asks jj (`--at-operation "$JJ_FZF_OPERATION"`) for the oldest row's first parent, as `shortest(7)`. When the oldest row is the root commit (no parent), it prints one commit id per line instead. **ctrl-d** (in `_jh`/`_jhh`) opens Neovim CodeDiff for the selected commits: `_jj_codediff_bind` = `transform(zsh -c '…; _jj_codediff_action "$@"' _ {+4})`. The ids are positional arguments because fzf's per-value quoting breaks inside the single-quoted `zsh -c` script. `_jj_codediff_action` uses the same range rule as the Neovim picker's Enter: base = the sole parent of `roots(selection)`, target = `heads(selection)`. On success it prints `execute(nvim -c 'CodeDiff <base> <target>')`, so the picker resumes after Neovim exits. If the selection is not one ancestry range, or the root has no single parent, it prints `change-header(⚠ …)`. Git repositories (`_git_h`/`_git_hh`) have no ctrl-d binding. **Enter** in `_jh`/`_jhh`/`_jyy` is `_jj_enter_revset`: `become(printf '%s\n' {+n} -- {+2} | awk -f functions.sh/jj-selection-revset.awk)`. If the selected rows have consecutive fzf indices and more than one unique change id, it outputs one `<oldest>::<newest>` revset (`jj log` lists newest first, so the lowest index is the head). Otherwise it outputs each unique change id on its own line, as `--accept-nth=2` did; `--accept-nth=2` stays for other accept paths. The check uses only list indices, not the graph: adjacent rows of sibling branches also become a range (accepted trade-off). Connector rows (empty field 2) count only for index contiguity, and files-view rows carry their commit's change id, so selecting a commit with its file rows still forms a range. The awk program lives in a file for the same shell-hop reason as `jj-align-files.awk`. All log lines carry three **hidden tab fields** (`<display>\t<change-id>\t<path>\t<commit-id>`; see jj `config.toml`): `_jj_log_fzf` runs with `--delimiter='\t' --with-nth=1` so only the visible column shows/searches, `--accept-nth=2` and `_jj_change_id`/`_jj_extract_id` (`cut -s -f2`) read the change id, `_jj_commit_field` (`{+4}`) reads the commit id, and the preview reads the path from field 3 (`_jj_extract_path`, `cut -s -f3`) to diff just that file — commit lines (empty path) instead get `jj show --summary` + full `jj diff`. The tab columns are immune to the graph area's variable spaces, fixing both wrong extraction on file lines and the merge/elision-space bug. The `cut -s` (only-delimited) is essential: graph-only connector rows (`│ │`, `~`) carry no tab, and plain `cut -f2` would echo the whole row → the preview would run `jj -r "│ │"` → "Failed to parse revset"; `-s` makes those rows extract empty so the preview's `[ -z "$id" ] && exit 0` guard suppresses them. File names are coloured like native `jj log -s`; no id is shown on file lines. **Preview** (`_jj_log_preview`) branches three ways on the focused line's hidden fields + `$FZF_PROMPT`: files-view-off commit line → `jj show --summary` (with file list) + full diff; files-view-on commit line → header+desc only (`jj log -T builtin_log_detailed`, **no** file list since the names are already in the fzf list); files-view-on file line → header+desc + only that file's `jj diff -- <path>`.

The workspace picker (`_jbb`) displays the configured `templates.workspace_list`.
Two hidden tab-separated fields carry the workspace’s full target commit ID and raw name.
The preview shows the target’s ancestors at the pinned operation. Enter returns the workspace name.
Each bookmark or workspace view extracts its own selection, including after a Control-B toggle.
Run `zsh fzf/functions.sh/test_workspace_picker.sh` to exercise the previews and selections with real jj and fzf.

**Alignment**: jj's graph indents a commit's first continuation line one space less than the rest,
so `_jj_log_reload` pipes file-view output through `_jj_align_files` = `gawk -f functions.sh/jj-align-files.awk`.
It normalizes only the gap after the complete graph prefix to three spaces on file lines.
Vertical bars, fork/merge junctions, and elision markers retain their original columns.
Matching stops before the file status, so graph characters inside filenames remain unchanged.
Matching only the last `│` broke junctions such as `│ ├─╯` by inserting spaces inside the graph.
A template cannot fix the first-line spacing.
The gawk program MUST live in a file, not inline: the reload command crosses several shell hops
(fzf transform → `echo` → fzf → `sh -c`), and an inline program's `$1`/`$3` get expanded away by those shells,
corrupting it to `NF>=3 && != { = gensub(...) }` → "Command failed".
A bare `-f <path>` has no `$` to eat.
Toggle state lives in the prompt (`log> ` ↔ `log+files> `, the same prompt-as-state trick as `_file_browse`),
which `ctrl-o` reads back so an insert keeps the current view; state does NOT survive the ctrl-h `become` swap
(new process), same as the existing query-only handoff.
Line-number focus uses `result:pos(N+1)+unbind(result)`.
`fzf_down()` deliberately adds **no** `ctrl-/` binding — the layout-aware override lives in `fzf-zellij`
so it can also detect `--reverse` injected via `FZF_DEFAULT_OPTS` env (e.g. by built-in `fzf-cd-widget` / `fzf-file-widget`).

Test: `bash fzf/functions.sh/test_jj_align_files.sh` checks graph-column preservation, file spacing, ANSI colours, hidden fields, and the actual reload pipeline. It also compares graph columns and selection fields against saved jj merge history without a worktree snapshot.

**Path coordinates:** file-producing pickers use paths relative to their launch directory, and `fzf-zellij` preserves that directory with `zellij run --cwd "$PWD"`.
The jj log template follows the same rule by placing `f.path().display()` in both the visible file row and hidden preview field.
This keeps `_gh` and `_ghh` file previews valid below the workspace root without changing the selected change ID.

**Repository-load optimization:** Every jj picker first runs one serialized `jj operation log --limit 1` command.
It performs the workspace snapshot and returns its full operation ID, which is locally exported as `$JJ_FZF_OPERATION` for the picker lifetime.
The initial list producer, read-only follow-up commands, preview shells, and `become` toggle targets use `JJ_SERIALIZED_READ_ONLY=1 jj --at-operation "$JJ_FZF_OPERATION"`.
These commands share the exact repository view even if another process advances the current operation, and they bypass the external `jj-serialized` sync lock.
The bypass prevents a deadlock in fzf.
Without it, an initial producer can fill the pipe while holding the lock, and then a reload waits for that lock while fzf stops draining the producer.
The bypass is safe because `--at-operation` implies `--ignore-working-copy`, and these commands cannot snapshot or mutate the working copy.
The initial snapshot and mutating commands such as `jj new` remain serialized.
`jj new` also remains unpinned because mutating at an older operation creates concurrent history; its list reload stays on the picker's original snapshot.
The normal conceptual `jj show --summary` plus `jj diff` preview is produced by one `jj show`, whose template appends `diff.summary()` before the normal full patch.
This matters in `.dotfiles`, where every repository open costs about 0.3 seconds because `.jj/repo/store/extra` contains roughly 2.3 million files.

`fzf_down()` passes `--no-mouse` for every custom picker in `functions.sh`, including all jj/Git leaves and `become` toggle targets. This lets ordinary terminal dragging select preview text; keyboard preview scrolling remains available.

- **`test_toggle_query.sh`** — non-interactive test for toggle query/focus preservation, ctrl-o binding, change-ID extraction, the ctrl-x commit-id yank (binding presence + real-fzf field-4 extraction via `--accept-nth=4` proxy), the Enter range filter (binding presence + `jj-selection-revset.awk` cases), and the `ctrl-/` preview-cycle behaviour (incl. `fzf-zellij`'s `--reverse` detection via stubbed-fzf-on-PATH + `FZF_ZELLIJ=1` plain-fzf fallback path); run with `zsh fzf/functions.sh/test_toggle_query.sh`.
- **`key-binding.zsh`** — Ctrl-G sequences (`^G^F`, `^G^B`, etc.) bound in both viins and vicmd modes; `^G` rebound to undefined-key to prevent list-expand from swallowing the prefix; `^F` bound to `_file_browse`. All custom bindings must use `bindkey -M viins` and `bindkey -M vicmd` (vi mode).

## Known issues

- **No `path` variable in preview/reload scripts**: fzf runs them with `$SHELL -c`, which is zsh in zmx/Ghostty, and zsh ties lowercase `path` to `PATH`. `_jj_log_preview` once assigned `path=` (empty on commit lines), which cleared `PATH` and made every preview fail with `command not found: jj`; it now uses `file`. Bash-only tests do not catch this.
- **fzf `--bind` `transform()` parens**: parenthesis form breaks with nested parens — use the colon form `transform:` instead.
- **fzf `become` toggle output mismatch (`_gy`↔`_gyy`)**: leaves emit different ID shapes (hex op ID for op log vs lowercase change ID for change log). A pipe-tail extractor in either leaf would mangle the other's output when `become` swaps fzf — e.g. `_jyy`'s change-id extractor `[a-z]\{1,\}$` reduces an op-log line like `2 minutes ago … <hex>` to `minutes`. **Fixed by moving extraction _inside_ fzf** via `--accept-nth`: each leaf passes the field index of its ID (`--accept-nth=2` for change log, `--accept-nth=-1` for op log). fzf then prints just that field on accept, stripping ANSI for free. With no pipe-tail extractor at all, the become-swapped leaf's output flows through unchanged, and the dispatcher needs no postprocessing. Earlier attempts (dispatcher-level shape-tolerant extractor; side-channel via `FZF_BECOME_OUT` temp file + `_emit`) were either fooled by mock-stub tests or broken across `fzf-zellij`'s zellij-run process boundary, which doesn't forward arbitrary env vars.

## Cross-references

- fzf-tab tab-completion is configured in `zsh/completion.zsh` — see `zsh/AGENTS.md`. fzf-tab runs inline in zsh (NOT through fzf-zellij) for compsys-variable reasons.
- nvim's fzf-lua is configured in `nvim.configsymlink/vimrcs/fzf.lua` — see `nvim.configsymlink/AGENTS.md`.
