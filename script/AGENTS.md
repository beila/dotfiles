# script — Context for AI Agent

`~/.dotfiles/script/`. Periodic-job scripts (sync, updatedb, flake-update, battery-notify) plus a few one-off helpers. Logging and notifications live in `script/logger/` — see `script/logger/AGENTS.md`.

Most jobs are scheduled via `dotfiles.schedule` (see `home-manager.configsymlink/AGENTS.md`); the backend is systemd-user where available and cron elsewhere.

## Sync scripts

`script/lib/repo-markers` finds indexed `.jj` and `.git` paths and applies the exclusions for both commands. `sync_all` groups these paths by working copy. `bin/disk-cleanup` groups linked jj workspaces by their `.jj/repo` directory and Git worktrees by their object directory. It runs `jj util gc` for a Git store with one detected jj repository. Plain Git stores and stores with multiple independent jj repositories use `git gc --auto --no-prune`.

- **`sync_all`** — run by the `sync-repos` schedule. Iterates `.jj`/`.git` markers under `$HOME` from plocate, filters noise paths (`.cache`, `.cargo`, `.local/state`, `.local/share/Trash`, `.nix-profile`, `node_modules`, and Brazil workspace build output: any path under `<ws>/build/` where `<ws>/packageInfo` exists — `copy-build` packages copy their `.jj` there without the Git store, so jj cannot load the copy, and every run logged `REPO-LOAD-FAIL` for it from 2026-11-16), and **deduplicates by `jj --ignore-working-copy root` / `git top-level`** so discovery cannot snapshot an actively changing working copy and monorepos with many submodule markers trigger `sync_repo` once per underlying repo root (not once per marker). Logs via `script/logger/log.sh` with tag `sync_all`: INFO lines for START + discovery count; ERROR summary + non-zero exit when any per-repo sync fails. Workspaces of the same repo are still iterated separately (each has its own `jj root`), which is intentional — each workspace has its own `@` to sync; sync_repo's flock then serializes them on the shared `jj git root` so they don't race the shared op log. `script/test_sync_all.sh` covers discovery, failures, and low-disk notifications.
- **`sync_repo`** — per-repo. `sync.enabled = false` is a silent repository-level kill switch, checked with `--ignore-working-copy` before any command can snapshot or commit the working copy. Two locks are keyed on `jj git root` (the shared `.git` path), NOT `jj root`: `/tmp/sync_repo_job_<git-root>.lock` is held for the whole run and prevents duplicate sync jobs, while `/tmp/sync_repo_<git-root>.lock` is shared with interactive `jj` and held only for local jj/ref work. Snapshot prep: single `jj log -r @` resolves `PUSH_REV` atomically; runs `jj new` on non-empty OR empty-merge `@`, then `commit-msg` for description. `LOG_CONTEXT` is path-relative-to-home with `/`→`-`, so workspace-name collisions don't pile into the same log file. **Both `sync_all` and `sync_repo` `unset LOG_ROOT LOG_REL_BASE LOG_NOTIFY_DEDUP_DIR` before sourcing log.sh** to land logs in `~/.local/state/logs/` instead of `~/hjdocs/logs/` (avoids self-referential race with the repo it's syncing). Test harnesses opt out via `SYNC_LOG_ROOT_KEEP=1`. **Repository hooks**: the optional jj config keys `sync.pre-snapshot` (before the first working-copy snapshot) and `sync.post-update` (at the end, after fetch/rebase) each hold one shell command. `sync_repo` runs it with `sh -c` in the workspace root, with the local-state lock held (`JJ_SERIALIZED_LOCK_HELD=1`, lock fds closed in the child) and the usual command timeout. A pre-snapshot failure stops the run before any snapshot or bookmark push. A post-update failure returns a nonzero status after completed pushes. Repo-specific logic belongs in the hook command, not in `sync_repo` (example: `private-dotfiles` `claude.symlink/settings-split`). A file that one machine stops tracking while another machine has an unpushed edit to it causes a modify/delete `REBASE-CONFLICT` that no `.gitattributes` driver resolves; the hook must handle such migrations. **Home-directory templates**: `script/bin/home-template capture` runs after `sync.pre-snapshot` and `render` before `sync.post-update` (see "Home-directory templates" below).
- **`jj-fix-churn [-d DAYS] [-m MIN_OPS] [REPO...]`** — lists files that `jj fix` rewrote in at least MIN_OPS fix operations of the last DAYS days (default 7 days, 3 operations), from `jj op show --summary` of each fix operation. Without REPO it checks every jj repo in the plocate database. Read-only (`--ignore-working-copy`). The former `generalize-paths` fix tool is gone (see "Home-directory templates"), so the tool now mainly finds files that it rewrote in the past. Such a file may still contain a literal `$HOME` that its program cannot expand; restore the absolute path, and the next `home-template capture` converts the file.
- **`kiro-agent-split extract|apply|resolve tracked|live`** — keeps the AIM token of the Kiro agent files out of commits. `~/.kiro/agents/*.json` are regular files; the tracked copies in `kiro.filesymlink/agents/` keep a fixed `AIM_CREDS_AGENT_INJECTION` value. `private-dotfiles/jj/user.toml` runs `extract` as `sync.pre-snapshot` and `apply` as `sync.post-update` for `~/.dotfiles` (and cancels both for the nested `work-dotfiles`); `script/bootstrap` runs `apply` instead of linking those files. See `kiro.filesymlink/AGENTS.md`. Test: `bash script/test_kiro-agent-split.sh`.
- **`agent-fallback`** — shared unattended agent runner. The caller passes
  the repository working directory, prompt file, output directory, task name,
  final failure message, stable log context, skipped agents, and prior
  validation errors. The runner resolves current Toolbox registrations, then
  tries Codex → Claude → Kiro until one process succeeds.
  Codex receives `--skip-git-repo-check` when the supplied working directory
  has `.jj` and no Git repository, so detached Jujutsu repair workspaces can
  run. An agent sandbox can leave an empty `.git` mount point there. Only a
  `.git` file or a `.git` directory with `HEAD` counts as a Git repository.
  Both execution modes retain their existing approval and sandbox settings.
  It writes each
  agent's result, console output, and standard error into the supplied output directory
  and prints only the selected agent name on standard output. Exit 75 means every
  remaining agent was unavailable because of authentication, rate limiting,
  missing executables, or a temporary service failure. Those cases log at
  WARN and never notify. Exhausted real failures log one aggregated ERROR via
  `script/logger/log.sh`; task-specific text is supplied by the caller.
  Successful output is scanned for a temporary-failure signature only when it
  is at most 4096 bytes, so a substantial successful report can discuss rate
  limiting without being rejected. Strong authentication failures in standard
  error, including expired Midway sessions and unavailable AWS credentials,
  are always treated as deferred even when the process exits successfully and
  emits a large banner or prompt transcript. Authentication diagnostics passed
  back as prior caller validation errors are filtered the same way. Like
  `sync_repo`, the runner unsets
  inherited `LOG_ROOT`, `LOG_REL_BASE`, and `LOG_NOTIFY_DEDUP_DIR`; tests can
  retain explicit temporary paths with `AGENT_FALLBACK_LOG_ROOT_KEEP=1`.
  `--report-error` and `--report-deferred` expose the same logger and
  notification path to callers with non-agent failures. The default
  notification deduplication window is ten years because contexts are
  operation-specific (for example, an Instapaper bookmark ID); volatile IDs
  inside messages are still normalized by `log.sh`. Test harness:
  `script/test_agent-fallback.sh`.
