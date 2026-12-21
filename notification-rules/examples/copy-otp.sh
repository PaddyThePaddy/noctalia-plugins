#!/bin/sh
# Example rule script: copies a 6-digit one-time code from the notification to
# the clipboard.
#
#   [otp]
#   text = "re:\b\d{6}\b"
#   script = ~/.config/noctalia/scripts/copy-otp.sh
#
# Scripts receive the notification like dunst scripts do:
#   arguments:   $1 app name, $2 summary, $3 body, $4 icon, $5 urgency
#   environment: DUNST_* and NOCTALIA_NOTIFICATION_* variables (see README)

code=$(printf '%s\n%s\n' "$NOCTALIA_NOTIFICATION_SUMMARY" "$NOCTALIA_NOTIFICATION_BODY" |
  grep -oE '\b[0-9]{6}\b' | head -n 1)

[ -n "$code" ] || exit 0

printf '%s' "$code" | wl-copy
noctalia msg notification-show "Code copied" "$code from $NOCTALIA_NOTIFICATION_APP_NAME"
