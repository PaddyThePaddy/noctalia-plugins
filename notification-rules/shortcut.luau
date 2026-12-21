--!nonstrict
-- Notification Rules - control-center tile.
-- Click: pause / resume custom sounds and scripts. Right click: open the panel.

local PANEL_ID = "paddy/notification-rules:inspector"
local counter = 0

local function render()
  local paused = noctalia.state.get("paused") == true
  shortcut.setLabel(paused and "Rules paused" or "Notification rules")
  shortcut.setIcon("bell-cog", "bell-pause")
  shortcut.setActive(not paused)
  shortcut.setEnabled(true)
end

function onClick()
  counter += 1
  noctalia.state.set("command", { op = "toggle", nonce = tostring(noctalia.nowMs()) .. "-s" .. tostring(counter) })
end

function onRightClick()
  noctalia.togglePanel(PANEL_ID)
end

noctalia.state.watch("paused", function()
  render()
end)

render()
