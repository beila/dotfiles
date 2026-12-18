# zsh — Context for AI Agent

`~/.dotfiles/zsh/`. Standalone files (zprezto fully removed). zsh is **not** managed by home-manager.

**Re-exec to the nix zsh**: `zshrc.symlink` opens with a guard that, on interactive shells, re-execs into `~/.nix-profile/bin/zsh` if `/proc/$$/exe` resolves elsewhere. Why: hosts where `chsh` is blocked (LDAP) end up running the system `/bin/zsh` (e.g. 5.8.1, glibc 2.26), and nix-built binary modules like fzf-tab's `fzftab.so` need a newer glibc than the system provides. The check uses `/proc/$$/exe` (not `/proc/self/exe`, which inside `$(readlink ...)` is the readlink subprocess). Carries `-i` and `-l` flags through the exec so the new shell re-enters the same rc files. No-op when already running the nix zsh, or when `~/.nix-profile/bin/zsh` is missing (mid-bootstrap). Works on chsh-able hosts too (the no-op branch).

## Loading order

- `zshenv.symlink` — sets `$DOTFILES_ROOT` via `%N`, sources `*/path.zsh`. Also sources home-manager's `hm-session-vars.sh`.
- `zshrc.symlink` — sources `**/*.zsh` (excludes `path.zsh`, `completion.zsh`); `completion.zsh` sourced last.

## Files

- `environment.zsh` — smart URLs, setopt, jobs, colored man pages.
- `terminal.zsh` — window/tab/pane titles via precmd/preexec (OSC 1/2). Prefixed with `[$ZMX_SESSION]` inside a zmx session, and the `preexec` title keeps the directory too (`[work] ~/dev · cargo`) — a bare command replaced it, leaving a long build with no clue which directory the window belonged to; zmx forwards the OSC to the client, verified by capturing an `attach` under `script` (`^[]2;[titleprobe3] ~/.dotfiles`). Foreground TUIs may emit a later OSC title, so XMonad independently prepends `zmx-select`'s `_ZMX_SESSION` window property. `zmx history` won't show OSC — that's the VT-rendered scrollback, not the raw stream.
- `editor.zsh` — vi mode, dot expansion, key bindings, vim-surround, text objects. `KEYTIMEOUT=1` and `zle-line-init` forces insert mode on every new prompt so stray escape sequences (e.g. from zmx re-attach or kitty keyboard protocol) don't silently leave ZLE in vicmd mode. Bindkey setup is skipped when `! -o shinstdin` (e.g. under `zsh -ic 'cmd'`) because terminfo keycaps aren't populated yet.
- `history.zsh` — 10M entries, dedup, `HIST_IGNORE_SPACE` disabled.
- `repo-history/` — jj repository metadata history and the repository-aware fzf Ctrl-R widget.
  - `00-core.zsh` finds the nearest `.jj` with Zsh built-ins. It resolves linked `.jj/repo` pointer files to the shared repository.
  - Records contain the timestamp, workspace, CWD, and command, separated by NUL bytes. They live below `${REPO_HISTORY_STATE_DIR:-${XDG_STATE_HOME:-~/.local/state}/zsh/repo-history}/repos<canonical-repo-root>.history`, where the root is the canonical `.jj/repo` path with `/.jj/repo` stripped. The state tree must not contain `.jj` directories, because `script/sync_all` discovers repositories through plocate and would treat them as broken repositories. Resolution appends any legacy `repos<…>/.jj/repo/history` file into the new file and removes it, so shells started before the layout change are absorbed after they restart.
  - Native `.zhistory` remains global, so repository commands stay available from other repositories and outside jj.
  - `10-fzf.zsh` replaces only `fzf-history-widget`. Repository scope filters shared repository records, while global scope uses normal Zsh history.
  - Ctrl-R toggles scope; Alt-S/Alt-R bindings were removed because they had no visible effect. The selected scope persists for the shell lifetime and starts as repository scope.
  - Absolute source-workspace roots are adapted before fzf displays the commands. Hishtory import is intentionally deferred.
  - Records of other hosts come from `script/sync_repo` (see `script/AGENTS.md`, "Repository history sync"). They live in `<file without .history>.remote/<host>.history`. Each Ctrl-R reads the local file and these copies, sorts all records by epoch, and keeps the newest copy of each adapted command. Remote records are never written into the local file, because `sync_repo` exports the local file as this host's data.
  - The recorder uses `$EPOCHSECONDS`. Records written before this change have a stray `}` after the epoch (`${(%):-%D{%s}}` closed the expansion early). The reader removes it.
