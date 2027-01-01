<p align="center">
  <img src="assets/logo.svg" alt="tmux-recovery logo" width="140">
</p>

<h1 align="center">tmux-recovery</h1>

<p align="center">Reboot your machine. Pick up where you left off.</p>

tmux-recovery saves your tmux sessions, windows, pane layouts, and working
directories on macOS and Linux. It can even resume your Codex conversations.

![Browsing sessions and previewing panes in tmux-recovery](assets/tmux-recovery-demo.gif)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/JonathanALevine/tmux-recovery/main/install.sh | sh
```

Requires tmux, curl, and Python 3. macOS and older Linux systems
also need Git and opam for the [source build](docs/building.md).

## Usage

```sh
tmux-recovery          # browse sessions and preview panes
tmux-recovery snapshot # save your workspace
tmux-recovery restore  # restore the latest snapshot
tmux-recovery doctor   # check your setup
tmux-recovery update   # install the latest stable release
```

To save every 10 minutes and restore at login, run

```sh
tmux-recovery service enable
```

Recovery uses only the latest snapshot by default. It leaves running sessions
alone and closes unresolved Codex panes during restore.

## Development

With the [build environment](docs/building.md) set up, run

```sh
opam exec -- dune build @all
opam exec -- dune runtest
```

[Building](docs/building.md) · [Configuration](docs/configuration.md) ·
[Recovery](docs/recovery.md) · [Automation](docs/automation.md) ·
[Troubleshooting](docs/troubleshooting.md)
