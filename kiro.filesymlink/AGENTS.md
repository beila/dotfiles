# kiro — Context for AI Agent

`kiro.filesymlink/` — individual files symlinked into `~/.kiro/` by `script/bootstrap`.

## Agents (`agents/*.json`)

These files are copied, not linked. AIM writes a new `AIM_CREDS_AGENT_INJECTION` value into each agent file at each Kiro launch. Through a link, that write put a "rotate token" commit into the repository many times an hour. `script/bin/kiro-agent-split` keeps `~/.kiro/agents/*.json` as regular files (mode 600):

- `extract` (`sync.pre-snapshot`) copies live edits into the tracked file. The tracked token stays fixed, and the home directory becomes a literal `$HOME`. The edits are textual, so the AIM/Jackson formatting stays.
- `apply` (`sync.post-update`, and `script/bootstrap` instead of a link) writes the tracked file to the live file with the live token and the absolute home directory. It runs the extract step first, so it never discards a live edit.
- A per-file state copy under `${XDG_STATE_HOME:-~/.local/state}/kiro-agent-split/` is the base of a 3-way merge (`git merge-file`) when both sides changed. On a conflict both files stay unchanged, and the live side is saved as `<state>.live`. Run `kiro-agent-split resolve tracked` (discard the live edit) or `resolve live` (the live edit becomes the tracked file); or merge it by hand, remove it, and run `apply`. `extract` reports a conflict but exits 0: it is the `sync.pre-snapshot` hook, the tracked file stays unchanged, and on electra on 2026-11-02 its failure stopped every `.dotfiles` sync. `apply` (the post-update hook) still fails and notifies.
- The candidate from the live file takes the token values of the state copy before the comparison. Before 2026-11-02 it took the values of the tracked file. Then a received tracked file with another fixed token turned a token-only live change into a false conflict.
- A live link from an older setup becomes a regular file at the first run. Test: `bash script/test_kiro-agent-split.sh`.

Edit either the tracked file or the live file; the next sync copies the change to the other side. Other injected entries (for example the toolbox `artifactory-mcp` server) are not ephemeral and are tracked.

- `default.json` — MCP TTS server, `autoAllowReadonly`.
- `no-mcp.json` — no MCP servers; used by `bin/commit-msg` to avoid orphaned MCP processes.
- `builder.json` — local override of the AmazonBuilderCoreAIAgents `builder` agent: adds the TTS MCP server, narrowed `execute_bash` allowlist for read-only operations, and an `fs_write:*AGENTS.md` permission so Kiro can edit AGENTS.md without prompting. Legacy Kiro v2 executes `postToolUse` commands but discards their output, so the `fs_write` hook stores prose findings by working directory and `userPromptSubmit` injects and consumes them on the next prompt; a later clean prose write clears stale findings. `agentSpawn` still publishes AIM metrics. When moving to Kiro CLI 3 hooks, replace this queue with a standalone agent-action hook rather than keeping both.

## Settings

- `settings/cli.json` — default agent: `builder`; default model: `claude-opus-5`.

## Skills (`skills/`)

Shared-skill symlinks: each entry points repo-relatively at `../../../.agents/skills/<name>` (the cross-tool skill store used by Claude via `claude.symlink/skills`). Bootstrap's `*.filesymlink` walk materializes them per-file under `~/.kiro/skills/<name>/…` (it follows symlinks with `find -L`). `~/.kiro/skills/artifactory-design` is NOT ours — it's installed/managed by artifactory-mcp (`.managed-by-artifactory-mcp` marker); leave it alone.

## Steering files

`~/.kiro/steering/` symlinks pull from two roots (bootstrap walks every `*.filesymlink/` it finds at `-maxdepth 3`):

- `kiro.filesymlink/steering/instructions.md` — canonical, always-loaded instruction set (Korean-TTS rule, no-sudo, fast-tools rule). Root AGENTS.md's "Agent Instructions" section just points here.
  At session start, these instructions also direct all three clients to read
  `~/.dotfiles/work-dotfiles/agent-instructions.md` when it exists. Workplace
  guidance stays in the companion repository.
  All agents use `~/.dotfiles/bin/clipboard-bridge` for clipboard requests,
  including the command copied for manual `sudo` execution. The same command
  reaches the workstation clipboard in a `jc` session. Instructions prohibit
  alternative clipboard tools and require reporting bridge failures.
  For web previews in `jc`, all three agents bind the remote service to
  `127.0.0.1` and use `~/.dotfiles/bin/jc-preview PORT` to get the
  workstation URL for Firefox.
- `work-dotfiles/kiro.filesymlink/steering/amazon-builder-context-do-not-delete.md` — Amazon-internal SDE context (Brazil/CRUX/Apollo/…); kept in work-dotfiles so the public repo stays employer-agnostic.
- `work-dotfiles/kiro.filesymlink/steering/amazon-production-safety-do-not-delete.md` — AWS production-safety rules; same rationale.
- `work-dotfiles/kiro.filesymlink/steering/amazon-autosde-before-cr.md` — the AutoSDE pre-CR review loop. Claude also includes it from `~/.claude/CLAUDE.md`. Codex cannot include it (its `AGENTS.md` is the public `instructions.md`), so Codex learns the loop from the block message of `work-dotfiles/agent-hooks/autosde-cr-gate`, which runs as a `PreToolUse`/`preToolUse` Bash hook in Claude, Codex, and the Kiro `builder` and `default` agents.

## Global Claude instructions

`~/.claude/CLAUDE.md` is auto-loaded into every Claude Code session regardless of project. It just `@`-references the three steering files above. On machines without the work-dotfiles checkout, those `@`-references resolve to nothing — Claude Code handles missing referenced files quietly.

## Global Codex instructions

`~/.codex` is a symlink to `private-dotfiles/codex.symlink/`, like the `~/.claude` link. Its `AGENTS.md` links to `kiro.filesymlink/steering/instructions.md`, so all three agents load the canonical instructions.
The canonical instructions also load the optional workplace instructions
described above.

`hooks.json` calls `~/.claude/hooks/bash-gate.py` with `BASH_GATE_CLIENT=codex` on Bash `PreToolUse` and `PermissionRequest`. The gate has zero custom rules and silently defers both events to Codex. The shared prose checker still runs after writes.

Codex has no `say_ko` MCP or Stop-hook TTS. The rule-4 fallback (`요약:` paragraph) still applies but is text-only there. See `private-dotfiles/AGENTS.md` for tracked and ignored files in `codex.symlink/`.

## TTS bin

- `kiro.filesymlink/bin/kiro-response` — TTS fallback for kiro chat output.
- `bin/mcp-tts` — MCP server exposing `say` / `say_ko` tools to Kiro/Claude. See `bin/AGENTS.md`.