- `directory.zsh` — `auto_cd`, `auto_pushd`, startup `extended_glob`, no clobber.
- `zmx-history.zsh` — only active when `$ZMX_SESSION` is set. Registers a `zshexit` hook that synchronously runs `bin/zmx-history snapshot <session> "$PWD"` (bounded by a five-second `timeout`) while the zmx socket still exists, so a normal shell exit preserves output produced since the daemon's last poll and the exact final directory. The helper's snapshot lock serializes this with daemon captures so an older concurrent snapshot cannot overwrite the final state. A precmd hook `_zmx_follow_rename` is placed first in `precmd_functions`, so the `terminal.zsh` title uses its result. It follows zmx-select's rename map (`$XDG_RUNTIME_DIR/zmx-select/renamed/<old>` → `new<TAB>shell pid`, up to 10 hops) and exports the new `ZMX_SESSION`. An entry applies only when its pid is empty or equals `$$`, so a later session that reuses the old name keeps its own identity. Nested shells keep the old name. The zshexit hook calls the same function before it snapshots. The fast path is one `-r` test per prompt.
  The snapshot hook disables `xtrace` locally so that traced commands finish without printing snapshot bookkeeping.
- `utility.zsh` — correction, `nocorrect`/`noglob` aliases, colored ls/grep, and the interactive `rm` trash wrapper described below.
- `config.zsh` — preexec/precmd timer that triggers `say_done` for commands taking >10s on desktop machines.- `functions.zsh` — autoloads everything in `functions/`; turns `aliased_<name>` files into `<name>` aliases (smart_sudo idiom). Also autoloads `exa_functions/` when `eza` is on PATH.
- `fuzzy_completion.zsh` — single `zstyle` setting case-insensitive partial-word matching for the completion system.
- `completion.zsh` — compinit, caching, menu select, AWS bashcompinit, **fzf-tab** (see below). It disables global `EXTENDED_GLOB` after initialization, so unquoted Nix flake references keep `#` literal while `NOMATCH` remains enabled.
- `syntax-highlighting.zsh` — `fast-syntax-highlighting` (nix).
- `autosuggestions.zsh` — `zsh-autosuggestions` (nix).
- `git.zsh` — git aliases, no git-flow.
- `gnu-utility.zsh` — g-prefixed GNU utils on macOS, no-op on Linux.
- `p10k.zsh` — powerlevel10k (nix) + user configuration. Caches `hostnamectl --pretty` once per shell, with the short `$HOST` as a fallback. The existing context segment uses this name and keeps its visibility rules. Remote interactive shells print a yellow `REMOTE user@host` banner before the first prompt, with the zmx session name when present. The banner appears once per shell; local shells and `zsh -ic` commands print no banner. Test: `python3 zsh/test_p10k.py` uses the installed theme in a pseudo-terminal.
- `print_actual_command.zsh` — defines `print_actual_command` (echoes pre-alias-expansion command line). Dormant: the `add-zsh-hook` registration is commented out, so the function is dead code unless re-enabled.
- `zz-logrun-auto.zsh` — `accept-line` widget that auto-wraps interactive prompt commands in `logrun --auto`. Loaded last (the `zz-` prefix wins the alphabetical glob sort) so the widget sits OUTSIDE `zsh-syntax-highlighting`'s and `zsh-autosuggestions`' own `accept-line` wrappers. See "logrun-auto widget" below.

## Functions (`zsh/functions/`)

- `c` — copy standard input or files; local calls invoke the native provider directly.
- `p` — print clipboard contents; local calls invoke the native provider directly.
- Both commands use the desktop clipboard locally. In an SSH zmx session,
  they use the session's private forwarded socket to reach the client clipboard.
  Reattaching with `jc` replaces that socket, so existing shells follow the
  new connection. A disconnected session reports an error instead of using
  the remote desktop clipboard. Local providers support Wayland, X11,
  macOS, and WSL. Test: `python3 bin/test_clipboard_bridge.py`.
- `codex` / `claude` — wrap interactive terminal sessions with
  `clipboard-bridge tui`, preserving arguments and the executable from PATH.
  Version/help, known noninteractive subcommands, piped calls, and Claude's
  print mode bypass the wrapper. New shells load the functions automatically.
  A human-launched Codex TUI requests the Ultrafast service tier. Explicit
  profiles select their own speed, and later `-c service_tier=…` options take
  precedence. The launcher preserves the provider's `spawn_agent` schema.
  Commands run inside an existing Codex thread use the normal configuration
  even with a terminal.
  The wrapper handles local and SSH image paste, and scopes clipboard command
  adapters to the TUI process. In a `jc` session, Codex also opens web links
  in the workstation's Firefox container when `BROWSER` is unset or empty.
  See `bin/AGENTS.md`.
