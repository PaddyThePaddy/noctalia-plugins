#!/bin/sh
# Dunst History - image feed.
#
# Prints one line (busctl JSON) for every Notify call to the notification
# daemon and for every reply the daemon sends. The service pairs a Notify
# call (with its image: the image-data pixels, or an image file) with the
# reply that carries the id dunst gave it, and saves the image under that id:
# dunst's own history keeps no image data, and image files are often
# temporary.
#
# Like watch.sh this is a monitor: it receives copies of messages, never
# delays or changes them, and never starts a daemon.
#
# An image arrives as a JSON array of its bytes, so a Notify line can be a
# megabyte, and Noctalia's runStream drops lines that long (above ~64 KB).
# awk passes short lines through and writes a long Notify line to a file in
# $1 (the plugin's private data folder), printing only its path; other long
# lines (the daemon's replies listing its whole history) are dropped. awk
# flushes after every line: a filter that block-buffers into a pipe would
# hold the short lines back (see watch.sh).
#
# Usage: capture.sh <spool dir>
#
# Extra lines for the service:
#   {"type":"capture_started"}
#   {"type":"capture_stopped","code":N}
#   {"type":"capture_error","error":"..."}
#   {"type":"capture_file","path":"..."}   a long Notify line, in that file

if ! command -v busctl >/dev/null 2>&1; then
  echo '{"type":"capture_error","error":"busctl not found (it ships with systemd)"}'
  exit 1
fi

spool=$1
if [ -z "$spool" ] || ! mkdir -p "$spool"; then
  echo '{"type":"capture_error","error":"no folder for large images"}'
  exit 1
fi
# JSON-safe: the service passes a data folder path without quotes or
# backslashes; refuse anything else rather than print broken JSON
case "$spool" in
  *'"'* | *'\'*)
    echo '{"type":"capture_error","error":"unusable folder name for large images"}'
    exit 1 ;;
esac

run=0
while :; do
  run=$((run + 1))
  echo '{"type":"capture_started"}'
  busctl --user monitor --json=short \
    --match "type='method_call',interface='org.freedesktop.Notifications',member='Notify'" \
    --match "type='method_return',sender='org.freedesktop.Notifications'" \
    2>/dev/null |
    awk -v spool="$spool" -v tag="$$-$run" '
      length($0) <= 16384 { print; fflush(); next }
      index($0, "\"member\":\"Notify\"") {
        n++
        f = spool "/notify-" tag "-" n ".json"
        print > f
        close(f)
        print "{\"type\":\"capture_file\",\"path\":\"" f "\"}"
        fflush()
      }'
  printf '{"type":"capture_stopped","code":%d}\n' "$?"
  sleep 5
done
