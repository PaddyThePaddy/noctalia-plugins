--!nonstrict
-- Dunst History - history panel.
--
--   noctalia msg panel-toggle paddy/dunst-history:history
--
-- Lists dunst's notification history (newest first, grouped by day) with a
-- search box. Click a notification to expand it: show it again (dunst pops
-- it back on screen), copy its text, open its link or remove it. The header
-- pauses / resumes dunst and clears the history. When dunst is not the
-- notification daemon, a banner explains why and offers to switch.

local history = require("./lib/history.luau")

local isOpen = false
local query = ""
local expanded = {} -- id -> true
local confirmClear = false
local flash = nil -- { text, untilMs }
-- the service's seen mark when the panel opened: cards newer than it keep
-- their unread border while the panel stays open, even though opening
-- marks everything seen
local openMark = nil
local counter = 0

local URGENCY_COLORS = { low = "on_surface_variant", normal = "primary", critical = "error" }

local function status()
  local s = noctalia.state.get("status")
  return type(s) == "table" and s or { daemon = "unknown", unseen = 0 }
end

local function entries()
  local e = noctalia.state.get("entries")
  return type(e) == "table" and e or {}
end

local function send(op, payload)
  counter += 1
  noctalia.state.set("command", { op = op, payload = payload, nonce = tostring(noctalia.nowMs()) .. "-p" .. tostring(counter) })
end

local function setFlash(text)
  flash = { text = text, untilMs = noctalia.nowMs() + 3000 }
end

-- ---------------------------------------------------------------------------
-- View helpers

local function caption(text, color, maxLines)
  return ui.label({ text = text, fontSize = 11, color = color or "on_surface_variant", maxLines = maxLines or 3 })
end

local function chip(text, color)
  return ui.row({ paddingH = 6, paddingV = 1, radius = 6, fill = "surface" }, {
    ui.label({ text = text, fontSize = 10, color = color or "on_surface_variant" }),
  })
end

local function banner(glyph, title, text, color, action)
  local children = {
    ui.row({ gap = 8, align = "center" }, {
      ui.glyph({ name = glyph, size = 16, color = color }),
      ui.label({ text = title, fontSize = 13, fontWeight = "bold", color = color, flexGrow = 1, maxLines = 2 }),
    }),
    caption(text, "on_surface_variant", 6),
  }
  if action ~= nil then
    table.insert(children, ui.row({ justify = "end" }, { action }))
  end
  return ui.column({ gap = 6, padding = 12, radius = 10, fill = "surface_variant", align = "stretch" }, children)
end

local function emptyState(glyph, title, text)
  return ui.column({ gap = 6, padding = 24, align = "center" }, {
    ui.glyph({ name = glyph, size = 28, color = "on_surface_variant" }),
    ui.label({ text = title, color = "on_surface_variant" }),
    text and caption(text) or ui.spacer({}),
  })
end

-- ---------------------------------------------------------------------------
-- Notification card

local THUMB = 40

-- The notification's own image (kept by the service, or dunst's icon file),
-- else its app's icon, else a bell.
local function thumbnail(e)
  if e.image ~= nil and e.image ~= "" then
    return ui.image({ path = e.image, width = THUMB, height = THUMB, radius = 8, fit = "cover" })
  elseif e.appIcon ~= nil and e.appIcon ~= "" then
    return ui.image({ path = e.appIcon, width = THUMB, height = THUMB, fit = "contain" })
  end
  return ui.column({ width = THUMB, height = THUMB, radius = 8, fill = "surface", align = "center", justify = "center" }, {
    ui.glyph({ name = "bell", size = 20, color = "on_surface_variant" }),
  })
end

