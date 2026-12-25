#!/bin/sh
# Dunst History - one read of the notification daemon's state.
#
# Output, one item per line ("<tag> <value>"):
#   uptime <seconds>        /proc/uptime (dunst timestamps use this clock)
#   boot <boot id>          that clock starts over with every boot
#   now <epoch seconds>
#   server <json>           GetServerInformation (name, vendor, version, spec)
#   history <json>          dunst's NotificationListHistory
#   prop <name> <json>      paused, displayedLength, waitingLength
#   owner <json>            the daemon's unique bus name (GetNameOwner): it
#                           changes when dunst restarts and its ids start over
#
# --auto-start=no: never D-Bus-activate a daemon just to look at it. Missing
# lines mean "not available" (no daemon, or a daemon that is not dunst).

B="busctl --user --auto-start=no --json=short"
DEST="org.freedesktop.Notifications /org/freedesktop/Notifications"

read -r up _ < /proc/uptime
echo "uptime $up"
echo "boot $(cat /proc/sys/kernel/random/boot_id 2>/dev/null)"
echo "now $(date +%s)"

server=$($B call $DEST org.freedesktop.Notifications GetServerInformation 2>/dev/null) || exit 0
echo "server $server"
case "$server" in
  *'"dunst"'*) ;;
  *) exit 0 ;;
esac

history=$($B call $DEST org.dunstproject.cmd0 NotificationListHistory 2>/dev/null) && echo "history $history"
owner=$($B call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus GetNameOwner s org.freedesktop.Notifications 2>/dev/null) && echo "owner $owner"
for p in paused displayedLength waitingLength; do
  v=$($B get-property $DEST org.dunstproject.cmd0 "$p" 2>/dev/null) && echo "prop $p $v"
done
exit 0
