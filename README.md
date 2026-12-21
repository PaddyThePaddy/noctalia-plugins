# noctalia-plugins

Plugins for the [Noctalia](https://noctalia.dev) Wayland shell. This repository
is a Noctalia **plugin source**: add it once and enable the plugins you want.

| Plugin | Description |
| ------ | ----------- |
| [Notification Rules](notification-rules/) (`paddy/notification-rules`) | dunst-style notification rules: match any notification property, play custom sounds, run scripts, and override Noctalia's toast / history / sound / DND behaviour per rule. |
| [Idle Indicator](idle-indicator/) (`paddy/idle-indicator`) | Bar widget that is hidden while you are active and shows 🌙 (or your own text) once the session is idle, following swayidle's timeout and idle inhibitors. |

## Install

```sh
noctalia msg plugins source add paddy git https://github.com/<you>/noctalia-plugins
noctalia msg plugins enable paddy/notification-rules
noctalia msg plugins enable paddy/idle-indicator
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
noctalia plugins lint notification-rules idle-indicator  # manifest / settings lint
```

Bump `version` in both the plugin's `plugin.toml` and `catalog.toml`
when releasing, so Noctalia offers the update.

## License

MIT