- **`jj-serialized`** — Home Manager installs `script/bin/jj-serialized` as `~/.nix-profile/bin/jj`, with the real `pkgs.jujutsu` binary injected through `$JJ_REAL_EXECUTABLE`.
  By default, every jj command inside a repository takes `/tmp/sync_repo_<git-root>.lock`, the local-state lock used during `sync_repo`'s jj and ref phases.
  Network fetch and push hold only the separate job lock, so interactive jj remains available.
  Commands in different repositories remain concurrent.
  For interactive `log`, `diff`, `show`, `status`, and the other built-in views listed in the wrapper, jj takes the working-copy snapshot under the local lock. The view runs at the resulting operation ID after `flock` exits. Leaving the pager open therefore lets another workspace or sync job acquire the same lock. An explicit `--at-operation` selects the operation used for the view. Custom commands and writes use the full command lock.
  `-R` and `--repository` are parsed so commands launched outside a checkout still lock the target.
  `flock --close` keeps the descriptor out of jj, SSH, and telemetry children.
  While `sync_repo` owns the local lock, it exports `JJ_SERIALIZED_LOCK_HELD=1` so nested jj calls bypass the wrapper.
  `JJ_SERIALIZED_READ_ONLY=1` is a second explicit bypass for callers that guarantee an operation-pinned read-only command.
  The shell and Neovim fzf jj pickers use it with operation-pinned reads so initial producers, reloads, and previews cannot deadlock each other on the external lock.
  Tests: `bash script/test_jj-serialized.sh` and `bash script/test_jj-serialized-pager.sh`. The pager test opens file history in a real terminal and adds a linked workspace while the pager stays open.
- **`test_sync_repo.sh`** — covers local-ahead push, divergence rebase, REBASE-CONFLICT (incl. snapshot-first guarantee — snapshot lands even when bookmark sync bails), timeout guard with fake-ssh stub, snapshot-only and bookmark-only flows, non-default-workspace skipping local-bookmark snapshots, unchanged snapshot call counts (one discovery, zero pushes), direct creation of missing snapshot refs, malformed `sync.remote-bookmark`, non-jj-repo skip, corrupted-store REPO-LOAD-FAIL (deleted git object → ERROR + exit 1, no push attempts), the gitfarm-style "no-description rejection" regression, and a blocked-network concurrency case proving the local lock is released while the whole-run job lock still rejects a second sync. Stubs `hostname` / `hostnamectl` for deterministic ref names; stubs claude/kiro-cli/ollama so commit-msg falls through to the file-list fallback.
- **`test_sync_repo_rebase_attrs.sh`** — tests attribute-based resolution in older local commits. Two local event commits and an unrelated tip must rebase onto a remote event, preserve every event, and reach the remote without conflicts in the rebased history. An unresolved intermediate conflict must leave the remote unchanged and restore the local history, even when both tips have identical file content. Both bookmark sync modes also verify that an immutable-commit failure preserves history and includes the actual jj error and full standard error in the log.
- **`test_sync_repo_interruptions.sh`** — sends TERM and HUP during a repository hook. Checks the signal exit status, retained diagnostics, and released locks. `sync_repo` records `INTERRUPTED` at ERROR with the signal and active phase before finalizing its log. Signal handling starts before the local-state lock is acquired. Previously, interruption before any ERROR discarded the repository log and left only `sync_all`'s numeric exit status.

### `sync_repo` design

**Independent flows driven by jj config** — all keys optional, set per-repo via `jj config set --repo`:

- `sync.snapshot-url = "git@server:repo.git"` — snapshot path: per-host workspace + bookmark snapshots pushed via raw `git push <URL>` (delete+push since gitfarm rejects `--force`). URL-direct push doesn't update `refs/remotes/<remote>/*`, so jj never imports these as remote bookmarks. The same URL also carries the repository shell history (see "Repository history sync" below).
- `sync.repo-history = false` — do not share the zsh repository history of this repo. Sharing is on by default when `sync.snapshot-url` is set.
- `sync.repo-history-exclude = "<Perl regex>"` — commands that match are not exported. The default is `(?i)(passw|secret|token|api[_-]?key|authorization:|bearer\s|private[_-]?key)`. An empty value disables the filter. An invalid regex logs `BAD-CONFIG` and skips the push.
- `sync.remote-bookmark = "BOOKMARK@REMOTE"` (e.g. `main@backup`) — bookmark-sync path: raw Git discovers and fetches only `refs/heads/BOOKMARK` by URL without writing refs/FETCH_HEAD; a short locked phase updates `refs/remotes/REMOTE/BOOKMARK`, runs `jj git import`, and reconciles ancestry. Push uses the prepared immutable commit ID through raw Git, followed by another short locked tracking-ref import.

- `sync.bookmarks = "BOOKMARK@REMOTE ..."` (e.g. `"main@backup build@backup"`, processed in that order) — listed-bookmark path: each bookmark is synced as it is and never moved to `@-`. Transport matches the bookmark-sync path (raw Git fetch by URL unlocked; tracking-ref update + `jj git import` + `jj bookmark track` locked). Reconcile per bookmark: missing locally → created from the remote; remote ahead → `FAST-FORWARD`; local ahead → push; diverged and every remote-only commit (`L..R`) is a predecessor of a local commit in `jj evolog -r R..L` → `REWRITTEN`: this machine rewrote the pushed commits (`jj rebase -B`, `jj split`, `jj describe`), so L replaces R. It is a delete+push because gitfarm rejects force pushes, with a fresh `ls-remote` lease check just before. A rebase here would stack the new commits on their old versions and duplicate every change; commits from another machine are never local predecessors, so they still go to the rebase. Other divergence → a merge probe (`jj --at-op @ --no-integrate-operation new L R`) and, when clean, `jj rebase -s roots(R..L) -d R`, which also moves descendants such as `@`. `resolve-by-attrs` runs on a conflicted probe and on each conflicted rebased commit (oldest first). A probe conflict that remains logs `REBASE-CONFLICT` and leaves the bookmark at the local commit. A rebase that still leaves conflicted commits is rewound with `jj op restore`. The rebased tip is found as `change_id(L) & R+::`, because R can hold an older commit of the same change. A bookmark that jj import left conflicted keeps its non-remote side. Before a push, remaining commits without a description in `R..L` (for a new bookmark: `::L ~ ::remote_bookmarks()`) skip that bookmark with `SKIP-PUSH … commits without description` at ERROR. Listed reconciliation runs before `prepare_bookmark_sync`, because a rebase can rewrite `@-`. An entry equal to `sync.remote-bookmark`, a duplicate, or one without `@` is `BAD-CONFIG`. The `@` working-copy commit is still made, as with the other keys.

All bookmark and repository-history fetches pass `--no-recurse-submodules`.
Sync transfers the parent repository and its recorded submodule commit IDs;
submodule repositories are managed separately. This option applies only to
these fetches and overrides configured recursion. Without it, a missing local
submodule repository can fail an otherwise valid parent fetch, as happened for
IgnitionX's `tests/integration-tests/webassembly` on 2026-11-10.
`bash script/test_sync_repo_submodules.sh` reproduces that error and covers both
bookmark modes with default and explicitly enabled recursion.

