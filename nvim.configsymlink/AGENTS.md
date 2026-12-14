# Neovim — Context for AI Agent

`nvim.configsymlink/` symlinked to `~/.config/nvim`. Also symlinked to `~/.vim` via `vim.symlink → nvim.configsymlink`. If `~/.vim/myvimrc` is unreachable (vim.symlink missing/broken), `vimrc.symlink`'s `source ~/.vim/myvimrc` will error and abort everything downstream in `init.lua` — fix with `ln -sfn nvim.configsymlink ~/.dotfiles/vim.symlink`.

## Plugin management

All plugins installed via home-manager `programs.neovim.plugins` (see `home-manager.configsymlink/nvim.nix`); no submodules.

## Config loading

1. `init.lua` (git-tracked, ours) starts with `pcall(require, 'hm-generated')`.
2. `lua/hm-generated.lua` (nix-generated, gitignored) carries the nix-computed content: lua package paths, provider flags, plus any `initLua` appended by other modules (e.g. `work-dotfiles/nvim-amazon.nix`). Written via `xdg.configFile."nvim/lua/hm-generated.lua".text = config.programs.neovim.initLua` in `home-manager.configsymlink/nvim.nix`; the module's own `nvim/init.lua` output is disabled with `mkForce false`, so nix never touches our `init.lua`. The `pcall` lets nvim boot (plugin-less) before the first home-manager switch.
3. `init.lua` sources `vimrc.symlink` (plus clipboard keymaps + yank highlight, formerly in `myinit.lua`, now merged in).
4. `vimrc.symlink` sources `myvimrc`.
5. `myvimrc` runs `runtime! vimrcs/*.vimrc`, `vimrcs/*.nvimrc`, `vimrcs/*.lua`.
6. nvim only loads `init.lua` (not `init.vim`/vimrc) when both exist.

## Logs

