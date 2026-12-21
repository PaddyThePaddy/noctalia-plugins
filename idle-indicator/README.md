# Idle Indicator

A bar widget that is **completely hidden while you are using the computer** and
shows 🌙 (or any text / glyph you choose) once the session has been idle for
the timeout. The next key press or mouse move hides it again.

## How idle is decided (follows swayidle)

- **Same detection as swayidle**: the compositor's `ext-idle-notify-v1`
  protocol, through `noctalia.idle.watch`. Idle inhibitors are honored, as in
  swayidle: a fullscreen video, a game, or Noctalia's caffeine stops the
  session from counting as idle. (Noctalia also honors
  `org.freedesktop.ScreenSaver` inhibits, which swayidle does not.)
- **Same timeout as swayidle** (with *Idle timeout* = 0, the default): the
  widget reads the running `swayidle` and takes its **shortest** `timeout`
  event, from both places swayidle reads events:
  - its command line (`swayidle -w timeout 300 '…'`, e.g. from your
    compositor config), and
  - its config file: `-C <path>`, else `$XDG_CONFIG_HOME/swayidle/config`
    (default `~/.config/swayidle/config`), else `~/.swayidle/config`.

  The value is re-read every minute, so editing the config and restarting
  swayidle is picked up. If swayidle is not running, its default config file is
  still read; if no timeout is found at all, 5 minutes is used.
- Set *Idle timeout* to a number of seconds to use your own value instead.

Not followed: `swayidle`'s `SIGUSR1` ("go idle now") and `idlehint`.

swayidle itself is not required: without it, set a fixed *Idle timeout* (or
the 5-minute fallback is used). Discovery uses `pgrep`, `sed`, `tr` and
`readlink`, which every Linux system has.

## Settings (Settings → Plugins → Idle Indicator)

| Setting | Default | Meaning |
| ------- | ------- | ------- |
| Text | `🌙` | Shown while idle. Any characters or emoji. |
| Show glyph | off | Also show an icon from Noctalia's glyph set. |
| Glyph | `moon` | The icon used when *Show glyph* is on. |
| Idle timeout (seconds) | `0` | `0` follows swayidle; otherwise a fixed timeout. |
| Ignore idle inhibitors (advanced) | off | Count only real input, unlike swayidle. Needs a compositor with ext-idle-notify v2. |

The tooltip shows when idle started and which timeout is in use; the plugin
log line `idle-indicator: idle after …` shows where the timeout came from.

## Files

- `widget.luau`: the bar widget
- `lib/swayidle.luau`: swayidle argument / config parsing (tested in
  `tests/test_idle_indicator.lua`)
- `scripts/swayidle-procs.sh`: lists running swayidle processes (argv, cwd,
  config-related environment) from `/proc`