local function entryCard(e, nowSec)
  local open = expanded[e.id] == true
  local unread = openMark ~= nil and history.isUnseen(e, openMark)
  local header = {
    ui.label({
      text = e.appName ~= "" and e.appName or "(no app name)",
      fontSize = 12,
      fontWeight = "bold",
      color = "on_surface",
      maxLines = 1,
      flexGrow = 1,
    }),
  }
  if e.urgency ~= "normal" then
    table.insert(header, chip(e.urgency, URGENCY_COLORS[e.urgency]))
  end
  table.insert(header, ui.label({ text = history.relativeText(e.time, nowSec), fontSize = 11, color = "on_surface_variant" }))

  local children = { ui.row({ gap = 8, align = "center" }, header) }
  if e.summary ~= "" then
    table.insert(children, ui.label({ text = e.summary, fontSize = 13, color = "on_surface", maxLines = open and 6 or 2 }))
  end
  if e.body ~= "" then
    table.insert(children, caption(e.body, nil, open and 40 or 3))
  end
  if e.progress ~= nil then
    table.insert(children, caption("progress " .. tostring(e.progress) .. "%"))
  end

  if open then
    local details = {}
    if e.time ~= nil then
      table.insert(details, os.date("%Y-%m-%d %H:%M:%S", e.time))
    end
    if e.category ~= "" then
      table.insert(details, "category " .. e.category)
    end
    if #details > 0 then
      table.insert(children, caption(table.concat(details, " · ")))
    end
    local buttons = {
      ui.button({
        text = "Show again",
        glyph = "bell-ringing",
        variant = "primary",
        controlSize = "sm",
        tooltip = "dunst shows it on screen again (and takes it out of the history until it closes)",
        onClick = function()
          send("pop", e.id)
        end,
      }),
      ui.button({
        text = "Copy",
        glyph = "copy",
        variant = "outline",
        controlSize = "sm",
        onClick = function()
          setFlash(noctalia.copyToClipboard(history.copyText(e), "text/plain") and "Copied" or "Could not copy")
          render()
        end,
      }),
    }
    if #e.urls > 0 then
      table.insert(buttons, ui.button({
        text = "Open link",
        glyph = "external-link",
        variant = "outline",
        controlSize = "sm",
        tooltip = e.urls[1],
        onClick = function()
          send("open-url", e.urls[1])
        end,
      }))
    end
    table.insert(buttons, ui.spacer({ flexGrow = 1 }))
    table.insert(buttons, ui.button({
      glyph = "trash",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Remove from history",
      onClick = function()
        expanded[e.id] = nil
        send("remove", e.id)
      end,
    }))
    table.insert(children, ui.row({ gap = 6, align = "center" }, buttons))
  end

  return ui.row({
    gap = 10,
    padding = 10,
    radius = 10,
    fill = "surface_variant",
    border = unread and "primary" or nil,
    borderWidth = unread and 2 or nil,
    align = "start",
    tooltip = history.tooltipText(e, open),
    onClick = function()
      expanded[e.id] = not open or nil
      render()
    end,
  }, {
    thumbnail(e),
    ui.column({ gap = 4, flexGrow = 1, align = "stretch" }, children),
  })
end

-- ---------------------------------------------------------------------------
-- Body

local function daemonBanner(s)
  if s.switching then
    return banner("loader", "Switching to dunst…", "Turning off Noctalia's notification daemon and starting dunst.", "primary")
  end
  if s.daemon == "other" then
    return banner(
      "bell-exclamation",
      tostring(s.server or "Another daemon") .. " is the notification daemon, not dunst",
      "Notifications go to it, so dunst has no history to show. Switching turns off Noctalia's notification "
        .. "daemon (Settings → Notifications → Notification Daemon) and starts dunst. To keep dunst after the "
        .. "next login, start it from your compositor (see the plugin's README).",
      "error",
      ui.button({
        text = "Switch to dunst",
        glyph = "arrows-exchange",
        variant = "primary",
        controlSize = "sm",
        onClick = function()
          send("use-dunst")
        end,
      })
    )
  elseif s.daemon == "none" then
    return banner(
      "bell-off",
      "No notification daemon is running",
      "Start dunst (for example `systemctl --user start dunst`), or add it to your compositor's autostart. "
        .. "The history appears here as soon as it runs.",
      "error",
      ui.button({
        text = "Start dunst",
        glyph = "player-play",
        variant = "primary",
        controlSize = "sm",
        onClick = function()
          send("use-dunst")
        end,
      })
    )
  end
  return nil
end

