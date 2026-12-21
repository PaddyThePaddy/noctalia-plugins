# Notification Rules

dunst-style notification rules for [Noctalia](https://noctalia.dev). Match any
property of a notification and:

- play a **custom sound** (any file, or a sound-theme name),
- run a **script** with the notification in dunst-compatible variables,
- **override Noctalia's own behaviour** per rule: toast, history, Noctalia's
  notification sound, Do Not Disturb bypass, persistence and display time.

Rules are made in the plugin's panel, in a form with a field for each property
(app name, title, sound, script, popup, history ...). They can also be written
as text in **Settings → Plugins → Notification Rules** or in a dunstrc-style
rules file. The panel also shows every notification, the rules it matched and
what happened.

## Requirements

- Noctalia with plugin API 43 or newer (5.8+ recommended)
- `busctl` (part of systemd) to watch the session bus

## Quick start

1. Enable the plugin (`noctalia msg plugins enable paddy/notification-rules`).
2. Open the panel: switch on **Open rule editor** in Settings → Plugins →
   Notification Rules, use the **Notification Rules** bar widget or
   control-center tile (right click), or run
   `noctalia msg panel-toggle paddy/notification-rules:inspector`.
3. Go to **Rules → Add rule** and fill in the form:
   - **When a notification matches**: app name, title, body, urgency,
     category ... Empty fields match anything.
   - **Then do this**: a sound (pick a theme sound or type a file path, ▶
     plays it), a script, stop here.
   - **Noctalia's own behaviour**: show popup, keep in history, Noctalia's
     sound, show during Do Not Disturb, display time; **Silence completely**
     sets popup, history and sound to *No*.
   - **More keys**: anything else, in [rule syntax](#rule-syntax).

   Problems (bad patterns, duplicate names, overrides Noctalia can't apply)
   show up under **Check** while you type, and **Save** applies the rule
   right away.
4. Send yourself a notification (`notify-send -a Slack "a mention" hi`) and
   watch it in the **Recent** tab.

The fastest way to a rule: click a notification in **Recent** and use
**Create rule**, which fills in its app name.

In the rule list, the toggle on each rule enables or disables it, ↑ ↓ change
the order and the trash can deletes it (click twice).

## How rules are evaluated

- Rules run **in order**: the editor's rules top to bottom, then Settings
  rules sorted by name (prefix names with `10-`, `20-`, ... to order them),
  then the rules file in file order.
- All criteria of a rule must match. A rule without criteria matches every
  notification.
- For every property (sound, show_toast, save_history, ...) the **first matching
  rule that sets it wins**, the same as Noctalia's own notification filters. Put
  specific rules first and catch-all defaults last (e.g. `zz-default`).
- **Scripts of all matching rules run**, in order.
- `stop=true` ends evaluation after that rule.

## Where rules live

| Source        | Edited in                                    | Stored in                                                       |
| ------------- | -------------------------------------------- | --------------------------------------------------------------- |
| Rule editor   | the panel's **Rules** tab                    | `rules.json` in the plugin data folder (`~/.local/state/noctalia/plugins/data/paddy/notification-rules/`) |
| Settings      | Settings → Plugins → Notification Rules      | Noctalia's config (`[plugin_settings."paddy/notification-rules".rules]`) |
| Rules file    | any text editor                              | the file named in **Rules file**                                |

Settings and rules-file rules are listed read-only in the panel. **Edit in rule
editor** opens one in the form, and **Move all into editor** copies them all.
Once saved, an editor rule **replaces** any Settings or rules-file rule with the
same name. The panel then lists the replaced names so you can delete the
originals. The copy button under **Check** gives a rule in Settings syntax, for
`config.toml`.

## Rule syntax

The keys below are the same everywhere; the form's fields are named after them.
In Settings a rule is `key=value` pairs separated by `;`. Values may be
double-quoted (`summary="a; b"`, with `\"` and `\\` escapes); in unquoted values
`\;` is a literal semicolon.

The rules file uses dunstrc syntax:

```ini
[slack-mention]
appname = Slack
summary = "*mention*"
sound = ~/sounds/ping.ogg
script = ~/bin/on-mention.sh
```

`[global]`, `[urgency_low|normal|critical]`, `[experimental]` and similar dunst
sections are skipped, and dunst display options (`format`, `background`, ...)
are ignored with a warning, so you can point the plugin at an existing dunstrc.
See [examples/rules.conf](examples/rules.conf).

### Patterns

Text criteria are **case-insensitive shell globs matched against the whole
value**: `*` `?` `[abc]` `[!abc]`, `\` escapes. Prefix a value with:

- `re:` for a regular expression, searched anywhere in the value
  (`summary=re:^\[ALERT\]`). The ECMAScript syntax is the same one Noctalia's
  native filters use.
- `!` to negate (`appname=!firefox`).

Set `case_sensitive=true` on a rule to match case-sensitively.

### Match keys

| Key              | Matches                                                                           |
| ---------------- | --------------------------------------------------------------------------------- |
| `appname`        | the sending application's name                                                    |
| `summary`        | the title                                                                         |
| `body`           | the body text, after Noctalia's markup stripping (what you see in the toast)      |
| `text`           | summary **or** body                                                               |
| `icon`           | app icon, or the image path hint                                                  |
| `category`       | the `category` hint (e.g. `im.received`, `email.arrived`)                         |
| `desktop_entry`  | the `desktop-entry` hint (e.g. `org.mozilla.firefox`)                             |
| `stack_tag`      | `x-dunst-stack-tag` / `x-canonical-private-synchronous`                           |
| `hint:<name>`    | any hint, as text (`hint:x-kde-origin-name=*phone*`); absent hints never match    |
| `urgency`        | `low`, `normal`, `critical`, comma separated, `!` negates (`urgency=!low`)        |
| `transient`      | `true` / `false`                                                                  |
| `is_update`      | `true` when the notification replaces an earlier one (progress, edits)            |

dunst names are accepted too: `msg_urgency`, `match_transient`.

### Actions

| Key               | Effect                                                                                                    |
| ----------------- | --------------------------------------------------------------------------------------------------------- |
| `sound`           | a file (`/abs/path.ogg`, `~/x.wav`) or a sound-theme name (`message-new-instant`, `bell`, `complete` ...)  |
|                   | `none` plays no custom sound and keeps later rules from choosing one                                       |
| `sound_on_update` | also play the sound for replacing updates (off by default, so progress bars don't beep every second)      |
| `script`          | an executable path, or a shell command line (see [Scripts](#scripts))                                     |
| `stop`            | `true` stops evaluating later rules (dunst's `final` works too)                                           |
| `enabled`         | `false` disables the rule                                                                                 |

Sounds are played through Noctalia (wav, ogg/oga, flac, opus, mp3; at
Noctalia's `[audio] sound_volume`) unless **Sound player command** is set, e.g.
`pw-play --volume=0.6`. With **Respect Do Not Disturb** on, custom sounds are
muted during DND unless the rule has `bypass_dnd=true`. A rule with a custom
sound automatically mutes Noctalia's own notification sound for those
notifications (set `play_sound=true` to keep both).

### Noctalia overrides

| Key                 | Effect                                                                 |
| ------------------- | ---------------------------------------------------------------------- |
| `show_toast`        | `false` hides the popup                                                |
| `save_history`      | `false` keeps it out of the control-center history                     |
| `play_sound`        | Noctalia's own notification sound                                      |
| `bypass_dnd`        | show (and sound) during Do Not Disturb                                 |
| `allow_permanent`   | `false` forces a timeout on notifications that ask to stay forever     |
| `timeout`           | display time, dunst style: `10s`, `500ms`, `2m` (bare numbers = seconds) |
| `override_duration` | display time in milliseconds                                           |
| `suppress`          | `true` = no toast, no history, no sound                                |

dunst names are accepted too: `skip_display=true`, `history_ignore=true`.

#### How overrides are applied

Noctalia decides about toasts, history and its sound before any plugin can see a
notification, so these overrides are written as **native Noctalia filters** to
`~/.config/noctalia/zz-notification-rules.toml` (hot-reloaded by Noctalia;
removed when the plugin is disabled or **Apply Noctalia overrides** is turned
off). Your own filters keep working and keep their order, after the plugin's.

Native filters can only match a plain app name and a text pattern, so:

- `appname` / `desktop_entry` / `category` must be a plain name or `*name*`
  (Noctalia matches app names by substring).
- `summary` / `body` patterns work, but natively they are tried against summary
  **and** body (the inspector marks such rules *approximate*). `text` is exact.
- Rules that also need `urgency`, `icon`, `stack_tag`, `hint:*`, `transient`,
  `is_update`, regex app names or negation can still play sounds and run
  scripts, but their Noctalia overrides are ignored. The inspector shows this.
- Noctalia applies only the first matching filter. A filter inherits settings
  from later rules that certainly cover it too: catch-all rules, and rules for
  the same app without text patterns. Settings from other overlapping rules do
  not carry over, so keep rules that set Noctalia overrides specific.
- A catch-all rule with overrides also affects Noctalia's own internal toasts.
- If you edit notification filters in Noctalia's Settings window, Noctalia
  saves the whole filter list, generated filters included, into
  `~/.local/state/noctalia/settings.toml`, where the copies override the
  plugin. The inspector warns about this. Delete the `nrules-*` tables and the
  `filter_order` line from that file to fix it.

## Scripts

Like dunst, a script receives the notification as arguments and environment
variables:

```
script  <appname> <summary> <body> <icon> <urgency>
```

A `script` value naming an existing file is executed directly (`~` is expanded).
Anything else runs as a `/bin/sh -c` command line, where `$1`...`$5` are the
arguments above:

```
script=notify-send "Mirrored" "$2"
```

Scripts run once Noctalia has assigned the notification id (a few
milliseconds), with the timeout from **Script timeout**. Start long jobs in the
background yourself (`setsid -f ...`). Failures and their stderr appear in the
inspector and in Noctalia's log.

| Variable                                | Value                                                       |
| --------------------------------------- | ----------------------------------------------------------- |
| `DUNST_APP_NAME`                        | app name                                                    |
| `DUNST_SUMMARY` / `DUNST_BODY`          | summary / body (markup stripped)                            |
| `DUNST_ICON_PATH`                       | app icon or image path                                      |
| `DUNST_URGENCY`                         | `LOW` / `NORMAL` / `CRITICAL`                               |
| `DUNST_ID`                              | Noctalia's notification id (empty if it could not be read)  |
| `DUNST_PROGRESS`                        | `value` hint, `-1` when absent                              |
| `DUNST_CATEGORY` / `DUNST_DESKTOP_ENTRY`| hints                                                       |
| `DUNST_STACK_TAG`                       | stack tag                                                   |
| `DUNST_URLS`                            | links found in the body, one per line                       |
| `DUNST_TIMEOUT`                         | requested timeout (ms, `-1` = default)                      |
| `DUNST_TIMESTAMP`                       | unix time                                                   |
| `NOCTALIA_NOTIFICATION_*`               | `APP_NAME SUMMARY BODY BODY_RAW APP_ICON IMAGE_PATH ICON URGENCY` (lowercase) `ID REPLACES_ID IS_UPDATE CATEGORY DESKTOP_ENTRY STACK_TAG PROGRESS TIMEOUT TIMESTAMP TRANSIENT RESIDENT SENDER_PID URLS` |
| `NOCTALIA_NOTIFICATION_ACTIONS`         | one `key<TAB>label` line per action button                  |
| `NOCTALIA_NOTIFICATION_HINTS`           | all text/number/boolean hints as JSON                       |
| `NOCTALIA_NOTIFICATION_RULE`            | the rule this script belongs to                             |
| `NOCTALIA_NOTIFICATION_MATCHED_RULES`   | all matched rules, comma separated                          |
| `NOCTALIA_NOTIFICATION_SOUND`           | resolved custom sound file, if any                          |
| `NOCTALIA_NOTIFICATION_TEST`            | `true` for notifications sent with the `test` IPC event     |

See [examples/copy-otp.sh](examples/copy-otp.sh).

## Settings

| Setting                       | Default | Description                                                         |
| ----------------------------- | ------- | ------------------------------------------------------------------- |
| Open rule editor              | off     | switch on to open the rule editor panel; switches itself back off   |
| Rules (text form)             | empty   | name → rule (the panel's rule editor is easier)                     |
| Rules file                    | empty   | dunstrc-style file, reloaded when it changes                        |
| Apply Noctalia overrides      | on      | write native filters for the override keys                          |
| Respect Do Not Disturb        | on      | mute custom sounds during DND unless `bypass_dnd=true`              |
| Play sounds requested by apps | off     | play `sound-file` / `sound-name` hints when no rule picks a sound   |
| Sound player command          | empty   | external player instead of Noctalia, file appended as last argument |
| Script timeout                | 30 s    | 1-60 s                                                              |
| Inspector history size        | 50      | notifications kept in the inspector                                 |

Settings can also live in `config.toml`:

```toml
[plugin_settings."paddy/notification-rules"]
rules_file = "~/.config/noctalia/notification-rules.conf"

[plugin_settings."paddy/notification-rules".rules]
"10-slack" = "appname=Slack; summary=*mention*; sound=message-new-instant"
"20-spotify" = "appname=Spotify; suppress=true"
```

## IPC

```sh
P=paddy/notification-rules:service
noctalia msg plugin $P all reload          # re-read rules and resync native filters
noctalia msg plugin $P all pause           # pause custom sounds and scripts (also: resume, toggle)
noctalia msg plugin $P all clear-history   # clear the inspector
noctalia msg plugin $P all editor-save '[{"name":"slack","values":{"appname":"Slack","sound":"bell"}}]'  # replace the editor's rules
noctalia msg plugin $P all preview-sound message-new-instant   # play a sound value as a rule would
noctalia msg plugin $P all dry-run '{"appname":"Slack","summary":"a mention"}'   # match only
noctalia msg plugin $P all test '{"appname":"Slack","summary":"a mention","urgency":"critical"}'  # match and act
noctalia msg panel-toggle paddy/notification-rules:inspector
```

`test` / `dry-run` take JSON with `appname`, `summary`, `body`, `icon`,
`urgency`, `category`, `desktop_entry`, `stack_tag`, `transient`,
`replaces_id`, `hints`. They exercise the plugin's own sounds and scripts. To
check Noctalia overrides too, send a real notification:
`notify-send -a Slack "a mention" "hello"`.

Pausing only stops the plugin's sounds and scripts. Noctalia overrides keep
applying, since they live in Noctalia's config.

## How it works

The service runs `busctl --user monitor` on the session bus and reads every
`org.freedesktop.Notifications.Notify` call (and the reply carrying the id), so
it sees exactly what applications send to Noctalia without replacing
Noctalia's notification daemon.
