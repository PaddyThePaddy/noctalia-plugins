# noctalia-plugins

Plugins for the [Noctalia](https://noctalia.dev) Wayland shell. This repository
is a Noctalia **plugin source**: add it once and enable the plugins you want.

| Plugin | Description |
| ------ | ----------- |
| [Notification Rules](notification-rules/) (`paddy/notification-rules`) | dunst-style notification rules: match any notification property, play custom sounds, run scripts, and override Noctalia's toast / history / sound / DND behaviour per rule. |
| [Idle Indicator](idle-indicator/) (`paddy/idle-indicator`) | Bar widget that is hidden while you are active and shows 🌙 (or your own text) once the session is idle, following swayidle's timeout and idle inhibitors. |
| [Dunst History](dunst-history/) (`paddy/dunst-history`) | Use dunst as the notification daemon and keep a history in Noctalia: a panel with dunst's history (search, show again, copy, open link, remove, clear) and a bar widget with the unread count and do-not-disturb toggle. |
| [Due Soon](due-soon/) (`paddy/due-soon`) | Bar widget for calendar events and todo.txt tasks with a `due:` date: hidden while nothing is due within your window, otherwise the most urgent item; click for everything due soon or overdue. |

## Install

```sh
noctalia msg plugins source add paddy git https://github.com/<you>/noctalia-plugins
noctalia msg plugins enable paddy/notification-rules
noctalia msg plugins enable paddy/idle-indicator
noctalia msg plugins enable paddy/dunst-history
noctalia msg plugins enable paddy/due-soon
```

Or in **Settings → Plugins → Add source**, then toggle the plugin on.

For local development, add the checkout as a `path` source instead (edits to
`.luau` files hot-reload):

```sh
noctalia msg plugins source add paddy-dev path ~/Projects/noctalia-plugins
```

## Development

The logic lives in plain modules (`*/lib/*.luau`) written
in the syntax shared by Luau and Lua 5.4, so it can be tested without Noctalia.
`tests/test_service.lua` runs the real entry scripts against a mocked host.

```sh
lua tests/run.lua                         # unit + integration tests (Lua 5.4)
noctalia plugins lint notification-rules idle-indicator dunst-history due-soon  # manifest / settings lint
```

Bump `version` in both the plugin's `plugin.toml` and `catalog.toml`
when releasing, so Noctalia offers the update.

## License

MIT