- `o` — open (Wayland/X11 aware)
- `say_done` — TTS notification when commands >10s finish; only on desktop machines; runs in a background subshell with stdio discarded, so backend notices (e.g. the Edge→Piper fallback) never print over the next prompt. Calls `bin/say` (see `bin/AGENTS.md`).
- `ju` — jj unique
- `jda` — jj describe with AI commit-msg; prints the generated description

## Interactive `rm` Trash Wrapper

`utility.zsh` is loaded by interactive zsh sessions, so shell scripts and zsh
invocations that are not interactive keep the system `rm`. When `gio` is
available, interactive `rm` becomes a wrapper around `gio trash`. All
documented GNU `rm` options are translated:
`-i`/`-I` and `--interactive` prompt before moving items, `-v` reports
successful moves, and `-f` passes `--force`. Recursive, directory, and
filesystem-boundary options need no traversal because `gio` moves each
top-level directory as one item. Root-preservation options are enforced before
calling `gio`, and `--help`/`--version` describe the wrapper. `--` protects
paths beginning with a dash.

Each target is sent to `gio trash` separately so later targets are still
attempted after one fails and `--verbose` only reports successful moves. A
runtime trash failure is returned to the caller and never retried through the
permanent system `rm`. Use `command rm` for an explicit permanent deletion.
Hosts without `gio` do not define the function and retain the original `rm`.

Test harness: `zsh/test_rm-trash.sh` uses a mock `gio` to cover option
translation, prompts, root protection, leading-dash paths, the
permanent-delete bypass, and the no-`gio` fallback. Drive:
`bash zsh/test_rm-trash.sh`.

## fzf-tab tab completion

`pkgs.zsh-fzf-tab` (loaded from `~/.nix-profile/share/fzf-tab/fzf-tab.plugin.zsh` at the end of `zsh/completion.zsh`, after compinit). Replaces zsh's built-in `<Tab>` menu-select with an fzf picker.

**Runs inline in the current zsh shell**, NOT through fzf-zellij — fzf-tab generates preview strings as zsh code referencing compsys variables (`$realpath`, `$word`, `$desc`) that aren't visible to the bash subshell `fzf-zellij` spawns inside the floating pane. Other widgets (`_gh`, `_jb`, file picker) still use fzf-zellij; only completion is inline.

zstyles set:

- `use-fzf-default-opts yes` — inherits ctrl-n/ctrl-p preview-page bindings.
- `switch-group ',' '.'` — cycle between groups.
- `show-group full` — group headers shown inline above each group.
- `prefix ''` — no leading middle-dot marker (renders as a stray "." in many fonts).
- `default-color $'\033[37m'`.

Previews: a generic `:fzf-tab:complete:*:*' fzf-preview` rule branches at runtime — `[[ -d $realpath ]]` → eza listing, `-f` → bat (200 lines), else `file` metadata. Specific overrides for `cd` (eza), `git-(add|diff|restore|stash)` (git diff), `git-show` (commit body), `git-(log|reflog)` (per-commit log), `systemctl-*` (status). Plugin-file guard so machines without the package fall back gracefully to zsh's built-in menu.

**Required `:completion:*:descriptions' format` change**: the colorful `' %F{yellow}-- %d --%f'` form leaked literal escape codes into the picker as candidates because fzf-tab doesn't expand zsh prompt escapes; switched to plain `'[%d]'` bracketed form.

Test harness: `zsh/test_fzf-tab.sh`. Its seven assertions cover the plugin
file, widget registration, default fzf command, compinit cache, missing
fzf-zellij, and literal unquoted Nix flake references with `NOMATCH` enabled.

## logrun-auto widget

`zz-logrun-auto.zsh` overrides the `accept-line` widget so every interactive prompt command runs through `logrun --auto`. The widget classifies the typed buffer and rewrites it before `zle .accept-line`:

