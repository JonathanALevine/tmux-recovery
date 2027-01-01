# Automation

## Save and restore

```sh
tmux-recovery service enable
tmux-recovery service status
tmux-recovery service disable
```

Enabling services schedules a save every ten minutes and restores
`latest` at login if tmux is empty. The installer stages the runtime
in advance. If you built the binary yourself, run
`tmux-recovery service sync` before enabling services. Check the
plan with `tmux-recovery service plan`. macOS uses launchd and Linux
uses the systemd user manager.

## Updates

Add one command to an existing daily maintenance job.

```sh
tmux-recovery update
```

There is no update timer or login check. Each invocation checks GitHub for
the latest stable release. Use `update --check` for a read-only preview.
An offline machine can catch up on the next run. The updater skips the
installed version and never downgrades a newer stable version.

Use `update --source` for a [local build](building.md) and test run from
the release tag. On Linux, the binary installer checks the archive and
checksum file against GitHub's SHA-256 digests and checks the archive
against the published checksum. On macOS the updater builds locally.
Linux x86-64 also builds locally when a prepared switch is detected.

Both executables must report the release version before the updater
switches the managed runtime. The previous version remains available via
`tmux-recovery service rollback`. Pause scheduled updates if you need to
stay on that version. Updates leave the tmux server and its panes running.

## Autonomous cleanup

Cleanup defaults to **off**. To enable it, run

```sh
tmux-recovery autonomy configure --mode live
```

It only considers unviewed windows whose panes have all exited and have no recovery
action. Live or recoverable panes protect the entire window. Persistence and grace
periods, fresh eligibility checks, and snapshot-before-close remain in place.
Observation failures cancel pending cleanup and restart the eligibility period.

Use `autonomy status` to inspect the policy, `autonomy pause` / `autonomy resume`
to suspend/resume it, or `autonomy configure --mode off` to disable it.
