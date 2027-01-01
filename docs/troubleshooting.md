# Troubleshooting

- **Command missing** — Add `~/.local/bin` to your shell's `PATH` or use the
  directory printed by the installer. Check `command -v tmux-recovery` for
  older installations that take precedence.
- **Restore stopped** — Run `tmux-recovery snapshots validate latest` and
  `tmux-recovery snapshots list`. To recover an older snapshot, explicitly
  pass its ID to `tmux-recovery restore`. See [recovery](recovery.md).
- **No Codex threads** — Check `tmux-recovery doctor` and ensure `ps` and
  `lsof` are on the service's PATH. macOS includes both. Debian and Ubuntu
  provide them in `procps` and `lsof`.
- **Update failed** — Check connectivity and [build prerequisites](building.md).
  Run `tmux-recovery update --check` and retry the update. See
  [automation](automation.md) for rollback.

## Upgrading older installations

The `--dry-run`, `--approve`, and prune's `--apply` flags have been removed.
Delete preview-only invocations from scripts unless you intend them to execute.
For commands that already execute, remove the obsolete flags. Action commands now
execute directly, including plain `snapshots prune`.
The explicit `ui` and `migrate` commands are also removed.
Use bare `tmux-recovery` to open the TUI.

After rebuilding, regenerate existing managed service definitions so old arguments
are removed. Run these commands from the source checkout using the new executable.

```sh
opam exec -- dune exec bin/main.exe -- service disable
opam exec -- dune exec bin/main.exe -- service sync
opam exec -- dune exec bin/main.exe -- service enable
```

If you still use the old macOS scripts and launch agents, back up their definitions
and scripts before switching. Unload the old `com.jonathan.tmux-resurrect-save`
and `com.jonathan.tmux` agents with `launchctl bootout` and move their definitions
out of `~/Library/LaunchAgents`. Disable any other conflicting legacy timers or
tmux-resurrect/continuum automation, then use `service sync` and `service enable`.
`service status` identifies conflicts. Enabling services still refuses unresolved
conflicts. Existing backup bundles under the data directory's `migrations/` folder
are retained for manual recovery.

Existing autonomy policies in `$XDG_CONFIG_HOME/tmux-recovery/autonomy.json` that
used the removed dry-run mode migrate to **off**. Their pending actions and
eligibility funnel are reset, so enabling live mode starts a fresh persistence
and grace period. Explicit off/live settings and paused state are preserved.
Old simulated audit events remain identified as simulations. State and history in
`$XDG_STATE_HOME/tmux-recovery/` do not need to be deleted.
