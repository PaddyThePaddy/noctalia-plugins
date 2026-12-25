# Due Soon

A bar widget for what is coming up: events from Noctalia's calendar and
tasks from a [todo.txt](https://github.com/todotxt/todo.txt) file that carry
a due date.

- **Nothing due within your window → the widget is hidden.** It takes no
  space on the bar.
- Otherwise it shows the **most urgent item**, for example
  `Pay rent · tomorrow` or `Standup · in 20m`. The glyph turns red while
  something is overdue and takes the primary color when something is due
  today.
- The tooltip lists the next few items. **Click** to open the panel with
  everything overdue or due soon, grouped into Overdue / Today / Tomorrow /
  later days.

## todo.txt

Unfinished lines (not starting with `x `) with a due date are read. Both
spellings work, anywhere in the line:

```
(A) 2026-12-01 Buy gifts +xmas @town due:2026-12-24
Pay rent due: 2027-01-01
```

Overdue tasks always show, whatever the window. The file is read again
whenever its size or modification time changes (checked every 30 s).

## Calendar

Events come from the accounts set up in **Settings → Calendar** (CalDAV,
Google, iCloud, ICS, vdir). An event shows while it is running, or once it
starts within the days ahead. Noctalia's calendar is read-only for plugins.
Until it has synced once, the panel says so.

## Settings

Plugin settings (**Settings → Plugins → Due Soon**), used by the widget and
the panel:

| Setting | Default | |
| ------- | ------- | - |
| todo.txt file | `~/todo.txt` | Empty = calendar only |
| Days ahead | 3 | 0 = today only |
| Include calendar events | on | |

Widget settings (per placed widget, in the bar's widget settings):

| Setting | Default | |
| ------- | ------- | - |
| Show glyph / Glyph | on / `calendar-due` | |
| Show most urgent item | on | Off = glyph only |
| Maximum title length | 32 | Advanced; 0 = no limit |

Open the panel from a keybinding:

```sh
noctalia msg panel-toggle paddy/due-soon:due
```
