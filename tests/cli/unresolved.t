Use a real isolated tmux server. An inert script named codex exercises the
process detector without starting a client or opening the user's databases.

  $ export XDG_DATA_HOME="$PWD/data" XDG_STATE_HOME="$PWD/state" XDG_CONFIG_HOME="$PWD/config" XDG_RUNTIME_DIR="$PWD/runtime"
  $ export CODEX_HOME="$PWD/empty-codex-home"
  $ mkdir "$CODEX_HOME"
  $ python3 - <<'PY'
  > import os, sqlite3
  > db = sqlite3.connect(os.environ["CODEX_HOME"] + "/logs_2.sqlite")
  > db.execute("CREATE TABLE logs(thread_id, process_uuid, ts, ts_nanos, id)")
  > PY
  $ printf '#!/bin/sh\nsleep 120\nexit 0\n' > codex
  $ chmod +x codex
  $ socket="tmux-recovery-unresolved-$$"
  $ trap 'tmux -L "$socket" kill-server 2>/dev/null || true' EXIT
  $ tm() { tmux -L "$socket" "$@"; }
  $ save() { ../../bin/headless.exe snapshot --socket "$socket" --native-directory "$PWD/native" --quiet; }
  $ restore() { ../../bin/headless.exe restore --socket "$socket" --native-directory "$PWD/native" --if-empty --json "$@"; }
  $ tm -f /dev/null new-session -d -s previous -c /tmp /bin/sh
  $ tm set-option -g exit-empty off
  $ tm set-option -g default-shell /bin/sh
  $ save
  $ before=$(readlink native/latest)
  $ tm new-session -d -s current -c /tmp /bin/sh
  $ tm kill-session -t previous
  $ tm rename-window -t current:0 mixed
  $ survivor=$(tm display-message -pt current:0 '#{pane_pid}')
  $ tm split-window -h -t current:0 -c /tmp "$PWD/codex"
  $ tm new-window -d -t current:1 -c /tmp "$PWD/codex"
  $ tm new-session -d -s empty -c /tmp "$PWD/codex"
  $ tm link-window -s current:0 -t empty:1
  $ save
  $ test "$before" != "$(readlink native/latest)"
  $ test ! -L native/last-good
  $ test "$(tm display-message -pt current:0.0 '#{pane_pid}')" = "$survivor"
  $ test "$(tm list-panes -s -t current | wc -l)" -eq 3
  $ restore | grep '"noop"'
      "noop": true,

The unresolved active split disappears but the original shell and its
linked window survive. Empty windows are removed. Counts are canonical.

  $ tm kill-session -t current
  $ tm kill-session -t empty
  $ restore > restored.json
  $ grep -c 'closed unresolved Codex pane' restored.json
  3
  $ sed -n '/"sessions":/p; /"windows":/p; /"panes":/p' restored.json
      "sessions": 2,
      "windows": 1,
      "panes": 1,
  $ tm list-panes -a -F '#{session_name} #{window_name} #{window_panes} #{pane_active}' | sort
  current mixed 1 1
  empty mixed 1 1

An all-unresolved workspace leaves no shell, even with application startup
disabled. The previous snapshot is not resurrected.

  $ tm kill-session -t current
  $ tm kill-session -t empty
  $ tm new-session -d -s unresolved -c /tmp "$PWD/codex"
  $ save
  $ tm kill-session -t unresolved
  $ restore --no-applications > empty.json
  $ sed -n '/"sessions":/p; /"windows":/p; /"panes":/p' empty.json
      "sessions": 0,
      "windows": 0,
      "panes": 0,
  $ test -z "$(tm list-sessions)"
A saved ID that no longer resolves closes only that pane. An unavailable
database does not prove a thread was deleted.

  $ thread=019f8c7e-1234-7abc-8def-0123456789ab
  $ export TMUX_RECOVERY_CODEX="$PWD/codex"
  $ python3 - "$thread" <<'PY'
  > import os, sqlite3, sys
  > with sqlite3.connect(os.environ["CODEX_HOME"] + "/state_5.sqlite") as db:
  >   db.execute("CREATE TABLE threads(id,cwd,approval_mode,sandbox_policy,archived,source)")
  >   db.execute("INSERT INTO threads VALUES(?,?,?,?,?,?)", (sys.argv[1], "/tmp", "on-request", "{}", 0, "cli"))
  > PY
  $ tm new-session -d -s saved -c /tmp /bin/sh
  $ tm new-window -d -t saved:1 -c /tmp "$PWD/codex" resume "$thread"
  $ save
  $ grep -q "$thread" native/latest/snapshot.json
  $ tm kill-session -t saved
  $ mv "$CODEX_HOME/state_5.sqlite" "$CODEX_HOME/hold"
  $ restore > unavailable.json
  $ grep -q 'Codex database is unavailable' unavailable.json
  $ tm list-windows -t saved -F '#{window_index}'
  0
  1
  $ tm kill-session -t saved
  $ mv "$CODEX_HOME/hold" "$CODEX_HOME/state_5.sqlite"
  $ python3 - <<'PY'
  > import os, sqlite3
  > with sqlite3.connect(os.environ["CODEX_HOME"] + "/state_5.sqlite") as db:
  >   db.execute("DELETE FROM threads")
  > PY
  $ restore > deleted.json
  $ grep -q 'closed unresolved Codex pane' deleted.json
  $ tm list-windows -t saved -F '#{window_index}'
  0
  $ tm kill-server
