# noctalia-plugins

Plugins for the [Noctalia](https://noctalia.dev) Wayland shell. This repository
is a Noctalia **plugin source**: add it once and enable the plugins you want.

| Plugin | Description |
| ------ | ----------- |
| [Notification Rules](notification-rules/) (`paddy/notification-rules`) | dunst-style notification rules: match any notification property, play custom sounds, run scripts, and override Noctalia's toast / history / sound / DND behaviour per rule. |

## Install

```sh
noctalia msg plugins source add paddy git https://github.com/<you>/noctalia-plugins
noctalia msg plugins enable paddy/notification-rules
```

Or in **Settings → Plugins → Add source**, then toggle the plugin on.

For local development, add the checkout as a `path` source instead (edits to
`.luau` files hot-reload):

```sh
noctalia msg plugins source add paddy-dev path ~/Projects/noctalia-plugins
```

## Development

The rule engine lives in plain modules (`notification-rules/lib/*.luau`) written
in the syntax shared by Luau and Lua 5.4, so it can be tested without Noctalia.
`tests/test_service.lua` runs the real entry scripts against a mocked host.

```sh
lua tests/run.lua                         # unit + integration tests (Lua 5.4)
noctalia plugins lint notification-rules  # manifest / settings lint
```

Bump `version` in both `notification-rules/plugin.toml` and `catalog.toml`
when releasing, so Noctalia offers the update.

## License

MIT
