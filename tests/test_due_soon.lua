-- Due Soon: todo.txt parsing, selection and order (lib/due.luau) and the bar
-- widget run against a mocked host.
return function(t)
  local root = ROOT or "."
  local dir = root .. "/due-soon"
  local due = assert(loadfile(dir .. "/lib/due.luau"))()

  local function at(y, m, d, h, mi)
    return os.time({ year = y, month = m, day = d, hour = h or 0, min = mi or 0 })
  end
  local NOW = at(2026, 12, 25, 10, 0)

  -- -------------------------------------------------------------------------
  -- todo.txt

  t.case("due: parses due tags, both spellings", function()
    local a = due.parseTask("(A) 2026-12-01 Buy gifts +xmas @town due:2026-12-24", 1)
    t.eq(a.text, "Buy gifts +xmas @town")
    t.eq(a.priority, "A")
    t.eq(a.due, "2026-12-24")
    t.eq(a.line, 1)

    local b = due.parseTask("Pay rent due: 2027-01-01 @home", 2)
    t.eq(b.text, "Pay rent @home")
    t.eq(b.due, "2027-01-01")
    t.eq(b.priority, nil)

    t.eq(due.parseTask("due:2026-12-30 first", 3).text, "first", "tag at the start")
    t.eq(due.parseTask("Shout DUE:2026-12-30", 3).due, "2026-12-30", "case-insensitive")
  end)

  t.case("due: skips done, undated and malformed", function()
    t.eq(due.parseTask("x 2026-12-20 Done thing due:2026-12-21", 1), nil, "completed")
    t.eq(due.parseTask("Nothing to see", 1), nil, "no due tag")
    t.eq(due.parseTask("   ", 1), nil, "blank")
    t.eq(due.parseTask("Bad due:2026-02-30", 1), nil, "invalid date")
    t.eq(due.parseTask("Bad due:2026-13-01", 1), nil, "invalid month")
    t.eq(due.parseTask("Bad due:2026-12-255", 1), nil, "trailing digit")
    t.eq(due.parseTask("overdue:2026-12-01 not a due tag", 1), nil, "must be its own word")
    t.truthy(due.parseTask("xylophone lesson due:2026-12-26", 1), "x only means done when followed by a space")
    t.eq(due.parseTask("due:2026-12-26", 1).text, "(untitled task)")
  end)

  t.case("due: parseTodo keeps line numbers, handles CRLF", function()
    local tasks = due.parseTodo("a due:2026-12-26\r\nx b due:2026-12-26\n\nc\nd due: 2026-12-27")
    t.eq(#tasks, 2)
    t.eq(tasks[1].text, "a")
    t.eq(tasks[2].line, 5)
  end)

  -- -------------------------------------------------------------------------
  -- selection

  local tasks = due.parseTodo(table.concat({
    "(B) Later due:2026-12-31",
    "Overdue thing due:2026-12-20",
    "(A) Today A due:2026-12-25",
    "Today plain due:2026-12-25",
    "Tomorrow due:2026-12-26",
  }, "\n"))
  local events = {
    { id = "past", title = "Ended", startMs = at(2026, 12, 25, 8) * 1000, endMs = at(2026, 12, 25, 9) * 1000 },
    { id = "now", title = "Standup", startMs = at(2026, 12, 25, 9, 30) * 1000, endMs = at(2026, 12, 25, 10, 30) * 1000 },
    { id = "soon", title = "Lunch", startMs = at(2026, 12, 25, 10, 20) * 1000, endMs = at(2026, 12, 25, 11) * 1000, calendarName = "Home" },
    { id = "far", title = "Trip", startMs = at(2027, 1, 10) * 1000, endMs = at(2027, 1, 11) * 1000, allDay = true },
    { id = "d2", title = "Party", startMs = at(2026, 12, 27, 19) * 1000, endMs = at(2026, 12, 27, 23) * 1000 },
  }

  local function titles(items)
    local out = {}
    for _, i in ipairs(items) do
      table.insert(out, i.title)
    end
    return table.concat(out, ",")
  end

  t.case("due: window, overdue and order", function()
    local items = due.collect(tasks, events, NOW, 3)
    t.eq(titles(items), "Overdue thing,Today A,Today plain,Standup,Lunch,Tomorrow,Party")
    t.truthy(items[1].overdue)
    t.truthy(items[4].ongoing)

    t.eq(titles(due.collect(tasks, events, NOW, 0)), "Overdue thing,Today A,Today plain,Standup,Lunch", "0 = today only")
    t.eq(titles(due.collect(tasks, {}, NOW, 6)), "Overdue thing,Today A,Today plain,Tomorrow,Later")
    t.eq(#due.collect({}, {}, NOW, 3), 0, "nothing: empty")
  end)

  t.case("due: when / section texts", function()
    local items = due.collect(tasks, events, NOW, 3)
    t.eq(due.whenText(items[1], NOW), "5d overdue")
    t.eq(due.whenText(items[2], NOW), "today")
    t.eq(due.whenText(items[4], NOW), "now")
    t.eq(due.whenText(items[5], NOW), "in 20m")
    t.eq(due.whenText(items[6], NOW), "tomorrow")
    t.eq(due.whenText(items[7], NOW), "in 2d")
    t.eq(due.sectionLabel(items[1]), "Overdue")
    t.eq(due.sectionLabel(items[4]), "Today")
    t.eq(due.sectionLabel(items[6]), "Tomorrow")
    t.truthy(due.detailText(items[5]):find("10:20–11:00 · Home", 1, true), due.detailText(items[5]))
    t.truthy(due.detailText(items[2]):find("priority A", 1, true))
  end)

  t.case("due: truncate is UTF-8 aware", function()
    t.eq(due.truncate("short", 10), "short")
    t.eq(due.truncate("abcdefgh", 5), "abcd…")
    t.eq(due.truncate("ééééé€", 4), "ééé…")
    t.eq(due.truncate("abcdefgh", 0), "abcdefgh", "0 = no limit")
  end)

  -- -------------------------------------------------------------------------
  -- widget.luau against a mocked host

  local function newWidget(config, files, calendar)
    local h = {
      config = config,
      files = files or {},
      calendar = calendar,
      reads = 0,
      visible = nil,
      text = nil,
      glyph = nil,
      color = nil,
      tooltip = nil,
      toggled = nil,
    }
    local noctalia = {
      getConfig = function(k)
        return h.config[k]
      end,
      expandPath = function(p)
        return (p:gsub("^~", "/home/u"))
      end,
      fileInfo = function(p)
        local f = h.files[p]
        if f == nil then
          return nil
        end
        return { size = #f, mtime = 1, isDir = false }
      end,
      readFile = function(p)
        h.reads = h.reads + 1
        return h.files[p]
      end,
      calendarEvents = function()
        return h.calendar
      end,
      setUpdateInterval = function() end,
      togglePanel = function(id)
        h.toggled = id
      end,
    }
    local barWidget = {
      setVisible = function(v)
        h.visible = v
      end,
      setText = function(s)
        h.text = s
      end,
      setGlyph = function(g)
        h.glyph = g
      end,
      setGlyphColor = function(c)
        h.color = c
      end,
      setTooltip = function(rows)
        h.tooltip = rows
      end,
    }
    local fakeOs = setmetatable({
      time = function(tbl)
        if tbl == nil then
          return NOW
        end
        return os.time(tbl)
      end,
    }, { __index = os })
    local env = setmetatable({
      noctalia = noctalia,
      barWidget = barWidget,
      os = fakeOs,
      require = function(name)
        t.eq(name, "./lib/due.luau")
        return due
      end,
    }, { __index = _G })
    local chunk = assert(loadfile(dir .. "/widget.luau", "t", env))
    chunk()
    h.env = env
    return h
  end

  local base = { todo_path = "~/todo.txt", days_before = 3, include_calendar = true, show_glyph = true, glyph = "calendar-due", show_text = true, max_length = 32 }

  t.case("widget: hidden when nothing is due", function()
    local h = newWidget(base, { ["/home/u/todo.txt"] = "Far away due:2027-06-01\nx done due:2026-12-01\n" }, {})
    t.eq(h.visible, false)
    h.env.update()
    t.eq(h.visible, false)
  end)

  t.case("widget: shows the most urgent item and opens the panel", function()
    local h = newWidget(base, { ["/home/u/todo.txt"] = "Tomorrow task due:2026-12-26\n" }, events)
    t.eq(h.visible, true)
    t.eq(h.text, "Standup · now")
    t.eq(h.glyph, "calendar-due")
    t.eq(h.color, "primary")
    t.eq(h.tooltip[1].value, "Standup")
    h.env.onClick()
    t.eq(h.toggled, "paddy/due-soon:due")

    h.files["/home/u/todo.txt"] = "Late one due:2026-12-24\n"
    h.env.update()
    t.eq(h.text, "Late one · 1d overdue")
    t.eq(h.color, "error")
  end)

  t.case("widget: todo.txt read again only when it changes", function()
    local h = newWidget(base, { ["/home/u/todo.txt"] = "a due:2026-12-25\n" }, nil)
    t.eq(h.reads, 1)
    h.env.update()
    h.env.update()
    t.eq(h.reads, 1, "same size / mtime: cached")
    h.files["/home/u/todo.txt"] = "ab due:2026-12-25\n"
    h.env.update()
    t.eq(h.reads, 2)
    t.eq(h.text, "ab · today")
  end)

  t.case("widget: glyph toggle, text off, calendar off", function()
    local cfg = {}
    for k, v in pairs(base) do
      cfg[k] = v
    end
    cfg.show_glyph = false
    cfg.include_calendar = false
    local h = newWidget(cfg, { ["/home/u/todo.txt"] = "A long title for a task due:2026-12-25\n" }, events)
    t.eq(h.glyph, nil, "no glyph set")
    t.eq(h.text, "A long title for a task · today", "calendar ignored")

    cfg.show_glyph = true
    cfg.max_length = 6
    h.env.onConfigChanged()
    t.eq(h.glyph, "calendar-due")
    t.eq(h.text, "A lon… · today")

    cfg.show_glyph = false
    h.env.onConfigChanged()
    t.eq(h.glyph, "", "glyph cleared when switched off")

    cfg.show_text = false
    h.env.onConfigChanged()
    t.eq(h.text, "")
    t.eq(h.glyph, "calendar-due", "both off: glyph stays so it can be clicked")
  end)

  t.case("widget: missing todo.txt and unsynced calendar stay hidden", function()
    local h = newWidget(base, {}, nil)
    t.eq(h.visible, false)
  end)
end
