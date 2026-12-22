# Dunst History

Use [dunst](https://dunst-project.org) as the notification daemon and still
have a notification history in [Noctalia](https://noctalia.dev):

- a **panel** with dunst's notification history, newest first and grouped by
  day, plus a search box. Notifications that arrived since you last opened
  the panel have a border in the theme's primary color until you close it.
  Hover a notification for the fields a dunstrc rule can match on (`appname`,
  `msg_urgency`, `category`, `stack_tag`, `icon`) and the exact time it arrived.
  dunst's history does not include `desktop_entry`.
  Click a notification to show it again (dunst puts it
  back on screen), copy its text, open its link or remove it. The header
  pauses / resumes dunst (do not disturb) and clears the history.
- a **bar widget**: a bell with the number of notifications added since you
  last opened the panel. The bell turns the theme's primary color while there
  are unread notifications (**Highlight unread**, on by default). It shows a
  crossed-out bell while dunst is paused, and a warning bell when dunst isn't
  the notification daemon. Click opens the panel, attached to that widget's
  bar next to the widget; right click pauses / resumes dunst.

Noctalia's own control center history only covers notifications that
Noctalia's daemon received. Plugins can't add entries to it, so this plugin
shows dunst's history in its own panel instead.

## Requirements

- dunst 1.9 or newer (tested with 1.13)
- `busctl` (part of systemd)
- Noctalia with plugin API 43 or newer

## Setup

1. **Let dunst own the notification bus name.** Turn off Noctalia's daemon in
   Settings → Notifications → Notification Daemon, or run
   `noctalia msg config-set notification.enable_daemon false`, then start
   dunst with `systemctl --user start dunst`. The panel's **Switch to dunst**
   button does both.
2. **Start dunst at login.** dunst and mako both register for D-Bus
   auto-start under the same name, and which one D-Bus picks is arbitrary.
   Start dunst explicitly. With niri, add this to `config.kdl`:

   ```kdl
   spawn-at-startup "dunst"
   ```

3. **Keep a longer history.** dunst keeps 20 notifications by default. Raise
   it in `~/.config/dunst/dunstrc`:

   ```ini
   [global]
       history_length = 200
   ```

4. Enable the plugin (`noctalia msg plugins enable paddy/dunst-history`) and
   add the **Dunst History** widget to your bar.

dunst keeps its history in memory only, so it starts empty whenever dunst
restarts.

## How it works

- `scripts/watch.sh` runs `busctl monitor` filtered to the notification
  daemon's signals (property changes such as `historyLength` and `paused`,
  history cleared / removed, notifications closed) and to the daemon starting
  or stopping. A monitor only sees copies of messages, and it never
  auto-starts a daemon.
- Each change triggers one debounced read (`scripts/snapshot.sh`):
  `GetServerInformation`, dunst's `NotificationListHistory` and its
  `paused` / `displayedLength` / `waitingLength` properties, all with
  `--auto-start=no`. dunst's timestamps use the `/proc/uptime` clock, and the
  script reads both clocks so the panel can show wall-clock times.
- Panel and widget actions are dunst D-Bus calls (`NotificationPopHistory`,
  `NotificationRemoveFromHistory`, `NotificationClearHistory`, the `paused`
  property). Links open with `xdg-open`.
- For the unread count, the plugin data folder (`state.json`) keeps the
  timestamp of the newest notification the panel showed, with the boot id.
  It uses timestamps rather than ids: dunst reuses an unknown `replaces_id` as
  the new notification's id, so ids don't always increase (Electron apps such
  as Vesktop send their own counter).

If the change feed can't run, the service refreshes every 15 s instead, and
the panel says so.

## Commands

```sh
noctalia msg panel-toggle paddy/dunst-history:history
noctalia msg plugin paddy/dunst-history:service all refresh
noctalia msg plugin paddy/dunst-history:service all toggle-pause   # also: pause, resume
noctalia msg plugin paddy/dunst-history:service all clear
noctalia msg plugin paddy/dunst-history:service all pop 42         # show history entry 42 again
noctalia msg plugin paddy/dunst-history:service all use-dunst      # what "Switch to dunst" does
noctalia msg plugin paddy/dunst-history:service all debug          # log the service's view to noctalia.log
```

## With Notification Rules

The [Notification Rules](../notification-rules/) plugin's sounds and scripts
keep working with dunst, because it watches the bus and doesn't depend on
which daemon is running. Its Noctalia overrides (popup, history, Noctalia's
sound, DND) do nothing once Noctalia's daemon is off. Do the equivalent in
dunst rules instead. If your dunstrc also plays sounds (a `script` on a rule),
remove the sound from one of the two places to avoid hearing it twice.