- `~/.vim-messages.log` — vim's verbose output AND any `:echoerr` / plugin error messages (via `set verbosefile=~/.vim-messages.log` in `myvimrc`). Rotated to `~/.vim-messages.log.old` at nvim exit when > 1MB (autocmd in `myvimrc`).
- `~/.local/state/nvim/lsp.log` — full LSP RPC traffic.
- `~/.local/state/nvim/mason.log` — Mason installer output.
- Debug recipe: `grep -i '<pattern>' ~/.vim-messages.log{,.old} 2>/dev/null` for error strings; `tail -50 ~/.local/state/nvim/lsp.log` for LSP issues.
- Inside running nvim: `:messages` (history), `:messages clear` (drops in-memory copy; doesn't rotate the file).

## Project-local config

`myvimrc` sources `.nvim.lua` from cwd or ancestors on `BufEnter`, with per-buffer dedup.

## User commands (defined in `myvimrc`)

- `:Rename {newpath}` — rename current file.
- `:Ext {ext}` — change current file's extension; re-runs `filetype detect`.

## Per-language setup (`vimrcs/my-<lang>.lua`)

LSP via `vim.lsp.config.NAME = { ... }` + `vim.lsp.enable('NAME')`, DAP, filetype-specific config.
Mason installs DAP tools. `mason-lspconfig` has `automatic_enable = false`; only the language configurations enable LSP servers. This prevents old Mason installations from activating additional servers alongside the Nix-managed ones.

Languages: my-awk, my-bash (bash/sh only — no zsh LSP), my-cmake, my-cpp, my-css, my-docker, my-glsl, my-haskell, my-html, my-java, my-jinja, my-js (js/ts), my-json, my-just, my-kotlin, my-lua, my-markdown, my-nim, my-nix, my-python, my-rust (rustaceanvim, not vim.lsp.config), my-sql, my-text, my-toml, my-vim, my-xml, my-yaml.

HLS uses the project root detected by `nvim-lspconfig`. For standalone Haskell
files, it uses the file's directory so imports of sibling modules resolve when
Neovide restores a session from another directory. `test_haskell_root.lua`
checks the import hint with HLS and verifies Cabal project detection.

Tool sources are nix (`home-manager.configsymlink/nvim.nix`) except **rust-analyzer**, which is configured from `work-dotfiles/`. nixd is installed through a small Home Manager wrapper that sets `NIX_PATH` to the same pinned nixpkgs revision; this prevents its package-evaluation helper from exiting on flake-only systems. `my-nix.lua` sends `vim.empty_dict()` because a plain empty Lua table is encoded as JSON `[]`, which nixd rejects.

`lua/lsp-project-env.lua` wraps project-aware LSPs with the nearest ancestor
`.envrc`, using `direnv exec` without changing Neovim's own environment. JDTLS
uses this so a Java buffer under a platform-specific subtree receives that
subtree's flake toolchain even when Neovide was launched elsewhere. Projects
without `.envrc`, or hosts without the launcher, retain the direct LSP command.
Neovim immediately starts `bin/lsp-project-env-launcher`; that child runs a
30-second `direnv exec <root> true` preflight, then executes either the
environment-wrapped server or the direct server. If the preflight cannot
complete, only that LSP waits for the timeout; Neovim's UI remains responsive.
Regression coverage: `test_lsp_project_env.lua` and
`bin/test_lsp_project_env_launcher.sh`.

JDTLS preserves the root-marker priority groups inherited from
`nvim-lspconfig` while removing `.git`. Multi-module wrappers and settings files
therefore outrank nested module build files, while a repository root alone
cannot start JDTLS. The explicit `root_dir` function does not activate a client
when restored or nonexistent Java buffers lack build markers.

A nested `.envrc` must evaluate its flake from the directory expected by that
flake's shell hook. IgnitionX temporarily enters its repository root because
the hook derives build paths from `$PWD`. Its Android flake shell exports
`JDK17_HOME`, and its `.envrc` maintains `.direnv/jdk17` as a stable link to
that Nix store path. `with_root_settings()` derives the link's absolute path
from the detected JDTLS root and sends it as
`org.gradle.java.installations.paths` in both initialization options and normal
settings as a Gradle daemon JVM argument. Buildship therefore receives Java 17
before the first project import, including for included builds, while the user's
normal Gradle home, init scripts, credentials, caches, and daemon registry
remain available. The tracked `org.gradle.java.installations.fromEnv` setting
also covers Gradle processes launched directly from the flake shell.

## Shared config

- `vimrcs/lsp.lua` — keymaps incl. `<leader>e` floating diagnostic.
- `vimrcs/nvim-dap.lua` — codelldb + shared DAP keymaps.
- `vimrcs/nvim-lint.lua` — linter-by-filetype config.
- Terminal and GUI Neovim share `~/.session.vim` and `~/.session-focus.json`. Launching without file arguments restores the tabs and splits. On `VimLeavePre`, `lua/session-focus.lua` saves the layout and the active tab and window before shutdown can change the selection. Launches with file arguments, piped terminal input, or a headless editor leave the saved session alone. After `VimEnter`, the module reapplies focus with autocommands suppressed so a `BufEnter` error cannot interrupt the switch. A missing or invalid focus file retains the standard session behavior. The regression tests are `test_session_focus.lua` and `test_session_startup.sh`.

## Plugin-specific

- **Autoformat** (`vimrcs/my-autoformat.lua`) — format on autosave via `CursorHold` / `BufLeave` / `FocusLost`, checks `vim.b.autoformat_fts`; per-project `.nvim.lua` sets `vim.b.autoformat_fts`. `myvimrc` sets `updatetime=10000` because CursorHold-triggered LSP format bumps `b:changedtick` and resets yank-cycle state (YankRing `<C-n>`/`<C-p>`).
- **Completion** (`vimrcs/blink-cmp.lua`) — blink.cmp.
- **DAP UI** (`vimrcs/nvim-dap-ui.lua`) — auto-open/close debug UI, F7 toggle.
- **Git gutter** (`vimrcs/gitsigns.lua`) — gitsigns.nvim with jj support (diffs against `@-` via `change_base`), `]c`/`[c` hunk nav, `<leader>hp` preview, `<leader>hr` reset, `<leader>hb` blame (no staging — safe for jj). The `jj log` base lookup is asynchronous, limited to one in-flight request, and times out after two seconds so `sync_repo` lock contention cannot freeze Neovim.
  Only ordinary file buffers trigger that lookup. A change to the base commit triggers a refresh of the attached buffers. Entering a picker or a virtual diff buffer skips the lookup.
- **CodeDiff** (`vimrcs/codediff.lua`, `lua/jj-diff-picker.lua`) — CodeDiff 2.67 is pinned in `home-manager.configsymlink/nvim.nix` for gutter-sign support. `<leader>gh` / `<C-g><C-h>` opens the JJ revision picker; `<leader>gl` / `<C-g><C-l>` limits it to revisions touching the current file.
  Explorer views between two fixed Git commit IDs skip the Git poll that runs every 500 milliseconds. Working-tree and index comparisons keep automatic refresh. The picker reads `revsets.log` when it pins the operation and resolves a single selection and its parent in one JJ call.
  On `]f` and `[f`, the virtual revision buffers keep the window directory and skip saved views. Named file buffers still set the working directory and restore their views. Neovim uses `vim.treesitter.foldexpr()` and replaces the obsolete fold expression when it restores an older file view.
  Repository detection searches for an ancestor `.jj` directory from the current file, current window cwd, and global/process cwd in order, without running the serialized `jj` wrapper. A window using `:lcd` inside a JJ repository therefore keeps the JJ picker even when its current buffer lives outside that repository; current-file history then reports that the file is outside the repository instead of silently opening Git history.
  Each picker pins the current operation with `JJ_SERIALIZED_READ_ONLY=1 jj --at-operation @`, then uses the resulting full operation ID with the same read-only bypass for list producers, state lookups, reloads, and previews. They remain responsive while `sync_repo` owns the repository lock and keep one consistent repository view. Mutating actions such as `Ctrl-O` remain unpinned and serialized.
  In visual mode, the current-file mappings snapshot the saved JJ working copy and use `git log -L` to track the selected logical lines through line-number shifts. Those commit IDs are fed back into the JJ graph, while the preview shows only the tracked range's patch. `Ctrl-H` toggles that range filter against all revisions of the file.
  Enter compares one selected revision with its parent. Fzf multi-selection compares the sole parent of the oldest selected revision with the newest selected descendant, including any revisions between them. The pickers otherwise mirror `_gh`: `Ctrl-H` toggles default/full history, `Ctrl-S` toggles changed-file rows, `Ctrl-O` inserts an empty revision after the focused revision, and `Ctrl-X` copies selected Git commit IDs to the system `+` clipboard plus the unnamed and yank registers. Query and focus are retained across toggles.
  Current-file history starts at `all()`, labels that state `all file revisions`, and retains its path filter and JJ graph. Selections spanning unrelated branches or a merge root are rejected. `[c`/`]c` stop at the first/last hunk instead of cycling. Closing a CodeDiff tab returns to the tab that opened that specific session if it still exists.
  CodeDiff consumes Git commit objects. Line-range tracking uses Git's line-log engine because JJ has no line-history `revset`, so JJ mode requires a co-located Git/JJ repository. Outside JJ, the mappings retain the fzf-lua Git fallbacks. Regression coverage: `test_jj_diff_picker.lua`.
- **JJ workspace switch** (`lua/jj-workspace-picker.lua`) — `<leader>B` / `<C-g>b` opens the fzf-lua picker of `jj workspace list` rows (shows the workspace name; the workspace root rides in a hidden tab field), mirroring zsh's `ctrl-g B` workspace widget (`_jbb`). The preview runs that workspace's own `jj log` via `jj -R <root> log`. The current (launcher) workspace is flagged with a trailing ANSI-green `●` after its name (an emoji 🟢 renders grey in fonts lacking a color glyph for it; ANSI green always paints), so every name stays left-aligned in the same column. Selecting a workspace rebases EACH window's own file from the current workspace root onto the chosen workspace's root (via `jj workspace root` + `vim.fs.relpath`) and edits it in that window — so a tab showing file1 | file2 becomes file1 | file2 in the new workspace, not file1 | file1 — `lcd`-ing each window into the target root so relative pickers, LSP root detection, and the jj statusline follow. A window whose file belongs to another jj workspace (another repository, or another workspace of the same repository) is rebased from its own workspace root onto the workspace with the chosen **name** in that file's repository (the bare name rides in hidden field 3; `jj workspace list` is run once per other workspace root) and `lcd`'d there. A window whose repository has no workspace with that name keeps its buffer and cwd. A non-jj file, or a counterpart absent in the target, keeps its buffer (still `lcd`'d to the chosen root). All kept windows are reported. Root resolution probes the launcher file's directory, then the window cwd, then the global cwd (so a window whose cwd sits outside the repo still resolves via its open file), and a failure names the reason (jj-not-on-PATH vs jj stderr vs no directory) rather than a bare "not inside a JJ workspace". `Ctrl-B` inside either dialog toggles to the other — the bookmark (branch) picker `M.bookmarks()` (`jj bookmark list`, boundary preview, Enter copies the bookmark name) — matching the zsh `_jbb` ↔ `_jb` toggle. Bookmark selection copies to the system `+` clipboard plus the unnamed and yank registers. `<leader>B` also shadows nvim-dap's `toggle_breakpoint`; the `<C-g>b` binding is collision-free. Regression coverage: `test_jj_workspace_picker.lua`.
- **LSP enhancements** (`vimrcs/lsp_signature.lua`) — inlay hints + auto signature help.
- **LSP progress** (`vimrcs/fidget.lua`) — fidget.nvim.
- **Treesitter textobjects** (`vimrcs/nvim-treesitter.lua`) — `vaf`/`vif` function, `vac`/`vic` class, `vaa`/`via` parameter, `<leader>a`/`<leader>A` swap parameter; manual global keymaps (buffer-local may not attach).
- **mini.ai** (`vimrcs/mini-ai.lua`) — extended a/i textobjects; treesitter-powered `F` (function def), `c` (class); pattern-based `f`/`a` work better than treesitter for C++ templates.
- **nvim-surround** (`vimrcs/nvim-surround.lua`) — `ys`/`ds`/`cs` keybindings (matches zsh vi-mode surround).
- **Treesitter incremental selection** — `<C-e>` init/expand node, `<C-d>` shrink node (manual global keymaps).
- **Statusline** (`vimrcs/jj-statusline.lua`, `vimrcs/vim-airline.vimrc`) — airline section B shows Gitsigns hunk counts and the current JJ workspace name. Buffer events in the same window and directory reuse the pending or completed lookup. A directory change, focus gain, or shell command refreshes the name. The asynchronous lookup uses `--ignore-working-copy`. The name stays blank outside JJ repositories.
- **Tabline** (`vimrcs/my-tabline.lua`) — custom `&tabline` showing `<tabnr> <path>` per tab (strips `$HOME/`, elides middle with `…` under tight budgets). Replaces nvim's default (which prepended a window-count digit) and airline's tabline extension (disabled in `vim-airline.vimrc`). Tab number highlighted via `MyTabNum`.
- **Indent detection** — vim-sleuth (auto-detects tabstop/shiftwidth).
- **Paragraph dim** (`lua/paragraph-dim.lua`, enabled in `my-text.lua`) — auto-enabled for text, markdown, rst, org, asciidoc, tex, mail, gitcommit. Adjacent paragraphs get a light dim (`near = 0.35`) and the rest a strong dim (`far = 0.6`). Inspired by [Limelight](https://github.com/junegunn/limelight.vim), which it replaced because Limelight has only one dim level; `limelight-vim` was removed from `nvim.nix`.
- **Table mode** (`my-markdown.lua`) — `silent! TableModeEnable` on markdown FileType.
- **fzf-lua** (`vimrcs/fzf.lua`) — `<leader>f` selects JJ/Git tracked files. `Ctrl-G` toggles submodule files, while `Ctrl-F` toggles all files and preserves the query. `<leader>F` lists all files, `<C-g><C-f>` lists changed files, and `Ctrl-N`/`Ctrl-P` scroll the preview. Global `--no-mouse` leaves dragging to Neovim for terminal text selection across every picker, including the CodeDiff JJ revision picker.
  LSP symbol pickers disable horizontal row scrolling, so selecting a long
  symbol cannot shift that row left. Document symbols use an eight-column tab
  stop, so line and column fields with different digit counts align before the
  symbol hierarchy. Markdown document symbols retain heading hierarchy, but a
  source-line filter removes inline fragment artifacts such as Marksman's
  `#s-1` entries. ATX and Setext headings remain visible. The F8 mapping
  snapshots source lines before the asynchronous LSP request starts. Regression
  coverage: `test_fzf_lsp_symbols.lua`.
  Git commit, buffer-commit, blame, and reflog pickers override `Ctrl-Y` with the shared `picker-clipboard` action. It copies the selected commit ID to the system `+` clipboard plus the unnamed and yank registers without enabling `clipboard=unnamedplus`, so normal `yy`/`p` remain isolated. File pickers, including `<C-g><C-f>` for changed files, use `Ctrl-Y` to copy selected paths relative to the picker directory. Paths retain spaces and omit display colours and icons. The JJ revision picker accepts both `Ctrl-Y` and `Ctrl-X` for commit IDs. Regression coverage: `test_fzf_git_clipboard.lua` and `test_jj_diff_picker.lua`.

  **Grep dialog toggles** appear in a stacked header. `Ctrl-R` runs `actions.toggle_ignore`, `Ctrl-G` runs `actions.grep_lgrep`, `Ctrl-W` toggles `--word-regexp`, and `Ctrl-S` toggles `--case-sensitive`. The two flag toggles use a local `toggle_rg_flag` helper instead of `actions.toggle_flag`. It inserts the flag immediately before the trailing `-e`, keeping the user's query as the ripgrep pattern. It also positions the flag after `--smart-case`, so ripgrep's last case flag takes effect. `Ctrl-S` shadows the inherited `file_split` action only within grep.

- **Font** (`gvimrc`) — neovide guifont `JetBrains Mono Thin,LXGW WenKai Mono:h11` (Latin + Hangul/CJK fallback, matches ghostty). `:h<Size>` goes once at the very end; repeating per font fails with "Invalid size". `neovide.nix` copies LXGW Mono into `~/.local/share/fonts/` (skia ignores nix paths). Source Code Pro must be installed for neovide's default fallback.
- **Linting** — `nvim-lint` runs CLI linters (checkmake, hadolint, checkstyle, markdownlint-cli2, vale, statix, deadnix) on save. Hadolint is optional: `nvim.nix` omits it while nixpkgs 2026-11-29 cannot build its Haskell dependencies, and `nvim-lint.lua` removes the Dockerfile entry when the binary is absent. Vale covers the prose filetypes configured in `vimrcs/nvim-lint.lua`; `Vale.Spelling` is disabled because spelling has one shared source of truth below. `markdownlint-cli2` is fed via stdin, and over stdin it only auto-discovers a config in the _exact_ cwd (no upward walk), so `~/.markdownlint-cli2.yaml` (which disables `line-length`) is ignored everywhere except `$HOME`. `nvim-lint.lua` overrides its args to pass `--config ~/.markdownlint-cli2.yaml` explicitly.
- **Prose grammar** — `vimrcs/harper.lua` enables `harper_ls` for text, markdown, gitcommit, rst, org, asciidoc, tex, and mail. It uses `spell/en.utf-8.add` as its user dictionary and disables `SpellCheck` plus `SentenceCapitalization`; the former is intentionally delegated to the lower-noise spelling layer.
- **Spell check** — nvim uses built-in `:set spell` (auto-on for markdown/gitcommit via `myvimrc`) with the personal allowlist at `spell/en.utf-8.add` (edit via `zg`; recompile the `.spl` with `:mkspell!`). **To spell-check the same way from the CLI / an agent session, run `spellcheck-md FILE...`** (`~/.dotfiles/bin/`): it runs codespell using that exact `en.utf-8.add` as the ignore-list, so results match nvim's highlighting. Prefer it over invoking `aspell`/`codespell` by hand — aspell can't even load the allowlist (rejects digit-suffixed words like `EC2`/`dup2`). The shared agent hook adds Harper grammar and Vale style checks around this spelling layer. See `~/.dotfiles/bin/AGENTS.md`.

## Tool installation

Prefer nix (`home-manager.configsymlink/nvim.nix`) over Mason. Mason is only for DAPs not in nixpkgs (bash-debug-adapter, codelldb, kotlin-debug-adapter, java-debug-adapter, debugpy); the `bash` package in `nvim.nix` is required by the Mason installer.

## Site-specific plugin loader

A sibling-repo home-manager module appends a snippet to `programs.neovim.initLua` (`lib.mkAfter`) that prepends an extra path to `&runtimepath` for site-specific plugins. Auto-loaded by the main flake's sibling-repo resolution (see `home-manager.configsymlink/AGENTS.md`). Guarded on `vim.fn.isdirectory` so machines without that path are unaffected.

## Universal copy/paste

`lua/remote-clipboard.lua` runs before the vimrc chain. In an SSH zmx session,
it installs `bin/clipboard-bridge` as the provider for both `+` and `*`.
Explicit clipboard yanks, picker actions, and nvim-tree `Y` therefore reach
the local client through the socket established by `jc`. Each operation
resolves the session socket again, so an existing Neovim process follows
reconnections. Reads fetch the current local clipboard with no provider
cache. Ordinary `yy` and `p` retain their own registers. Local Neovim keeps
its default native provider. End-to-end coverage:
`python3 bin/test_clipboard_bridge.py`.

`vimrcs/my-clipboard.lua` maps `<F24>`/`<F20>` AND `<XF86Copy>`/`<XF86Paste>` (sent by keyd's Super+C / Super+V macro): copy yanks visual selection / `<cword>` / cmdline (mode-aware) to `+`; paste uses `"+P` / `"_d"+P` / `<C-r>+` / `<C-\><C-n>"+pi`. Default `yy`/`p` registers stay independent — only Super+C/V crosses to `+`. See `keyd/AGENTS.md`.

`lua/clipboard-yank.lua` defines the `<leader>y` system-clipboard mapping. In normal mode, it moves a prefixed count after the `"+` register selector, so `2<leader>yap` behaves like native `"+2yap`. It also collects any positive integer between `<leader>` and `y`, so forms such as `<leader>3yip`, `<leader>2yas`, `<leader>2yi(`, and `<leader>12yip` use the system clipboard without triggering numbered-mark jumps. The following motion or text object remains native Neovim behavior. Uncounted and visual yanks retain their previous behavior. Regression coverage: `test_counted_clipboard_yank.lua`.

## Known issues

- **fzf-lua**: `fzf_opts['--bind']` overwritten by `create_fzf_binds` — custom fzf binds must go through the `actions` table or `keymap.fzf`, not `fzf_opts`.
- **fzf-lua**: `ctrl-o` intercepted by neovim terminal mode; `ctrl-g` is fzf's default abort but can be overridden via Lua actions.
- **fzf `--bind`**: `transform(...)` parenthesis form breaks with nested parens — use the colon form `transform:` instead.
- **nvim-treesitter**: `ensure_installed` + `auto_install` fail trying to write to the nix store; use `auto_install = false` and `ensure_installed = {}`. nvim-treesitter 1.0 removed `nvim-treesitter.configs` module — `nvim-treesitter.lua` uses pcall for compat.
- **C++ treesitter textobjects**: `#make-range!` directives can silently fail; `@function.outer` misses lambdas. mini.ai pattern-based `f`/`a` is more reliable for C++.
