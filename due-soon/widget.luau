--!nonstrict
-- Due Soon - bar widget.
--
-- Hidden while nothing is due within the window (Settings: "Days ahead").
-- Otherwise shows the most urgent item - an overdue todo.txt task, a running
-- or upcoming calendar event, a task due soon - as "<glyph> title · when".
-- Overdue turns it the theme's error color, today the primary color.
-- Click: the panel with everything due soon or overdue.

local due = require("./lib/due.luau")

local PANEL_ID = "paddy/due-soon:due"
local TOOLTIP_ROWS = 6

local loader = due.newLoader(noctalia)
local glyphShown = false

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function render()
  local nowSec = os.time()
  local items = loader:items(nowSec)
  local top = items[1]
  if top == nil then
    barWidget.setVisible(false)
    return
  end

  local glyph = ""
  if cfg("show_glyph", true) == true then
    glyph = cfg("glyph", "calendar-due")
    if type(glyph) ~= "string" then
      glyph = "calendar-due"
    end
  end

  local text = ""
  if cfg("show_text", true) == true then
    text = due.truncate(top.title, cfg("max_length", 32)) .. " · " .. due.whenText(top, nowSec)
  end
  if glyph == "" and text == "" then
    -- both switched off: keep something clickable
    glyph = "calendar-due"
  end

  if glyph ~= "" then
    barWidget.setGlyph(glyph)
    glyphShown = true
  elseif glyphShown then
    pcall(barWidget.setGlyph, "")
    glyphShown = false
  end
  barWidget.setText(text)

  local color = "on_surface"
  if top.overdue then
    color = "error"
  elseif top.ongoing or top.dayDelta <= 0 then
    color = "primary"
  end
  barWidget.setGlyphColor(color)

  local rows = {}
  for i, item in ipairs(items) do
    if i > TOOLTIP_ROWS then
      table.insert(rows, { key = "", value = "+" .. tostring(#items - TOOLTIP_ROWS) .. " more" })
      break
    end
    table.insert(rows, { key = due.whenText(item, nowSec), value = item.title })
  end
  barWidget.setTooltip(rows)
  barWidget.setVisible(true)
end

function update()
  render()
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onConfigChanged()
  render()
end

noctalia.setUpdateInterval(30 * 1000)
barWidget.setVisible(false)
render()
