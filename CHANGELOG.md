# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.5.0] - 2027-01-01

### Added

- Install with `install.sh` and use `tmux-recovery update` from an existing
  maintenance job. Check availability with `update --check`.
- Build and test the stable release tag locally with `update --source`, or
  install verified Linux x86-64 and ARM64 archives. The updater keeps the
  previous runtime for rollback and leaves running tmux sessions alone.

### Changed

- Linux x86-64 archives now build on Ubuntu 24.04 for compatibility with
  machines running glibc 2.39.
- The README now covers installation and everyday commands. Detailed guides
  live in `docs/`.
- Enabling systemd services schedules restore for login without immediately
  attempting to restore an empty first installation.

## [0.4.1] - 2027-01-01

### Changed

- Action commands execute directly. Remove `--dry-run`, `--approve`, and prune's
  `--apply` flag from scripts; plain `snapshots prune` now applies retention while
  preserving protected recovery points.
- Autonomous cleanup supports off/live modes and defaults to off. Legacy dry-run
  policies migrate to off with pending work cleared; historical simulated events
  remain distinguishable from actual closures. Explicit live/off and paused
  settings are preserved.
- Enter expands/collapses tree branches. Details follow selection automatically;
  Tab switches focus to scroll the read-only detail viewer with up/down.
  Headings align with their content and keep the same position and color.
  A heavy rule in the selected navigation row's blue and a muted, heavy rule
  beneath the inactive heading provide a visual focus cue without shifting content.
  Only the fixed-width `Tab detail` / `Tab navigation` label changes in the footer;
  headings have no arrow or extra indentation. Left/right, Shift-Tab, Page Up/Down,
  and Home/End are unbound. Narrow terminals show navigation above details.
  Status contains sections and an expandable Affected panes list with each
  application's location, cause, and recovery result.
- Remove the TUI's cleanup cancellation and pause/resume shortcuts and hints.
  Cleanup policy remains persistent and can be managed through the CLI.
- Bare `tmux-recovery` opens the TUI; remove the redundant `ui` command and the
  one-time `migrate` command family. Existing migration backup data is retained.
- Remove `scripts/check-version.sh`. The release workflow checks the built
  executables' exact versions directly, with no new dependencies.

### Fixed

- Login and plain restore use only `latest`. Missing or corrupt snapshots
  report an error. Obsolete recovery links are retired on the next save.
- Match explicit Codex clients using a shared app server. Ambiguous writer
  locks leave the affected pane unresolved and allow the snapshot to advance.
- Limit writer-lock scans to the current workspace and retry a failed scan
  once with a fresh process list.
- Close unresolved Codex panes during restore and report the surviving
  session, window and pane counts.
- Keep custom window names on Codex resume and restore Antigravity panes
  that have an explicit, locally available conversation ID.
- Read idle Codex WAL databases even when SQLite has removed their journal
  sidecars. Allow journal management while enforcing query-only access and never
  creating a missing database; this prevents repeated `CANTOPEN` failures from
  delaying or rejecting snapshots. Preserve detailed SQLite errors in diagnostics.
- Keep autonomy audit writes inside the caller's transaction lock. Remove the
  lock-taking audit helper and verify that appending an audit entry does not
  release the enclosing transaction's lock.
- Match the `+built-...` version suffix in release checks instead of requiring a
  dot after the release version. Both packaged executables must match.
- Restore into a running tmux server with zero sessions after verifying its empty
  session inventory; continue to reject occupied or unobservable targets.
- Recover current interactive Codex conversations from their writer locks, keep
  moved working directories, reject child-agent references, and avoid guessing
  conversations from directory recency. Exited Codex-named shells no longer
  prevent the latest snapshot from advancing.
- Preserve process, writer-lock, and database failures as observation errors.
  Failed observations cannot replace the latest snapshot or advance cleanup. Pending
  cleanup is cancelled and must accumulate persistence and grace again.
- Autonomous cleanup requires every pane in the target window to be positively
  exited according to tmux and unrecoverable. Live and recoverable sibling panes
  protect the entire window, including during both fire-time checks.
- Run the real-tmux integration test using the configured tmux executable on
  macOS and Linux, propagate command errors, and fail on timeout.

## [0.3.0] - 2026-01-01

### Added

- **Autonomous cleanup** of idle, unrecoverable tmux windows (issue #9). A
  window that is blocked (an agent process with no durable thread to resume)
  and stays quiescent is now cleaned up automatically, without pressing `r`:
  - `observed -> persisted candidate -> visible grace countdown -> fresh
    eligibility recheck -> native snapshot -> second recheck -> close`.
  - The pipeline runs headless (no TUI required) via `autonomy tick` and a
    service timer (systemd `.timer` / launchd interval), and its state survives
    runner/TUI restarts through disk persistence under the XDG state dir.
  - **Dry-run is the default.** In dry-run the close is recorded in the audit
    log instead of performed. Live mode requires an explicit `--approve`.
  - New CLI subcommands: `autonomy status`, `autonomy tick`, `autonomy
    configure`, `autonomy cancel`, `autonomy pause`, `autonomy resume`.
  - The TUI shows the persisted autonomy policy, pending actions, the funnel,
    and the audit log, with `c` (cancel) and `p` (pause/resume) controls.
- A persistent autonomy store (atomic writes, `flock`, fail-closed on corrupt
  state, sequence-deduplicated append-only audit log) reusing the native
  snapshot adapter's atomic-write + lock discipline (no PID files, no nested
  self-locking).
- A durable audit log recording every scheduling, fire, cancel, abort, and
  failure, retained after an action leaves the active set.

### Changed

- The TUI displays only the persisted policy; the CLI `--autonomy-*` flags no
  longer override it.
- The tmux adapter gains `viewed_window_ids`, `activity_signature`,
  `server_identity`, and `digest_lines` to support eligibility rechecks.
- Service management recognizes the autonomy timer as a managed unit.

[Unreleased]: https://github.com/JonathanALevine/tmux-recovery/compare/v0.5.0...HEAD
[0.5.0]: https://github.com/JonathanALevine/tmux-recovery/compare/v0.4.1...v0.5.0
[0.4.1]: https://github.com/JonathanALevine/tmux-recovery/compare/v0.3.0...v0.4.1
[0.3.0]: https://github.com/JonathanALevine/tmux-recovery/releases/tag/v0.3.0