When the divergent local history includes immutable commits and mutable
descendants, listed reconciliation rebases only the mutable roots. It retains
the local immutable heads as additional parents alongside the remote tip.
An empty integration commit thus becomes a merge without rewriting upstream
history or changing its change ID. The merge probe and conflict checks still
apply. `script/test_sync_repo_rebase_attrs.sh` covers this case and verifies both
parents, the empty commit, its description, and the preserved changes.

Transport imports use `git.abandon-unreachable-commits=false` for that command.
Updating a remote bookmark must not implicitly abandon its old target and rebase
dependent commits. On 2026-11-05, publishing a rewritten IgnitionX `main` caused
that default import behavior to rewrite 25 descendants; later merge probes exposed
both versions as divergent changes. Fetch and post-push imports now preserve
history for explicit reconciliation. Snapshot-ref cleanup retains its separate
import behavior. `script/test_sync_repo_rebase_attrs.sh` verifies that fetching
or publishing a rewritten ancestor preserves both local and remote dependent
branches and the visible history.

Both bookmark modes create the merge probe with `--at-op @ --no-integrate-operation`.
Within that detached operation, `@` names the merge. Attribute resolution creates
further detached operations. The live working copy retains edits made during the
probe, concurrent revisions stay visible, and abandoned remote ancestors stay hidden.
`script/test_sync_repo_probe.sh` exercises both modes through a local bare remote.
`script/test_sync_repo_hidden_history.sh` checks two consecutive failed syncs in
each mode and verifies the visible history, bookmarks, working copy, and remote.

Rewrite detection excludes empty intermediate merge commits from its predecessor
check. A refactor can remove such a merge without creating a successor for it.
The remote tip still requires a local successor, including when it is an empty
merge. Nonempty merges and ordinary commits also require successors. On
2026-11-06, an obsolete empty ARM integration merge prevented detection of
IgnitionX's rewritten `bitt` history and caused repeated `REBASE-CONFLICT` errors.
`script/test_sync_repo_rewrites.sh` covers the removed merge and verifies that
remote tips and merges with content remain protected. Moving changes out of a
listed bookmark into separate branches still requires a reviewed, coordinated
bookmark update; the detector does not infer that update from unrelated branches.
The same repair published the reorganized `build` bookmark after checking its
previous changes in `bitt`'s rewrite history. Both local and remote tips were saved
under `electra/sync-recovery-20261106/` before either shared bookmark changed.

An empty nested `.git` directory can hide tracked files from jj while they remain on disk.
In hjdocs, `jj workspace update-stale` recorded 7,518 such deletions during a local Codex session.
After the workspace update, `sync_repo` checks the Git tree differences for `@` and its immediate parents under the local-state lock.
It examines only paths marked as deleted. A file still present beneath an empty nested marker stops the run before description or publication.
`SNAPSHOT-FAIL` identifies the marker and an affected path. Once the marker clears, jj takes a fresh snapshot using the repository's tracking rules.
Actual removals and directories managed by nested repositories remain eligible for sync.
If another command already finalized the deletion, the live marker also blocks publication of that parent.
Review such a parent before the marker clears. Its history alone cannot identify a phantom deletion.

Under the local-state lock, `jj log -r @` takes the required working-copy snapshot and reads its commit ID, change ID and parents together.
Its size-limit warnings produce `REFUSED-SNAPSHOT` for the skipped files.
`jj new` requires the checked commit at `@`. If its own snapshot includes a concurrent edit to the same change, `sync_repo` checks that version and retries once. A switch to another change stops the snapshot.
If the resulting parent is nonempty and undescribed, `commit-msg` reads its exact commit ID. `jj describe` checks that the commit is still the workspace parent.
An unrecovered failure during snapshot preparation logs `SNAPSHOT-FAIL` at ERROR and exits 1 before remote discovery or transfer.
An interrupted `jj describe` can leave two versions of the saved change. A workspace backup selects the version at the working-copy parent, including rewrites from describing its ancestors.
If the parent has moved, the saved change must identify one commit before transfer can start.
Both bookmark modes use `jj --ignore-working-copy git remote list` to read the configured remote names.
A missing remote produces an INFO skip. A failed list or URL lookup produces `REMOTE-LIST-FAIL`.
Run `bash script/test_sync_repo_snapshot.sh` for empty-marker recovery, locked indexes, concurrent edits, divergent snapshots and remote discovery.

**With no push target configured**, the health check and `jj workspace update-stale` still precede the required snapshot.
`snapshot_at_to_push_rev` finalizes WIP and `step_describe_local_chain` handles older descriptions before `NO-SYNC-CONFIG` at INFO and exit 0.
The timer can therefore invoke `bin/commit-msg` in dirty local-only repos found by `sync_all` under `$HOME`.
`home-template capture` can untrack files and edit `.gitignore`, so only repos with a configured push target run it.

**Snapshot-first ordering**: `prepare_snapshot_refs` captures the workspace and local-bookmark commit IDs under the local lock; `push_prepared_snapshots` pushes them after releasing it and always before fetched refs are imported or reconciliation starts. Thus the captured `@-` lands before any rebase / merge probe / bookmark advance can disturb it. On `REBASE-CONFLICT`, `handle_diverged` sets `SYNC_CONFLICT=1` and `step_rebase_local_chain` skips its own rebase — otherwise the working copy would silently re-acquire conflict markers and `@-` would diverge from the snapshot.

