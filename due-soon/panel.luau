--!nonstrict
-- Due Soon - panel.
--
--   noctalia msg panel-toggle paddy/due-soon:due
--
-- Everything overdue or due within the window, most urgent first, grouped
-- into Overdue / Today / Tomorrow / later days. Tasks come from todo.txt
-- (unfinished lines with a due: date), events from Noctalia's calendar.

local due = require("./lib/due.luau")

local loader = due.newLoader(noctalia)
local isOpen = false

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function caption(text, color, maxLines)
  return ui.label({ text = text, fontSize = 11, color = color or "on_surface_variant", maxLines = maxLines or 2 })
end

local function itemRow(item, nowSec)
  local accent = "on_surface_variant"
  if item.overdue then
    accent = "error"
  elseif item.ongoing or item.dayDelta <= 0 then
    accent = "primary"
  end
  local glyph = item.kind == "task" and "checkbox" or "calendar-event"
  if item.kind == "event" and item.ongoing then
    glyph = "clock-play"
  end

  local tip = item.title
  if item.kind == "event" and type(item.source.url) == "string" and item.source.url ~= "" then
    tip = tip .. "\n" .. item.source.url
  elseif item.kind == "task" and item.source.line then
    tip = tip .. "\ntodo.txt line " .. tostring(item.source.line)
  end

  return ui.row({
    key = item.kind .. ":" .. tostring(item.source.id or item.source.line) .. ":" .. tostring(item.sortMs),
    gap = 10,
    padding = 10,
    radius = 10,
    align = "center",
    fill = "surface_variant",
    border = item.overdue and "error" or nil,
    borderWidth = item.overdue and 1 or nil,
    tooltip = tip,
  }, {
    ui.glyph({ name = glyph, size = 18, color = accent }),
    ui.column({ gap = 2, flexGrow = 1 }, {
      ui.label({ text = item.title, fontSize = 13, color = "on_surface", maxLines = 2 }),
      caption(due.detailText(item)),
    }),
    ui.label({ text = due.whenText(item, nowSec), fontSize = 11, fontWeight = "bold", color = accent }),
  })
end

local function emptyState(text)
  return ui.column({ gap = 6, padding = 24, align = "center" }, {
    ui.glyph({ name = "calendar-check", size = 28, color = "on_surface_variant" }),
    ui.label({ text = "Nothing due", color = "on_surface_variant" }),
    caption(text, nil, 3),
  })
end

local function windowText(days)
  if days <= 0 then
    return "today"
  elseif days == 1 then
    return "today or tomorrow"
  end
  return "in the next " .. tostring(days) .. " days"
end

local function openTodo(path)
  noctalia.runAsync({ "xdg-open", path }, function(_res) end, 5000)
end

function render()
  if not isOpen then
    return
  end
  local nowSec = os.time()
  local items, st = loader:items(nowSec)
  local days = math.max(0, math.floor(tonumber(cfg("days_before", 3)) or 0))

  local overdue = 0
  for _, item in ipairs(items) do
    if item.overdue then
      overdue = overdue + 1
    end
  end
  local subtitle
  if #items == 0 then
    subtitle = "nothing due " .. windowText(days)
  else
    subtitle = tostring(#items) .. (#items == 1 and " item" or " items")
    if overdue > 0 then
      subtitle = subtitle .. " · " .. tostring(overdue) .. " overdue"
    end
  end

  local header = {
    ui.glyph({ name = "calendar-due", size = 20, color = overdue > 0 and "error" or "primary" }),
    ui.column({ gap = 0, flexGrow = 1 }, {
      ui.label({ text = "Due soon", fontSize = 16, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = subtitle, fontSize = 11, color = "on_surface_variant", maxLines = 1 }),
    }),
  }
  if st.todoPath ~= nil and st.todoError == nil then
    table.insert(header, ui.button({
      glyph = "file-text",
      variant = "ghost",
      tooltip = "Open " .. st.todoPath,
      onClick = function()
        openTodo(st.todoPath)
      end,
    }))
  end
  table.insert(header, ui.button({
    glyph = "settings",
    variant = "ghost",
    tooltip = "Settings",
    onClick = function()
      noctalia.openSettings()
    end,
  }))
  table.insert(header, ui.button({
    glyph = "x",
    variant = "ghost",
    tooltip = "Close",
    onClick = function()
      panel.close()
    end,
  }))

  local children = { ui.row({ gap = 8, align = "center" }, header) }

  if st.todoError ~= nil then
    table.insert(children, caption("todo.txt " .. st.todoError, "error", 3))
  end
  if st.calendar == "waiting" then
    table.insert(children, caption("Calendar not synced yet (or no calendar account in Settings → Calendar).", "on_surface_variant", 2))
  end

  local list = {}
  if #items == 0 then
    local sources = {}
    if st.todoPath ~= nil then
      table.insert(sources, tostring(st.tasks) .. " task(s) with a due date in todo.txt")
    end
    if st.calendar == "ok" then
      table.insert(sources, tostring(st.events) .. " calendar event(s)")
    end
    local hint = "Nothing overdue or due " .. windowText(days) .. "."
    if #sources > 0 then
      hint = hint .. " Checked " .. table.concat(sources, " and ") .. "."
    end
    table.insert(list, emptyState(hint))
  else
    local section = nil
    for _, item in ipairs(items) do
      local label = due.sectionLabel(item)
      if label ~= section then
        section = label
        table.insert(list, ui.label({
          key = "section:" .. label,
          text = label,
          fontSize = 11,
          fontWeight = "bold",
          color = label == "Overdue" and "error" or "primary",
        }))
      end
      table.insert(list, itemRow(item, nowSec))
    end
  end
  table.insert(children, ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, list))

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

function update()
  render()
end

function onOpen(_context)
  isOpen = true
  render()
end

function onClose()
  isOpen = false
end

function onConfigChanged()
  render()
end

noctalia.setUpdateInterval(30 * 1000)
