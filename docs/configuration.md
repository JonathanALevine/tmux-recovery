# Configuration

Snapshots live in `~/.local/share/tmux-recovery/snapshots/` by default.
Set `XDG_DATA_HOME` to change the base directory for both snapshots and
the installed runtime. Use the same environment for services and the CLI.

## Shell completion

Add the line for your shell to its startup file.

```sh
# ~/.zshrc
eval "$(tmux-recovery completion zsh)"

# ~/.bashrc
eval "$(tmux-recovery completion bash)"
```

Completion includes subcommands and their flags, so `tmux-recovery snap<Tab>`
offers `snapshot` and `snapshots`.

## Browsing a workspace

Run `tmux-recovery` in a terminal. Select a session, window, or pane to
see its details. Expand **Status** to inspect saved snapshots, automation,
cleanup, and recovery warnings. Expand **Affected panes** to see which
application is affected and what recovery will do.

| Key | Action |
| --- | --- |
| <kbd>Tab</kbd> | Switch focus between navigation and detail |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Move through the tree, or scroll the focused detail viewer |
| <kbd>Enter</kbd> | Expand/collapse a navigation branch |
| <kbd>r</kbd> | Refresh workspace, snapshot, service, and pane-preview data |
| <kbd>q</kbd> | Quit |
| <kbd>Ctrl</kbd>+<kbd>C</kbd> | Quit |

Run `tmux-recovery --socket NAME` to view a named tmux socket.
Shift-Tab, Page Up/Down, and left/right are unbound. Changing the selected tree item
resets detail scrolling. Refresh and resizing keep the position within the
available content.
Without an interactive terminal, bare `tmux-recovery` prints help.