**Description gating**: `step_describe_local_chain` runs after the snapshot and before any push. It walks the local-only mutable chain (`<bookmark>@<remote>..@-`, falling back to `@-` when no remote bookmark is configured) and runs `bin/commit-msg` against any commit with `!description && !empty`. It addresses each commit by commit ID, children first: a divergent change ID resolves to several commits, and `jj describe <change-id>` failed on it in hjdocs for weeks. Servers like gitfarm reject pushes that contain undescribed commits ("Won't push commit X since it has no description"), and `snapshot_at_to_push_rev` only describes the working copy — older mid-chain commits left undescribed by interactive `jj split` / agent edits / etc. would otherwise reach the push and fail. Logs `DESCRIBE-OK` (info) per fixed commit; `DESCRIBE-FAIL` (warn) if commit-msg or `jj describe` fails (push will then fail loudly with the server's message rather than silently skipping the commit).

**Bookmark-sync reconcile** (`prepare_bookmark_sync`): explicit four-way ancestry between `@-` and imported `BOOKMARK@REMOTE`. Equal → `SKIP`. Local-ancestor → `FAST-FORWARD`, no push (`step_rebase_local_chain` moves mutable commits onto the new tip). Remote-ancestor → set transient local `BOOKMARK` at `@-`, track the remote bookmark, and queue `@-`'s immutable commit ID for raw Git push. Diverged → the existing 3-way merge probe / `.gitattributes` auto-resolve / linear-rebase flow, then queue the rebased commit ID. New-remote queues `@-` without requiring jj-version-specific `--allow-new`. `push_prepared_bookmark` runs unlocked with a normal non-force push, so remote movement is rejected as non-fast-forward; `finalize_bookmark_push` briefly reacquires the lock to update/import the tracking ref. Fetch failure skips reconciliation and push with `SKIP-PUSH <bm>: fetch failed`.

After a divergent rebase, attribute-based resolution visits every conflicted local commit from oldest to newest. Each resolution rebases its descendants, so the resolver selects each change again within the current local chain. Any remaining conflict restores the operation from before the rebase and skips the push.

**Snapshot push** (`prepare_snapshot_refs` + `load_snapshot_remote_refs` + `push_prepared_snapshots`): the locked preparation phase resolves the active workspace's `PUSH_REV` and all eligible local bookmarks to immutable Git commit IDs. After unlocking, one `git ls-remote --heads <URL> refs/heads/<MACHINE_NAME>/*` loads every existing host snapshot before any push. Unchanged refs make no push call, missing refs use one direct push, and changed existing refs use delete+push because gitfarm rejects `--force`. **Local-bookmark snapshots run only in the default workspace**; each workspace's own snapshot still runs regardless of name.

**Repository history sync** (`script/lib/sync-repo-history.sh`): shares `zsh/repo-history` records between hosts through `sync.snapshot-url`. `sync_repo` retains the preparation and network call order, while the module owns the record format, filtering, Git objects, recovery, and remote cache. Git notes are not used. Notes would put all hosts on one ref, and gitfarm's delete+push could then lose the records of a host in a race. Also, `cat_sort_uniq` merges by line, which breaks NUL-framed and multiline records.

- One writer per ref. Each host writes only `refs/heads/<MACHINE>/_repo-history`: a commit chain whose tree has one `history` blob. Each push is a normal fast-forward. A non-fast-forward rejection means that two hosts use the same `MACHINE_NAME`, so it is logged as an error and delete+push is not used.
- `prepare_repo_history` runs under the local lock. It computes the history path with the same rule as `_repo_history_resolve` in `zsh/repo-history/00-core.zsh`, and reads the jj config values, so the network phase never calls jj. Change the two copies of the path rule together.
- Export: the local file is copied up to its last complete four-field record, filtered by `sync.repo-history-exclude`, then hashed. If the blob is the same as `<remote tip>:history`, there is no commit and no push. The commit uses the jj `user.*` identity and the message `repo-history: <MACHINE>`, because gitfarm rejects commits without a description.
- `refs/repo-history/self` keeps the last pushed commit, which is the next parent, safe from git gc. jj does not import this ref.
- Recovery: if the remote tip is not `refs/repo-history/self` (new clone, deleted state, or a shared `MACHINE_NAME`), the remote blob is fetched first. Its records that are missing from the local file are appended with one `syswrite` per record, so an O_APPEND write from a shell cannot go into the middle of a record. The next push therefore loses no records. Logs `REPO-HISTORY-RESTORED` (INFO) or `REPO-HISTORY-DIVERGED` (WARN).
- Fetch: the snapshot `ls-remote` call also lists `refs/heads/*/_repo-history`, so no network call is added. For each other host whose tip is not in `<host>.tip`, the ref is fetched with `--no-write-fetch-head` and no destination ref. The blob is written to `<history>.remote/<host>.history` through a temp file and `mv`. A copy whose remote ref is gone is removed. Host names that contain `/` or start with `.` are not used.
- Merge: the Ctrl-R widget merges the local file and the copies each time it opens (see `zsh/AGENTS.md`).
- Delay: records from other hosts appear only after both hosts have run `sync_repo`.

**Hang prevention and pack cleanup**: metadata network calls use `timeout_cmd` (`SYNC_REPO_CMD_TIMEOUT=60s` default). Git object fetches and pushes use `transfer_cmd` (`SYNC_REPO_TRANSFER_TIMEOUT=900s` default). Raw pushes use a temporary bare Git transport with the repository object directory as an alternate. Therefore, pushes cannot create or delete local remote-tracking refs when the target URL matches a configured remote. Replacing an existing snapshot or rewritten bookmark first uses one atomic `--force-with-lease` update. This avoids a remote-ref deletion window: a concurrent jj import can abandon snapshot-backed history when Git temporarily deletes the ref. Servers such as gitfarm that reject force updates use the delete+push fallback while the shared local jj lock is held. `GIT_SSH_COMMAND` sets `ConnectTimeout=10`, `ServerAliveInterval=15`, `ServerAliveCountMax=3`, and `BatchMode=yes` so stalled SSH dies fast and never prompts. When a transfer times out, `transfer_cmd` removes only new, unopened `tmp_pack_*` files. The temporary push repository is removed at exit. Before synchronization, `sync_repo` also removes unopened `tmp_pack_*` files older than `SYNC_REPO_TMP_PACK_MAX_AGE_MINUTES` (1440 by default). Cleanup is skipped when `fuser` is unavailable or reports an inspection error. `sync_repo` logs `TMP-PACK-CLEANUP` with the file count and allocated bytes.

When an atomic push exits unsuccessfully, one bounded `ls-remote` call checks
the exact destination ref. If its commit matches the requested commit, sync
logs `PUSH-VERIFIED` at INFO and accepts the result. The failed response is
retained as `PUSH-RESPONSE` at DEBUG. A missing or different ref, failed query,
or query timeout retains the original failure handling. Successful pushes
require no extra query. This handles the 2026-11-10 IgnitionX `taygeta/build`
response that reported a forced update and then exited 1 despite storing it.
`bash script/test_sync_repo_push_verification.sh` covers verified updates,
rejections, concurrent changes, failed and timed-out queries, exact ref
matching, the policy-rejection fallback, and pack-size notifications.

When a push reports `pack exceeds maximum allowed size`, `sync_repo` logs
an ERROR for each affected ref. It sends one notification per host, local
repository, and destination URL during the next 24 hours, even when the ref
or commit changes. Set `SYNC_PACK_SIZE_DEDUP_WINDOW` to change the interval
in seconds. An explicit `LOG_NOTIFY_DEDUP_WINDOW` supplies the default for
that setting. A zero interval sends every notification.

`sync_repo` logs every `REBASE-CONFLICT` at ERROR. By default,
the first occurrence sends one notification per repository, remote, bookmark,
and exact conflict report. A change to either commit ID or the reported files
or changes sends a fresh notification. Set `SYNC_REBASE_CONFLICT_DEDUP_WINDOW`
to a number of seconds for periodic reminders or to `0` to send every alert.
The default is `once` unless the caller sets `LOG_NOTIFY_DEDUP_WINDOW`.

**Event logging** via `script/logger/log.sh`: `FETCH-OK`, `PUSH-OK`, `FAST-FORWARD`, `REWRITTEN`, `SKIP`, `SKIP-PUSH` (fetch-failed), `NO-SYNC-CONFIG`, `START` at INFO; `NETWORK-ERR`, `TIMEOUT`, `BENIGN-DEL`, `TRACKING-REF-RACE`, `SKIP-PUSH` (delete-failed) at WARN/DEBUG (transient, not notified); `OTHER-ERR`, `REBASE-CONFLICT`, `BAD-CONFIG`, `REFUSED-SNAPSHOT` (working-copy file >`snapshot.max-new-file-size`, silently bypasses sync — message lists the offending paths; the condition persists, so its notification dedup window is `$SYNC_REFUSED_SNAPSHOT_DEDUP_WINDOW`, default 1 day, instead of the 6-hour default; prefer raising a scoped `snapshot.max-new-file-size` in jj user config, because the `jj config set --repo` that jj's hint suggests shadows it), `REPO-LOAD-FAIL`, `LOW-DISK`, `SKIP-PUSH` (commit to push has a conflict), `REMOTE-IMPORT-FAIL`, `REMOTE-LIST-FAIL` at ERROR (notified); `SNAPSHOT-REF-CLEANUP` at INFO; `REBASE-PROBE-FAIL`, `REBASE-FAIL` at CRITICAL (notified). `classify_cmd` routes failures to `NETWORK-ERR` / `OTHER-ERR` / `BENIGN-DEL` based on stderr patterns. The `NETWORK-ERR` pattern includes gitfarm's transient markers — `Another user is currently pushing` (repo locked by concurrent receive-pack) and `fine to retry your request` (gitfarm's internal-error banner ends with "In most cases, it's fine to retry your request."); GitHub server failures (`Internal Server Error`, `Bad Gateway`, `Service Unavailable`, `Gateway Timeout`, printed with a request ID) are also transient. Permanent gitfarm rejections (no-description, GuardRails) use different wording and stay `OTHER-ERR`. `TRANSIENT_ERR_RE` holds the one pattern that `classify_cmd` and `try_atomic_force_replace` share. **Stderr capture for failed calls**: `_summarize_stderr` strips `remote: ` prefixes and blank lines, then joins the first 4 informative lines with `|` for the WARN/ERROR summary line. The full stderr is also folded into the structured log file at DEBUG (`STDERR-BEGIN`/`STDERR-END` envelope).

**Non-jj repos**: silently skipped (`jj root || exit 0`). No log file, no notification. Various build-tool checkouts and toolbox dirs sit under `$HOME` and would otherwise be picked up by `sync_all`'s plocate iteration; jj is the explicit opt-in (`jj git init --colocate`).

**Lock-fd inheritance** (`run_without_lock`): the whole-run job lock lives on fd 9 and the local-state lock on fd 8. Bash does not mark either descriptor close-on-exec, so a daemonizing child could otherwise retain a lock forever. `run_without_lock` closes both descriptors (`8>&- 9>&-`) around LLM and network children; the parent retains the job lock and, during local phases, the local lock. The nonblocking job-lock failure names holders via `fuser`, so leaked owners remain diagnosable.

**Repo health gate** (`step_check_repo_health`): `jj root` succeeds even on a corrupted store (missing git object, unreadable index) because it only resolves the workspace path. Before the gate existed, such a repo sailed past the early checks and every index-loading jj call failed with stderr discarded — including `jj git remote list`, whose empty erroring output was misread as "remote not configured" (benign INFO skip). Net effect: INFO-only runs, log deleted by retention, **no Telegram notification and no snapshot backup, indefinitely**. The gate probes the index once before the local commit/describe steps (`jj log -r @ --no-graph --ignore-working-copy -T '""'` — `--ignore-working-copy` keeps it read-only), and on failure logs `REPO-LOAD-FAIL` at ERROR (summary via `_summarize_stderr`, full stderr at DEBUG) and exits 1 so `sync_all` also counts the repo as failed.

**Imported snapshot refs** (`step_forget_snapshot_tracking_refs`): when a git remote has the same URL as `sync.snapshot-url` (hjdocs `origin`), a `jj git fetch` or a push from before the temporary-bare-repo transport copies the snapshots to `refs/remotes/<remote>/<host>/*`. jj imports them as untracked remote bookmarks, which are immutable heads. In hjdocs this made about 3,800 local commits immutable (`DESCRIBE-FAIL`, failed rebases), and old snapshots kept earlier versions of rewritten commits visible as divergent changes. Each run removes `refs/remotes/<remote>/<host>/*` for this machine and for every `<host>` that has `<host>/_repo-history` or `<host>/default` under that remote, then runs `jj --ignore-working-copy git import` (`SNAPSHOT-REF-CLEANUP`, INFO). The snapshots on the server stay. A real bookmark named like `<host>/…` at the snapshot URL would also be removed locally; the snapshot namespace reserves those names.

**No conflicted push**: `queue_bookmark_push` and the listed-bookmark push refuse a commit to push that has a conflict (`SKIP-PUSH … the commit to push has a conflict`, ERROR, sets `SYNC_CONFLICT`). Older commits whose conflicts a later commit resolved are still pushed with `PUSH-HISTORY-CONFLICTS` (WARN): hjdocs has 80 such commits from 2026-10-09/10, and rewriting them is riskier than keeping them. In `private-dotfiles` on 2026-11-01, `handle_diverged` logged `REBASE-FAIL` but did not set `SYNC_CONFLICT`. `step_rebase_local_chain` then rebased the mutable part of the chain, jj recorded the conflicts in the commits, and the next run pushed them as "ahead". Now `REBASE-FAIL` sets `SYNC_CONFLICT`. `handle_diverged` also rewinds when a rebased commit below `@-` has a conflict, and `step_rebase_local_chain` rewinds (`jj op restore`) a rebase that adds a conflict.

**Rebase diagnostics**: both bookmark sync modes retain jj's standard error on a failed
rebase. `REBASE-FAIL` includes the first four informative lines, and the full
message is saved at DEBUG and forwarded to standard error. This identifies
immutable upstream commits that a divergent rebase cannot rewrite.

**Recovering a long divergence**: the linear rebase replays every local commit that the remote does not have. When both machines keep changing the same files during a long `REBASE-CONFLICT`, many local commits can conflict. Before 2026-11-04, only `@-` received `resolve-by-attrs`; resolution now visits every conflicted local commit. In `private-dotfiles`, a conflict on a plugin state file from 2026-11-03 13:22 grew to 100 local and 68 remote commits. The recovery on 2026-11-04 was a merge commit. Pause sync with `jj config set --repo sync.enabled false`. Then `jj new --no-edit @ main@backup` and resolve with `jj restore --from main@backup --into <merge> <paths>`. Take the remote side of runtime files, so the unpushed edits of the other machine apply on top without conflicts. Then run `jj new <merge>`, unset `sync.enabled`, and run `sync_repo` at once. The remote must still be an ancestor of the merge when `sync_repo` fetches. The first attempt failed because the other machine pushed in between, and the rebase replayed the whole chain again.

`resolve-by-attrs` reads the `.gitattributes` files of the working copy. A rule that a repository adds arrives on the other machine only with the rebase that needs it. Put rules that must work on the first rebase in the global `git.configsymlink/attributes`. `sync_all` syncs `~/.dotfiles` before nested repositories, so that file is current first. The `private-dotfiles` plugin store files, plugin registry templates, and the Codex session index have their rules there.

## plocate updatedb

`script/updatedb` — runs every 10min via `updatedb.timer` (`home.nix` `OnCalendar="*:0/10"`). Uses `log.sh`. Classifies failures (disk full / permission / read-only FS / generic) with actionable messages. Slow-run threshold `UPDATEDB_THRESHOLD=30s` (override via env) logs WARN + desktop popup. Test harness: `script/test_updatedb.sh` (20 assertions; fake `updatedb` binary via PATH).

## Flake update watchdog

`script/flake-update` — weekly `systemd.user.timers.flake-update` (Sun 03:00 + 2h `RandomizedDelaySec` + `Persistent=true` so suspended laptops catch up). Runs `nix flake update` then `home-manager build --impure --flake .` (NEVER `switch`).

Before each build, the job runs `disk-cleanup --reserve` on the Nix store filesystem. It waits for the cleanup target and reports a cleanup failure before starting a build that would lack space. The unchanged-input fast path skips this check.

Before preflight, the script appends the standard user, Nix daemon, and NixOS profile directories to the inherited `PATH`. This allows a cron host with a stale generated `PATH` to find `nix` and `home-manager`. Inherited entries stay first for explicit overrides and tests.

**Why**: nixos-unstable + home-manager unstable produce occasional breaking changes; running `home-manager switch` blind on update day means breakage shows up at the wrong moment. The watchdog finds it on a Sunday morning instead.

The watchdog pages once at ERROR when the update or build cannot connect to the local Nix daemon. The alert names the failed command and includes the socket error. If the build was interrupted, the configuration still needs validation. After the daemon recovers, run `FLAKE_UPDATE_DRY_RUN=1 ~/.dotfiles/script/flake-update` to check the current lock. Transient network failures during the update stay at WARN. Other update and build failures page at ERROR. The build summary includes specific errors such as exceptions and missing Python package metadata from builder output prefixed with `>`. If there is no specific error, the summary reports the first build failure. The watchdog saves the first 10 and last 40 lines from standard error at INFO.

**Home-manager news handling**: after a successful build, runs `home-manager news --flake . --impure` (the `--impure` is required because `bare-aliases.nix` uses impure builtins to read `/etc/hostname`) and pipes any unread items to `claude --print --tools "" --no-session-persistence` with a one-line classifier prompt (`BREAKING: <summary>` vs `OK`). 90s timeout (the previous 30s consistently hit `timeout(1)` exit 124 when invoked from a non-tty subshell). Only `BREAKING` escalates to ERROR notify; `OK` and unrecognised classifier output stay silent — pure-news flooding would defeat the whole "low-noise alert" goal. claude unavailable / `CLAUDECODE` set / Bedrock auth failure (`bedrock:InvokeModelWithResponseStream not authorized`) → silent INFO (news still goes to the persisted log file for grep).

Env: `FLAKE_UPDATE_DRY_RUN=1` skips the actual update and the unchanged-lock fast path, so it still runs build + news against the current inputs. `FLAKE_UPDATE_FLAKE_DIR` overrides the flake path.

The watchdog has caught real upstream breakage in production (e.g. nixpkgs reclassifying nvim plugins as unfree); when that happens, fix = add to `home.nix`'s `allowUnfreePredicate` allowlist.

`script/test_flake-update.sh` stubs `nix`, `home-manager`, and `claude` via `PATH`. The harness removes `CLAUDECODE` so it works from Claude Code, and verifies recovery from a stripped scheduler `PATH` through a fake Nix profile. It also checks unchanged-input dry runs, daemon connection failures during update and build, and a single notification for an underlying build error.

## Battery notify

`script/battery-notify` — systemd timer every 1min. While discharging, fires a staged set of OSDs (each stage subsumes the earlier ones — once stage N has fired, lower-numbered stages never re-fire within the same discharge cycle):

- `warn:30` — yellow `battery-osd`, once per discharge.
- `warn:20` — yellow `battery-osd` + `notify-send`, once per discharge.
- `warn:15` — yellow `battery-osd`, once per discharge.
- `crit:<n>` — red `battery-osd`, re-fires on every percent change while still ≤10% so the user keeps noticing the trend.

State file holds the last-fired stage tag (`warn:30` / `warn:20` / `warn:15` / `crit:<capacity>`); rank ordering means a jump from 50% straight to 12% skips warn:30/20 and fires warn:15 directly. Charging/full/unknown clears the state so the next discharge cycle restarts at warn:30. `battery-osd` accepts `--style {warn|critical}` (yellow / red).

Env-overridable for tests: `BATTERY_NOTIFY_BAT_DIR`, `BATTERY_NOTIFY_POWER_SUPPLY_DIR`, `BATTERY_NOTIFY_STATE_FILE`, `BATTERY_OSD_BIN`. Test harness: `script/test_battery-notify.sh` (66 assertions; fake sysfs + stubbed notify-send and battery-osd; sets `LOG_KEEP_THRESHOLD=DEBUG` so INFO/WARN log lines persist for assertions).

## Conflict auto-resolver (.gitattributes-driven)

`script/bin/resolve-by-attrs` — best-effort conflict resolution for colocated jj/git repos. Reads conflicted paths from `jj resolve --list -r REVSET` (defaults to `@`), looks up each path's `merge=<name>` attribute via `git check-attr` (which handles macros, hierarchy, negation, and `core.attributesFile`), then dispatches:

- `theirs` → `jj resolve --tool=:theirs` (jj built-in, side #2 wins)
- `ours` → `jj resolve --tool=:ours` (built-in, side #1 wins)
- `union` → emulated; concatenates left + right into output
- `text` / `binary` / unspecified / unset / set → leave alone
- anything else → look up `[merge.<name>] driver` in gitconfig; if defined, expand git's `%A %B %O %P %L %S %X %Y` placeholders and run it. `%S/%X/%Y` (revision labels) are substituted with `local`/`base`/`other` because jj has no equivalent — drivers like mergiraf that pass these along won't break.

Driver dispatch goes through a transient `[merge-tools.shim]` written to a temp toml and passed via `jj --config-file`. The shim seeds `$output` with `cat $left > $output` (not `cp`) because jj creates the placeholder files read-only and `cp` would preserve that mode, breaking drivers that try to write to `%A`. Driver rc≠0 means "couldn't fully resolve" — jj keeps the original first-class conflict, which is what we want (jj's conflict view is richer than text markers).

With `--at-operation OP`, the resolver prints the final detached operation ID. An unresolved probe conflict skips the rebase. After the real rebase, `sync_repo` calls the resolver on each conflicted local commit from oldest to newest. If a conflict remains, `jj op restore` rewinds the rebase.

Test harness: `script/test_resolve-by-attrs.sh` (32 assertions across 14 scenarios — theirs/ours/union/text/binary/custom-driver/unknown/mixed-batch/path-with-spaces/non-colocated/conflicted-`.gitattributes`/cwd-default/count-reporting).

## Home-directory templates

`script/bin/home-template` keeps this machine's absolute home directory out of pushed commits. It replaced the `generalize-paths` jj fix tool. That tool rewrote committed content to a literal `$HOME`, which programs that need an absolute path cannot expand, and programs then wrote the absolute path back on every run.

A text file `FILE` that contains the home directory is converted once:

- `FILE.home-template` (tracked) is a copy of `FILE` with the home directory replaced by `@HOME@`. `@HOME@` is the token the GTK bookmarks template already uses. Literal `$HOME` / `${HOME}` in scripts stays untouched, because only template files are rendered back.
- `FILE` becomes ignored (an anchored `/FILE` entry in the `.gitignore` of its directory) and untracked. The live file keeps the absolute path.

The home directory matches only when the next character is not a name character, so `/home/ab` does not change `/home/abc`. It also must not end a longer absolute path: with a home of `/home/alice`, `/local/home/alice` (another machine's home) stays unchanged, while `-L/home/alice/lib` and `a:/home/alice` are converted. Use such placeholder homes in examples: a file that contains both a machine's real home and `@HOME@` fails `capture` on that machine. Before 2026-10-09 the second check was missing, and templates got `/local@HOME@`. `generalize_live` accepts the old rule when only that rule agrees with a saved state, so a corrected template reaches machines that rendered the broken one; remove it when every machine has synced. The same rule also keeps a broken template on the machine whose own symlinked home produced it, because the live file there still agrees with the old rule. On electra, `hosts/electra.nix` (`/local@HOME@`) and `claude-amazon/.claude/settings.local.json` stayed in this state. They were corrected by hand on 2026-11-03, together with their state files. When `$HOME` is a symlink (electra: `/home/alice` → `/local/home/alice` in the placeholder form), its `readlink -f` target is also this machine's home and is replaced first, so there `/local/home/alice` does convert; programs that resolve links (Claude plugin `installPath`, `pwd -P`) write that form. By default, render writes `$HOME`. It uses the resolved path for the ccache configuration and for the real-path copies of TOML keys described below. Binary files, symlinks, and files that already contain `@HOME@` are not converted; a file with `@HOME@` would not round-trip, so it is reported.

`ccache.configsymlink/ccache.conf.home-template` uses `@HOME@` for `cache_dir` and `base_dir`. The renderer writes the resolved home so `base_dir` matches the absolute source paths passed by builds. Two workspaces can then share cached results even when the development shell sets its own `HOME`.

**Keys in both home forms**: with a symlinked home, the two forms of one path become the same token. In a value that is harmless, because both forms reach the same directory. In a key, the file then has the key two times. On 2026-11-03 this broke Codex on electra. Codex looks up project trust under the resolved working directory (`/local/home/…`) but hook trust under `$HOME/.codex` (`/home/…`). The rendered `/home/…/.dotfiles` project did not match, so Codex asked again and added `/local/home/…/.dotfiles`. Capture made both `@HOME@/.dotfiles`, and render wrote `[projects."/home/alice/.dotfiles"]` twice (placeholder home), which is a TOML parse error.

- **TOML** (`*.toml`, via `script/bin/home-template-toml`, standard-library `tomllib` only): when `$HOME` is a symlink, render writes each table or key whose name has `@HOME@` two times, once with `$HOME` and once with the real path (internal token `@HOME_REAL_COPY@`, never in a template). The copy follows the original block, so capture can drop it again byte for byte. Each program finds the key in the form that it uses. Capture merges the two copies into one `@HOME@` key: equal copies stay as they are; otherwise the copy that differs from the saved state wins (a program changes only the copy that it uses); changes to different lines of both copies merge with `git merge-file`; changes to the same line stop the update with `HOME-TEMPLATE-FAIL`. After a merge, capture writes the result to both copies of the live file. Otherwise the next run compares the old copy with the new state and takes the old value back. A missing copy is not a deletion, because a program can drop the copy that it does not use; remove both copies to remove a key. Arrays of tables get no copies. On machines without a symlinked home both forms are equal, so nothing changes there. A TOML file that the helper cannot split into statements uses the line rules below.
- **TOML canonical order**: both steps compare and merge TOML files in canonical form (`home-template-toml canonical`). Codex writes a table again at the end of `config.toml` without a change of data (on 2026-11-05, `[marketplaces.aim]` moved below `[plugins.*]` in `4a0f2b1ce9f0`), and a byte comparison copied that move into the template. The canonical form keeps the root block first and sorts the other tables by key path, with a stable sort. It keeps the text and key order of each table. Comment lines directly above a header move with the header, and one blank line separates two tables. A table below an element of an array of tables moves with that element. When the sorted text does not parse to the same data (`tomllib`), the original text stays. `generalize` writes the canonical form, and each step also canonicalizes the template and the state before it compares them. Thus a template or a state from an earlier run, or a template edited by hand, in another order, is no change. Capture writes the canonical form only when the data changed. Thus an older template gets the canonical order, and one large diff, at its next real change. Render writes the canonical form to `FILE`. A re-track of a TOML file whose tables only moved first writes the template to `FILE`, so each machine tracks the same content.
- **Other formats**: the line rules apply. Capture compares the key at the start of each line (`"…":` for JSON, `key:` for YAML, `[…]` and `key =` for `.toml`/`.ini`/`.cfg`/`.conf`). When two different keys of the live file become one key in the template, capture stops the update of that template with `HOME-TEMPLATE-FAIL`. Equal values in arrays or text, and one key below two YAML parents, are permitted. The same guard covers TOML when `python3` with `tomllib` is not available.

`sync.home-template-exclude` (jj config, per repo) lists shell patterns separated by spaces; `*` also matches `/`. Matching paths are never converted and keep the absolute path in commits; an existing template of a matching path is no longer updated. Use it for files that programs append to (transcripts, logs): their templates would change at every sync. `private-dotfiles/jj/user.toml` sets it for Claude/Codex transcripts and logs and for `~/hjdocs` `logs/*`.

`sync_repo` runs two steps, only for repositories with `sync.remote-bookmark` or `sync.snapshot-url`:

- `capture` runs after the `sync.pre-snapshot` hook and before the first snapshot. It copies local changes of each `FILE` into its template, then converts new files. It searches tracked files and untracked files that jj would track at the next snapshot, so a new file never enters a commit with the absolute path. To match jj's view of untracked files, `rg` also gets the `info/exclude` of the Git store (`jj git root`) and `core.excludesFile`; `rg` reads neither by itself in a secondary workspace without a Git checkout. A run converts at most `sync.home-template-max-new` new files (default 50). With more candidates it converts none and fails with the directories that hold the most of them: a large batch is almost always an unignored build tree. In IgnitionX on 2026-10-16, about 63k files under `build_*/` made `capture` exceed its timeout. The state is saved before the template, and `capture` re-adds the `.gitignore` entry and untracks `FILE` for every existing template, so a run that stops partway heals at the next run. HUP/INT/TERM exit at once: the former cleanup-only trap let the loops continue without the temp directory for the 10 s before SIGKILL and wrote empty templates without state.
- `render` runs after `step_rebase_local_chain` and before the `sync.post-update` hook. It writes fetched template changes into `FILE`, in place, so the inode and open handles survive. It creates `FILE` when it is missing (for example, on a new clone).

A per-file state copy under `${XDG_STATE_HOME:-~/.local/state}/home-template/` records the template content that `FILE` and the template last agreed on. Each step compares both sides with it:

- Only `FILE` changed: `capture` copies it to the template. `render` waits.
- Only the template changed (a fetch, or a manual `jj rebase` between syncs): `render` writes it to `FILE`. `capture` does not overwrite it with the stale file.
- Both changed: `git merge-file` merges them. On a conflict, `FILE` wins at the next `capture`. The jj history keeps the template version.

**Tracking a file again**: when neither `FILE` nor its template contains `@HOME@` any more (the home path was removed from the file), `render` tracks `FILE` again (`jj file track --include-ignored`), deletes the template and the `.gitignore` entry (an emptied `.gitignore` is deleted), and drops the state. It runs in `render`, after the merge, so every remote template change is already in `FILE`; the change is pushed by the next run. Every machine makes the identical change, so concurrent re-tracks merge cleanly. A machine that receives the re-track first follows in `capture` (`follow_retrack`): it deletes the template but keeps the `.gitignore` entry, so the remote deletion of the entry merges cleanly. jj 0.45 does not write a tracked file over an ignored local copy ("updates were skipped because there were conflicting changes in the working copy"); `render` (`receive_retracks`) then replaces the local copy with the received `FILE` from `parents(@)` when the copy has no local edits since the saved state, and 3-way merges local edits otherwise. It finds such files through `STATE.path`, a sidecar of each state file that records the absolute path. Both migrations compare with `fork_point(@ | remote)`, so they follow only changes that the remote made and never undo this machine's unpushed conversion or re-track. Excluded paths are never re-tracked: their content differs per machine, so concurrent re-tracks would conflict. Their existing templates stay frozen (neither step updates them). Remaining race: a template edit on one machine between another machine's re-track and its next push gives a modify/delete `REBASE-CONFLICT`.

**Full disk** (incident of 2026-11-01 on taygeta): with ENOSPC, each redirect gave a short or empty file, but the old helpers did not check it. `capture` replaced every template with an empty file, `render` truncated the live files to match (`cat >FILE` truncates before it writes), and `retrack_one` saw an empty template without `@HOME@`, so it tracked 0-byte files again. `~/hjdocs`, `~/.dotfiles` (`zshrc`, `zshenv`, zellij `config.kdl`, …), and `private-dotfiles` (`hosts/electra.nix`, Claude plugin registry, Codex `config.toml`) pushed the damage. The fix has four parts:

- `replace_file` and `save_state` write a temporary file, compare it with the source, and only then rename it.
- `write_live` first writes a full copy next to `FILE`. If the in-place write fails, it renames that copy over `FILE`.
- Each `generalize`/`localize` output and each `.gitignore` edit is checked. A failed check skips the file with a warning, so the step exits nonzero.
- A non-empty `FILE` never gets an empty template, and an empty template never empties `FILE` or makes `retrack_one` track it again.

Tests: the "full disk" cases in `test_home-template.sh` use `ulimit -f` with SIGXFSZ ignored. `sync_repo` also stops before any local work when the workspace, the Git store, or `$TMPDIR` has less than `SYNC_REPO_MIN_FREE_MB` (default 1024) free (`LOW-DISK`, ERROR).

`sync_repo` retains the per-repository ERROR log and exits 1. During `sync_all`, it passes the measurement to the parent for the batch alert. The summary lists the lowest observed free space and skipped repository count for each affected mount. For disk-only failures the logger suppresses repeat alerts for the same mounts on the same host during its deduplication window. A direct invocation or a failed write to the batch report uses the usual per-repository notification.

**Migration across machines**: when the remote bookmark has `FILE.home-template` but `FILE` is still tracked locally, `capture` follows the remote first. It squashes unpushed changes of `FILE` into `@`, adds the same `.gitignore` entry, untracks `FILE`, and stores `FILE` from the fork point as the merge base. The rebase then sees two identical deletions instead of a modify/delete conflict. `render` 3-way merges the local edits with the remote template.

Stdout lines go to the sync log at INFO (`HOME-TEMPLATE capture: converted …`); a nonzero exit logs `HOME-TEMPLATE-FAIL` at ERROR. A capture failure stops the run before a snapshot or bookmark push. A render failure returns a nonzero final status. Each step runs under `HOME_TEMPLATE_TIMEOUT` (default 300s), not the 60s network timeout. One `jj file list` takes about 1.2s in `~/hjdocs` (about 21,800 files), so `is_tracked` loads each revision's list once and caches it; a per-file call made `capture` exceed 60s there (`rc=137`). Measured after the cache: `capture` about 17s, `render` about 10s.

Conversions run in sorted path order, so two machines that convert the same files append identical `.gitignore` lines. When they convert different files in one directory, the `.gitignore` changes still conflict. `git.configsymlink/attributes` therefore sets `.gitignore merge=union-dedupe` (it overrides the global `* merge=mergiraf`; mergiraf has no `.gitignore` grammar), and `resolve-by-attrs` applies it in `sync_repo`'s probe and post-rebase passes. Both steps can also run by hand in any workspace directory: `home-template capture|render`.

Binary detection uses `file --mime-encoding`, which reports some length-prefixed formats as text: jj's `~/.config/jj/workspaces/*/metadata.binpb` (protobuf) was converted once, and a render with a home of another length would corrupt it. Those files are per-machine jj state, so `jj.configsymlink/.gitignore` now ignores `workspaces/` like `repos/`. Exclude any similar format with `sync.home-template-exclude`. GTK bookmarks keep their own renderer: `script/bootstrap` calls `script/bin/generate-gtk-bookmarks`, which renders `gtk-3.0.configsymlink/bookmarks.template` into the ignored `bookmarks` file.

Why not git's `clean`/`smudge` filters: jj treats files as raw bytes and ignores `.gitattributes filter=` directives.

Tests: `bash script/test_home-template.sh` (conversion, render, both-side merges, conflicts, migration, re-tracking, a received re-track with a local edit, TOML keys in both home forms, TOML canonical order, the key guard for JSON/YAML and for TOML without `python3`) and Scenario 18 of `script/test_sync_repo.sh` (end to end through a bare remote, including a re-track received by a second clone). Scenario 19 covers `sync.bookmarks` (creation from the remote, fast-forward, push, rebase of a diverged bookmark, conflict, undescribed commit).

## Network printer CLI

`script/bin/print-hp` — sends a file to an HP network printer via raw JetDirect (TCP port 9100), bypassing CUPS entirely. Exists because some CUPS print servers (seen with Synology bundled CUPS 1.5 + `rastertogutenprint`) silently drop PDF jobs.

Discovery order: `--ip`/`$PRINT_HP_IP` → cached IP verified via 8s `/dev/tcp` probe (regardless of age — printers keep DHCP leases for days; 8s tolerates sleeping printers waking up on the TCP handshake) → `nmap` scan of the subnet. Cache file at `${XDG_CACHE_HOME:-~/.cache}/print-hp/hp-ip`; touched on successful reuse.

Accepts `.pdf` (converted via `pdftops`), `.ps`/`.eps` (sent as-is), and text (via `enscript` if installed, raw otherwise). Defaults: A4, duplex long-edge, subnet `192.168.1.0/24` (override with `$PRINT_HP_SUBNET` — e.g. set to `192.168.4.0/22` in `private-dotfiles/env.zsh` for Hojin's home LAN).

**Duplex enforcement via PJL**: PostScript-bearing payloads (PDF/PS/EPS, plus enscript-rendered text) are wrapped with a PJL header (`@PJL SET DUPLEX=ON` + `@PJL SET BINDING=LONGEDGE`, or `DUPLEX=OFF` for `--simplex`) before send. Raw text payloads (no enscript) skip the wrapping. Without PJL, duplex flags inside the PS aren't honoured by every HP firmware over raw JetDirect — PJL overrides the device default for the job and resets at `@PJL RESET`. Header/trailer use UEL (`<ESC>%-12345X`) per HP's PJL spec.

Flags: `-d`/`--discover` (print IP and exit), `-i`/`--ip` (skip discovery), `-s`/`--simplex`, `-n`/`--no-cache` (force rescan), `--pages RANGE` (PDF-only; `N`, `N-M`, `N-`, or `-M` → passed to `pdftops -f/-l`), `--dry-run` (skip sending; leaves the converted payload at a printed path).

Requires `nmap` (installed via `home.nix`, with `nix run nixpkgs#nmap` fallback), `ncat`/`nc`, `pdftops` (poppler).
