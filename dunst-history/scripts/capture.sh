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
# Kept images live in a private folder under /tmp (${TMPDIR:-/tmp}/
# noctalia-dunst-history-<uid>): they are only needed while dunst's history
# has their notification, and dunst's history does not survive a reboot
# either. The script creates the folder (mode 700) and refuses one it does
# not own or that is a symlink, since /tmp is shared with other users.
#
# An image arrives as a JSON array of its bytes, so a Notify line can be a
# megabyte, and Noctalia's runStream drops lines that long (above ~64 KB).
# awk passes short lines through and writes a long Notify line to a file in
# <folder>/spool, printing only its path; other long lines (the daemon's
# replies listing its whole history) are dropped. awk flushes after every
# line: a filter that block-buffers into a pipe would hold the short lines
# back (see watch.sh).
#
# Extra lines for the service:
#   {"type":"capture_started","dir":"<folder>"}
#   {"type":"capture_stopped","code":N}
#   {"type":"capture_error","error":"..."}
#   {"type":"capture_file","path":"..."}   a long Notify line, in that file

if ! command -v busctl >/dev/null 2>&1; then
  echo '{"type":"capture_error","error":"busctl not found (it ships with systemd)"}'
  exit 1
fi

dir="${TMPDIR:-/tmp}/noctalia-dunst-history-$(id -u)"
case "$dir" in
  *'"'* | *'\'*) dir="/tmp/noctalia-dunst-history-$(id -u)" ;; # keep the JSON below valid
esac
mkdir -m 700 "$dir" 2>/dev/null
if [ -L "$dir" ] || [ ! -d "$dir" ] || [ ! -O "$dir" ]; then
  echo '{"type":"capture_error","error":"'"$dir"' is not a folder of this user"}'
  exit 1
fi
chmod 700 "$dir"
spool="$dir/spool"
mkdir -p "$dir/images" "$spool" || {
  echo '{"type":"capture_error","error":"cannot create folders in '"$dir"'"}'
  exit 1
}

run=0
while :; do
  run=$((run + 1))
  printf '{"type":"capture_started","dir":"%s"}\n' "$dir"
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