- **Externals** (`whence -w` says `command` or `alias`) → `logrun --auto --no-zshrc -- $BUFFER`. The widget pre-expands aliases up to 8 hops in pure shell (no fork) so `gst` reaches `logrun` as `git status`. Per-prompt overhead ≈ 10ms (no `zsh -ic` replay).
- **Functions in `LOGRUN_AUTO_FUNCTIONS`** → `logrun --auto -c "<orig-buffer>"`. Slow path (~800ms `zsh -ic` startup), but only for wrapper-style functions explicitly opted in. The widget pre-populates long-running wrappers in `zsh/functions/`; `bin/logrun-auto-functions` and private `LOGRUN_AUTO_FUNCTIONS+=( my_long_func )` entries are additive, while `bin/logrun-auto-functions-disabled` overrides both. Use `logrun-auto-function add NAME` / `remove NAME` for persistent changes.
- **Functions NOT in the list, builtins, reserved words, `cd`** → no rewrite. Wrapping these would either be wasteful (short utility functions) or break parent-shell side effects (`cd`, `export`, `source`).
- **TUIs** (first word in `LOGRUN_TUI_SKIPLIST`) → no rewrite. Compound buffers are checked too: the first command (after `VAR=` prefixes) and the last pipeline stage. A pasted `\`-continued block ends with a newline, which makes it compound, so `codex \ …` must still match `codex`. Curses-style apps break under any stdout pipe; canonical list is in `home-manager.configsymlink/home.nix` so it tracks what's actually installed.
- **`logrun` re-entry / `NOLOG=1` prefix** → no rewrite (idempotency / per-call opt-out).

Auto-tuning uses first-position `preexec`/`precmd` hooks and `zsh/datetime`. For listed functions, the parent shell measures total elapsed time while the child `zsh -ic` writes its post-zshrc function duration plus logrun's reveal/exit metadata through a private timing file. The parent pre-creates that file with `mktemp`; logrun uses `>|` for the initial record so the global `NO_CLOBBER` setting does not reject it. A successful wrapped function that stays below both time and line thresholds and has `total - function > 200ms` suggests removal; a successful unwrapped function exceeding `$LOGRUN_AUTO_SECONDS` suggests addition. Failures and interrupted/incomplete timing records are ignored. Advice prints `logrun-auto-function {add|remove} NAME`, copies that exact command through `c` (with native clipboard fallbacks), and deduplicates once per shell session/name. Set `LOGRUN_AUTO_TUNING=0` to disable advice.

History expansion runs before the rewrite: with `BANG_HIST`, a buffer containing `!` (or starting with `^`) first goes through the `.expand-history` widget. The `-c` form quotes the buffer with `${(q)…}`, which escapes `!`, so expansion after the rewrite never happened (`echo $(realpath !$)` ran with a literal `!$`). When the expansion changes the line and `HIST_VERIFY` is set, the widget hands the unexpanded line to `.accept-line`, so Zsh shows the expansion natively; the next Enter wraps the expanded line. An unknown event still reports `zsh: event not found` and does not run, as in native Zsh.

The pty history tests in `test_logrun-auto.sh` use an empty `ZDOTDIR` (with an empty `.zshrc` to stop `zsh-newuser-install`), because compound commands take the `-c` path, whose `zsh -ic` otherwise loads the user's zshrc and prompt into the pty output.

History: only rewritten commands arm the logrun `zshaddhistory` behavior; skipped commands retain native `HIST_VERIFY` behavior. The hook inserts the user-typed command with `print -S`, preserving lexical word boundaries. It then moves the rewritten wrapper into a temporary `fc -p` context that Zsh discards automatically.

The repository-history hook runs first. It reads `_logrun_orig_buffer` before logrun clears the value, so repository history receives the typed command rather than the wrapper. Therefore, `↑`, history expansions, and repository scope all use the original command. The visible command line in scrollback remains the rewritten wrapper, so copying it from scrollback is still suboptimal.

Composes correctly with `zsh-syntax-highlighting` and `zsh-autosuggestions`: those wrap `accept-line` themselves on load; the `zz-` filename prefix guarantees our widget loads after them so we run first and rewrite before they re-execute the saved chain.

Test harness: `zsh/test_logrun-auto.sh` — classifier, exclusions/helper state, rewrite/history, tuning decisions, clipboard + session deduplication, timing-prefix integration, and end-to-end logrun behavior. E2E commands use `</dev/null` so the PTY layer cannot consume the harness heredoc. Drive: `bash zsh/test_logrun-auto.sh`.

Repository-history test harness: `zsh/repo-history/test_repo_history.sh` covers lazy startup, linked jj identity, and global-only behavior outside jj. It also covers logrun integration, path adaptation, multiline deduplication, multi-select insertion, scope switching, the complete widget path, and real-fzf action parsing. Drive: `bash zsh/repo-history/test_repo_history.sh`.

## Known issues

- **vi mode**: custom zle widget bindings must use `bindkey -M viins` and `bindkey -M vicmd` explicitly.
- **fzf source order**: `source <(fzf --zsh)` must come before custom bindkeys that reference fzf widgets; `zshrc.symlink` globs alphabetically — don't put static copies of fzf scripts in the glob path.
- **repository-history hook order**: `_repo_history_zshaddhistory` must remain before `_logrun_auto_zshaddhistory`, because logrun clears `_logrun_orig_buffer` after restoring the typed command to global history.
