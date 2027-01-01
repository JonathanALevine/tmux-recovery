# Recovery

```sh
# Inspect
tmux-recovery status
tmux-recovery doctor
tmux-recovery snapshots list

# Save
tmux-recovery snapshot

# Restore the latest workspace
tmux-recovery restore

# Validate the most recent save
tmux-recovery snapshots validate latest
```

Action commands execute directly. `snapshots prune` applies the retention policy,
preserving protected recovery points. Inspection commands such as `service plan`,
`processes plan`, and `status` remain available whenever you want more detail.

A restore refuses to run when the target already contains sessions. Use
`--socket recovery-test` to rehearse against a disposable named socket, or
`--no-applications` to restore only tmux structure and shells.

Login and plain `restore` always use `latest`. Saving advances this pointer
even if some Codex panes lack a thread ID. With a shared Codex app server,
recovery matches explicit clients when each conversation lock maps to a
unique client. Ambiguous locks leave the pane unresolved.
If the latest bundle is missing or fails validation, recovery stops before
creating sessions. To choose a historical bundle, pass its exact ID to `restore`.

During restore, tmux closes newly created Codex panes with no saved thread
ID or a deleted or archived thread. Other panes in the same window stay open.
Empty windows and sessions disappear. If the database or executable is
unavailable, a known thread keeps its pane and recovery reports the error.
Saving never closes live panes. `--no-applications`
also drops panes recorded as unresolved, but skips checking saved thread IDs
and launches no applications.

Antigravity panes started directly with `agy --conversation UUID` can reopen
that conversation when its local database and `~/.local/bin/agy` exist.
The saved command line is never replayed.

To keep an unwanted restored session running outside new snapshots, run
`tmux set-option -t SESSION -F @tmux-recovery-parked '#{session_activity}.#{session_windows}'`.
Attaching or changing the window count makes it eligible for snapshots again.
To undo the exclusion directly, run `tmux set-option -ut SESSION @tmux-recovery-parked`.

Run `tmux-recovery help` for the full command tree and
`tmux-recovery help COMMAND` for command-specific options.

Snapshot files describe workspace structure and supported application
resumption. They cannot recover unsaved process memory.

## Inspiration

[tmux-resurrect](https://github.com/tmux-plugins/tmux-resurrect)
and Jane Street's
[“strace-ui, Bonsai_term, and the TUI renaissance”](https://blog.janestreet.com/strace-ui-bonsai-term-and-the-tui-renaissance/).