local function listItems(s)
  local all = entries()
  if s.daemon ~= "dunst" then
    return {}
  end
  if #all == 0 then
    local hint = "Notifications appear here once dunst closes them."
    if (s.displayed or 0) > 0 then
      hint = tostring(s.displayed) .. " on screen right now; they move here when they close."
    end
    return { emptyState("bell", "No notifications in the history", hint) }
  end
  local shown = {}
  for _, e in ipairs(all) do
    if history.matches(e, query) then
      table.insert(shown, e)
    end
  end
  if #shown == 0 then
    return { emptyState("search", "Nothing matches “" .. query .. "”") }
  end
  local nowSec = os.time()
  local items = {}
  for _, group in ipairs(history.groupByDay(shown, nowSec)) do
    table.insert(items, ui.label({ text = group.label, fontSize = 11, fontWeight = "bold", color = "primary" }))
    for _, e in ipairs(group.entries) do
      table.insert(items, entryCard(e, nowSec))
    end
  end
  return items
end

-- Takes the seen mark once per opening, before markSeen moves it (the status
-- may arrive after onOpen).
local function captureMark()
  local s = status()
  if isOpen and openMark == nil and s.daemon == "dunst" and s.seenMark ~= nil then
    openMark = s.seenMark
  end
end

function render()
  if not isOpen then
    return
  end
  captureMark()
  local s = status()
  local all = entries()

  local subtitle
  if s.daemon == "dunst" then
    subtitle = tostring(#all) .. (#all == 1 and " notification" or " notifications")
    if (s.displayed or 0) > 0 then
      subtitle ..= " · " .. tostring(s.displayed) .. " on screen"
    end
    if s.paused then
      subtitle ..= " · paused"
    end
  elseif s.daemon == "unknown" then
    subtitle = "connecting…"
  elseif s.daemon == "other" then
    subtitle = "dunst is not the notification daemon"
  else
    subtitle = "no notification daemon is running"
  end

  local headerButtons = {
    ui.glyph({ name = s.paused and "bell-off" or "bell", size = 20, color = s.paused and "tertiary" or "primary" }),
    ui.column({ gap = 0, flexGrow = 1 }, {
      ui.label({ text = "Notifications", fontSize = 16, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = subtitle, fontSize = 11, color = s.paused and "tertiary" or "on_surface_variant", maxLines = 1 }),
    }),
  }
  if s.daemon == "dunst" then
    table.insert(headerButtons, ui.button({
      glyph = s.paused and "bell" or "bell-off",
      variant = "ghost",
      tooltip = s.paused and "Resume notifications" or "Pause notifications (do not disturb)",
      onClick = function()
        send("toggle-pause")
      end,
    }))
    if #all > 0 then
      table.insert(headerButtons, ui.button({
        glyph = "trash",
        text = confirmClear and "Clear all?" or nil,
        variant = confirmClear and "primary" or "ghost",
        tooltip = confirmClear and "Click again to clear the whole history" or "Clear history",
        onClick = function()
          if confirmClear then
            confirmClear = false
            expanded = {}
            send("clear")
          else
            confirmClear = true
          end
          render()
        end,
      }))
    end
  end
  table.insert(headerButtons, ui.button({
    glyph = "x",
    variant = "ghost",
    tooltip = "Close",
    onClick = function()
      panel.close()
    end,
  }))

  local children = { ui.row({ gap = 8, align = "center" }, headerButtons) }

  local b = daemonBanner(s)
  if b ~= nil then
    table.insert(children, b)
  end
  if s.error ~= nil and s.error ~= "" then
    table.insert(children, caption(s.error, "error"))
  end
  if s.watch == "error" then
    table.insert(children, caption("Live updates are off (" .. tostring(s.watchError) .. "); refreshing every 15 s.", "error"))
  end

  if s.daemon == "dunst" and #all > 0 then
    table.insert(children, ui.input({
      key = "search",
      value = query,
      placeholder = "Search app, title or text",
      controlSize = "sm",
      onChange = function(v)
        query = v
        render()
      end,
    }))
  end

  table.insert(children, ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, listItems(s)))

  if flash ~= nil and noctalia.nowMs() < flash.untilMs then
    table.insert(children, caption(flash.text, "primary"))
  else
    flash = nil
  end

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

local function markSeen()
  captureMark()
  local s = status()
  if isOpen and s.daemon == "dunst" and (s.unseen or 0) > 0 then
    send("seen")
  end
end

function onOpen(_context)
  isOpen = true
  confirmClear = false
  send("refresh")
  markSeen()
  render()
end

function onClose()
  isOpen = false
  openMark = nil
  query = ""
  expanded = {}
  confirmClear = false
end

noctalia.state.watch("status", function()
  render()
end)

noctalia.state.watch("entries", function()
  markSeen()
  render()
end)
