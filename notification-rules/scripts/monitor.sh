#!/bin/sh
# Notification Rules - session bus monitor.
#
# Streams every org.freedesktop.Notifications.Notify call, the replies
# carrying the notification ids Noctalia assigns and NotificationClosed
# signals (so the service knows which ids are still open), as one JSON object
# per line (busctl's own JSON format). The service entry reads this with
# noctalia.runStream().
#
# Raw image payloads (image-data / icon_data hints) are replaced with a short
# placeholder: they are useless for matching and can exceed the 64 KiB line
# limit of runStream (chat apps send 64x64 RGBA avatars this way).
#
# Noctalia starts this script in its own process group and signals the whole
# group when the plugin stops, so busctl and sed exit with it.
#
# Extra lines emitted for the service:
#   {"type":"monitor_started"}
#   {"type":"monitor_stopped","code":N,"error":"..."}
#   {"type":"monitor_error","error":"..."}

if ! command -v busctl >/dev/null 2>&1; then
  echo '{"type":"monitor_error","error":"busctl not found (it ships with systemd)"}'
  exit 1
fi

errfile="${XDG_RUNTIME_DIR:-/tmp}/noctalia-notification-rules.$$.err"
trap 'rm -f "$errfile"' EXIT

json_escape() {
  # backslashes, quotes, tabs; newlines are already gone (tail -n 1)
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/ /g'
}

while :; do
  echo '{"type":"monitor_started"}'
  busctl --user monitor --json=short \
    --match "type='method_call',interface='org.freedesktop.Notifications',member='Notify'" \
    --match "type='method_return',sender='org.freedesktop.Notifications'" \
    --match "type='signal',interface='org.freedesktop.Notifications',member='NotificationClosed'" \
    2>"$errfile" |
    sed -u -E 's/"(image-data|image_data|icon_data)":\{"type":"[^"]*","data":\[[^][]*\[[^][]*\]\]\}/"\1":{"type":"s","data":"<omitted>"}/g'
  code=$?
  err="$(tail -n 1 "$errfile" 2>/dev/null)"
  printf '{"type":"monitor_stopped","code":%d,"error":"%s"}\n' "$code" "$(json_escape "$err")"
  # Back off before reconnecting (session bus restart, permission problem...).
  sleep 5
done
