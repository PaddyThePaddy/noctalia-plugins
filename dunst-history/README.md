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
  Each notification shows its own image (an avatar, a cover, a screenshot)
  when it had one, otherwise its app's icon. See
  [Notification images](#notification-images).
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
- `busctl` (part of systemd) and `awk`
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

## Notification images

dunst's history doesn't keep images. A notification's image arrives either
as raw pixels (the `image-data` hint, used by Zen, Telegram, vesktop and most
Electron apps) or as a file. dunst keeps no copy of the pixels, and many
files are temporary: Chromium deletes its file when the notification closes.
So the plugin saves each image itself as the notification arrives:

- `scripts/capture.sh` runs a second `busctl monitor`. It copies every
  `Notify` call sent to the daemon, and the daemon's reply, which carries the
  id dunst gave the notification. Like the change feed, it only sees copies.
  It never delays a notification and never starts a daemon.
- The service pairs each call with its reply and keeps the image under that
  id, in a private folder under `/tmp`: `noctalia-dunst-history-<uid>/`,
  mode 700. `capture.sh` refuses the folder if another user owns it or if
  it's a symlink. The images are only needed while the notification is in
  dunst's history, and that history doesn't survive a reboot either.
  - **Pixels** are scaled down to at most 128 px and written as PNG. Decoding
    and scaling happen together: each source row is added into its output
    row as soon as it is decoded, then dropped. Memory stays around one slice
    of the image, whatever its size. The work runs in small slices across
    updates, because Noctalia stops a script callback after about 20 ms. A
    1024 px image takes a few seconds.
  - **Files** are copied right away.
  - **Identical images share one file.** Converted images are named by a
    checksum of their content; copied files by their path, size and
    modification time. A file is deleted once no notification uses it.
  - The image is picked in the order dunst uses: `image-data`, then
    `image-path`, then `app_icon`, then the old `icon_data`.
- An image can be a JSON line of several megabytes, and Noctalia drops very
  long lines. `capture.sh` writes such lines to `spool/` in the same folder
  and passes only the file name. The service reads that file, then deletes
  it.
- The panel shows the kept image. Without one, it shows dunst's `icon_path`
  while that file exists, then the app's icon (`noctalia.appIconPath` of the
  app name), then a bell.
- **An image is deleted once its notification is confirmed gone.** A
  notification that is still on screen isn't in the history yet, so "not in
  the history" alone doesn't prove it's gone. It counts as gone when it isn't
  in the history and one of these holds:
  - it was in the history before, so it was removed (from the panel,
    `dunstctl history-rm` or clear);
  - dunst signalled that it closed. dunst sends that signal only to the app
    that sent the notification, so it's missed when the app has already
    exited, as `notify-send` does;
  - nothing is on screen or waiting, which covers notifications that closed
    while the plugin wasn't watching.

  Images are also deleted when dunst restarts (its ids start over), and
  beyond 200, oldest first. **Show again** from the panel keeps the image.
  `dunstctl history-pop` from a terminal doesn't: that notification later
  shows its app's icon.

Notifications that arrived while the plugin wasn't running have no saved
image and show their app's icon.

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
