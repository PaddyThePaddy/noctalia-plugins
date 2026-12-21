--!nonstrict
-- Notification Rules - bar widget.
-- Click: open the inspector panel. Right click: pause / resume.

local PANEL_ID = "paddy/notification-rules:inspector"
local counter = 0

local function render()
  local status = noctalia.state.get("status")
  local paused = type(status) == "table" and status.paused == true
  local glyph = noctalia.getConfig("glyph") or "bell-cog"
  local broken = type(status) == "table"
    and ((status.invalidCount or 0) > 0 or (status.monitor ~= nil and status.monitor.state == "error"))

  barWidget.setGlyph(paused and "bell-pause" or glyph)

  local text = ""
  if noctalia.getConfig("show_count") then
    local history = noctalia.state.get("history")
    local count = 0
    if type(history) == "table" then
      for _, e in ipairs(history) do
        if type(e.matched) == "table" and #e.matched > 0 then
          count += 1
        end
      end
    end
    if count > 0 then
      text = tostring(count)
    end
  end
  barWidget.setText(text)

  local tip = "Notification Rules"
  if paused then
    tip ..= " (paused)"
  elseif broken then
    tip ..= " - needs attention, open the panel"
  end
  barWidget.setTooltip(tip)
end

function onClick()
  noctalia.togglePanel(PANEL_ID)
end

function onRightClick()
  counter += 1
  noctalia.state.set("command", { op = "toggle", nonce = tostring(noctalia.nowMs()) .. "-w" .. tostring(counter) })
end

noctalia.state.watch("status", function()
  render()
end)
noctalia.state.watch("history", function()
  render()
end)

render()
