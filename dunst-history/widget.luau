--!nonstrict
-- Dunst History - bar widget.
-- Shows a bell with the number of notifications added to dunst's history
-- since the panel was last opened. Bell-off while dunst is paused, an
-- exclamation mark when dunst is not the notification daemon. With
-- "Highlight unread" on, the bell takes the theme's primary color while there
-- are unread notifications.
-- Click: open the history panel. Right click: pause / resume dunst.

local PANEL_ID = "paddy/dunst-history:history"
local counter = 0

local function render()
  local s = noctalia.state.get("status")
  if type(s) ~= "table" then
    s = { daemon = "unknown", unseen = 0 }
  end
  local glyph = noctalia.getConfig("glyph") or "bell"
  local tip
  if s.daemon == "dunst" then
    if s.paused then
      glyph = "bell-off"
      tip = "dunst is paused (right click to resume)"
    else
      tip = "Notification history"
    end
  elseif s.daemon == "unknown" then
    tip = "Notification history (connecting…)"
  else
    glyph = "bell-exclamation"
    tip = "dunst is not the notification daemon - click for details"
  end

  local unseen = tonumber(s.unseen) or 0
  local text = ""
  if noctalia.getConfig("show_count") ~= false and unseen > 0 then
    text = unseen > 99 and "99+" or tostring(unseen)
    tip ..= " · " .. tostring(unseen) .. " new"
  end
  barWidget.setGlyph(glyph)
  -- "on_surface" in the default mode keeps the widget's configured color
  local highlight = unseen > 0 and noctalia.getConfig("highlight_unread") ~= false
  barWidget.setGlyphColor(highlight and "primary" or "on_surface")
  barWidget.setText(text)
  barWidget.setTooltip(tip)
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  counter += 1
  noctalia.state.set("command", { op = "toggle-pause", nonce = tostring(noctalia.nowMs()) .. "-w" .. tostring(counter) })
end

noctalia.state.watch("status", function()
  render()
end)

render()
