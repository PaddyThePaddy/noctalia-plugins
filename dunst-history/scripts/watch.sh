#!/bin/sh
# Dunst History - change feed.
#
# Prints one line (busctl JSON) whenever the notification daemon changes:
# its property changes (historyLength, paused, displayedLength ...), history
# cleared / removed, notifications closed, and the daemon starting or stopping
# (NameOwnerChanged). The service re-reads the history on each line; the
# content of the line does not matter.
#
# A monitor only receives copies of messages and never starts a daemon (a
# plain `gdbus monitor --dest` would D-Bus-activate one: maybe mako).
#
# busctl writes each message as it arrives. Don't pipe it through a filter
# such as `cut` here: into a pipe, those block-buffer their output and the
# lines would only reach the service once ~4 KB had piled up.
#
# Extra lines for the service:
#   {"type":"watch_started"}
#   {"type":"watch_stopped","code":N}
#   {"type":"watch_error","error":"..."}

if ! command -v busctl >/dev/null 2>&1; then
  echo '{"type":"watch_error","error":"busctl not found (it ships with systemd)"}'
  exit 1
fi

while :; do
  echo '{"type":"watch_started"}'
  busctl --user monitor --json=short \
    --match "type='signal',sender='org.freedesktop.Notifications',path='/org/freedesktop/Notifications'" \
    --match "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.freedesktop.Notifications'" \
    2>/dev/null
  printf '{"type":"watch_stopped","code":%d}\n' "$?"
  sleep 5
done
