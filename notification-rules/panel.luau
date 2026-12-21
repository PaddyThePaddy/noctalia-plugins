--!nonstrict
-- Notification Rules - inspector panel.
--
--   noctalia msg panel-toggle paddy/notification-rules:inspector
--
-- "Recent" lists the notifications the service saw, the rules that matched
-- and what happened (sound played / muted, script exit codes). "Copy as rule"
-- puts a ready-made rule for that notification on the clipboard.
-- "Rules" lists every rule with its errors, warnings and how it maps onto
-- Noctalia's native filters.

local tab = "recent"
local isOpen = false
local expanded = {} -- history seq -> true
local flash = nil -- { text, until }
local commandCounter = 0

local URGENCY_COLORS = { low = "on_surface_variant", normal = "primary", critical = "error" }

local function status()
  local s = noctalia.state.get("status")
  if type(s) ~= "table" then
    return {
      monitor = { state = "starting", message = "" },
      native = { state = "idle", message = "" },
      paused = false,
      rules = {},
      fileErrors = {},
      ruleCount = 0,
      invalidCount = 0,
    }
  end
  return s
end

local function history()
  local h = noctalia.state.get("history")
  if type(h) ~= "table" then
    return {}
  end
  return h
end

local function send(op, payload)
  commandCounter += 1
  noctalia.state.set("command", {
    op = op,
    payload = payload,
    nonce = tostring(noctalia.nowMs()) .. "-" .. tostring(commandCounter),
  })
end

-- ---------------------------------------------------------------------------
-- Rule template for "Copy as rule"

local function globEscape(s)
  return (string.gsub(s, "[%*%?%[%]\\]", "\\%0"))
end

local function specValue(s)
  if string.find(s, '[;"\n]') or string.match(s, "^%s") or string.match(s, "%s$") then
    return '"' .. string.gsub(string.gsub(s, "\\", "\\\\"), '"', '\\"') .. '"'
  end
  return s
end

local function ruleTemplate(e)
  local parts = {}
  if e.appName ~= nil and e.appName ~= "" then
    table.insert(parts, "appname=" .. specValue(globEscape(e.appName)))
  elseif e.desktopEntry ~= nil and e.desktopEntry ~= "" then
    table.insert(parts, "desktop_entry=" .. specValue(globEscape(e.desktopEntry)))
  end
  if e.summary ~= nil and e.summary ~= "" then
    local summary = string.gsub(e.summary, "\n.*", "")
    summary = string.gsub(summary, "…$", "")
    table.insert(parts, "summary=" .. specValue(globEscape(summary) .. "*"))
  end
  table.insert(parts, "sound=message-new-instant")
  return table.concat(parts, "; ")
end

-- ---------------------------------------------------------------------------
-- Small view helpers

local function caption(text, color)
  return ui.label({ text = text, fontSize = 11, color = color or "on_surface_variant", maxLines = 3 })
end

local function chip(text, color)
  return ui.row({ paddingH = 6, paddingV = 1, radius = 6, fill = "surface_variant" }, {
    ui.label({ text = text, fontSize = 10, color = color or "on_surface_variant" }),
  })
end

local function iconLine(glyph, text, color)
  return ui.row({ gap = 6, align = "start" }, {
    ui.glyph({ name = glyph, size = 13, color = color or "on_surface_variant" }),
    ui.label({ text = text, fontSize = 11, color = color or "on_surface_variant", maxLines = 3, flexGrow = 1 }),
  })
end

local function card(children, onClick)
  return ui.column({
    gap = 4,
    padding = 10,
    radius = 10,
    fill = "surface_variant",
    align = "stretch",
    onClick = onClick,
  }, children)
end

local function timeText(t)
  if type(t) ~= "number" then
    return ""
  end
  return os.date("%H:%M:%S", t)
end

-- ---------------------------------------------------------------------------
-- Recent tab

local SOUND_TEXT = {
  played = "played",
  muted = "muted",
  failed = "failed",
  skipped = "skipped",
  checking = "checking Do Not Disturb…",
}

local function soundLine(s)
  local glyph = (s.status == "played") and "volume" or "volume-off"
  local color = s.status == "failed" and "error" or "on_surface_variant"
  local text = "sound " .. tostring(s.value) .. ": " .. (SOUND_TEXT[s.status] or tostring(s.status))
  if s.detail ~= nil and s.detail ~= "" and s.detail ~= "loading" then
    text ..= " (" .. tostring(s.detail) .. ")"
  end
  if s.origin == "hint" then
    text ..= " [app hint]"
  end
  return iconLine(glyph, text, color)
end

local function scriptLine(rec)
  local color = "on_surface_variant"
  local text = "script (" .. rec.rule .. "): " .. rec.status
  if rec.exitCode ~= nil and rec.status ~= "ok" then
    text ..= " exit " .. tostring(rec.exitCode)
  end
  if rec.status == "failed" or rec.status == "timeout" then
    color = "error"
  end
  if rec.stderr ~= nil then
    text ..= " - " .. rec.stderr
  end
  return iconLine("terminal", text, color)
end

local function historyCard(e)
  local header = {
    ui.label({ text = timeText(e.time), fontSize = 11, color = "on_surface_variant" }),
    ui.label({
      text = (e.appName ~= nil and e.appName ~= "") and e.appName or "(no app name)",
      fontSize = 13,
      fontWeight = "bold",
      color = "on_surface",
      maxLines = 1,
      flexGrow = 1,
    }),
    chip(e.urgency or "normal", URGENCY_COLORS[e.urgency] or "on_surface_variant"),
  }
  if e.isUpdate then
    table.insert(header, chip("update"))
  end
  if e.test then
    table.insert(header, chip(e.dryRun and "dry run" or "test", "tertiary"))
  end
  if e.paused then
    table.insert(header, chip("paused", "tertiary"))
  end

  local children = {
    ui.row({ gap = 8, align = "center" }, header),
  }
  if e.summary ~= nil and e.summary ~= "" then
    table.insert(children, ui.label({ text = e.summary, fontSize = 12, color = "on_surface", maxLines = 2 }))
  end
  if e.body ~= nil and e.body ~= "" then
    table.insert(children, caption(e.body))
  end

  if #e.matched > 0 then
    table.insert(children, iconLine("filter", "matched: " .. table.concat(e.matched, ", "), "primary"))
  else
    table.insert(children, iconLine("filter", "no rule matched"))
  end
  if e.slow ~= nil and #e.slow > 0 then
    table.insert(children, iconLine("alert-triangle",
      "pattern too slow for this notification, treated as no match: " .. table.concat(e.slow, ", "), "error"))
  end
  if e.truncated then
    table.insert(children, iconLine("alert-triangle",
      "rule evaluation stopped early (time budget); simplify slow regex rules", "error"))
  end
  if e.sound ~= nil then
    table.insert(children, soundLine(e.sound))
  end
  for _, rec in ipairs(e.scripts or {}) do
    table.insert(children, scriptLine(rec))
  end

  if expanded[e.seq] then
    local details = {}
    local function add(label, value)
      if value ~= nil and value ~= "" then
        table.insert(details, label .. ": " .. tostring(value))
      end
    end
    add("id", e.id)
    add("category", e.category)
    add("desktop_entry", e.desktopEntry)
    add("icon", e.icon)
    add("stack_tag", e.stackTag)
    add("transient", e.transient and "true" or nil)
    local hintNames = {}
    for k in pairs(e.hints or {}) do
      table.insert(hintNames, k)
    end
    table.sort(hintNames)
    for _, k in ipairs(hintNames) do
      add("hint:" .. k, e.hints[k])
    end
    if #details > 0 then
      table.insert(children, ui.separator({ spacing = 2 }))
      for _, d in ipairs(details) do
        table.insert(children, caption(d))
      end
    end
    table.insert(children, ui.row({ gap = 8, justify = "end" }, {
      ui.button({
        text = "Copy as rule",
        glyph = "copy",
        variant = "outline",
        controlSize = "sm",
        tooltip = "Copy a rule for notifications like this one, ready to paste into Settings",
        onClick = function()
          local text = ruleTemplate(e)
          if noctalia.copyToClipboard(text, "text/plain") then
            flash = { text = "Copied: " .. text, untilMs = noctalia.nowMs() + 4000 }
          else
            flash = { text = "Could not copy to the clipboard", untilMs = noctalia.nowMs() + 4000 }
          end
          render()
        end,
      }),
    }))
  end

  return card(children, function()
    expanded[e.seq] = not expanded[e.seq] or nil
    render()
  end)
end

local function recentTab()
  local h = history()
  if #h == 0 then
    return {
      ui.column({ gap = 6, padding = 24, align = "center" }, {
        ui.glyph({ name = "bell", size = 28, color = "on_surface_variant" }),
        ui.label({ text = "No notifications seen yet.", color = "on_surface_variant" }),
        caption("Notifications show up here with the rules they matched. Click one for details."),
      }),
    }
  end
  local items = {}
  for _, e in ipairs(h) do
    if not e.placeholder then
      table.insert(items, historyCard(e))
    end
  end
  return items
end

-- ---------------------------------------------------------------------------
-- Rules tab

local NATIVE_TEXT = {
  exact = "native filter",
  approximate = "approximate native filter",
  unsupported = "no native filter possible",
  none = "",
}

local function ruleCard(r)
  local glyph, glyphColor = "circle-check", "primary"
  if not r.valid then
    glyph, glyphColor = "alert-triangle", "error"
  elseif not r.enabled then
    glyph, glyphColor = "player-pause", "on_surface_variant"
  elseif #r.warnings > 0 or r.soundError ~= nil then
    glyph, glyphColor = "alert-triangle", "tertiary"
  end

  local header = {
    ui.glyph({ name = glyph, size = 15, color = glyphColor }),
    ui.label({ text = r.name, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1, flexGrow = 1 }),
  }
  if r.matches > 0 then
    table.insert(header, chip(tostring(r.matches) .. " recent", "primary"))
  end
  if not r.enabled then
    table.insert(header, chip("disabled"))
  end
  table.insert(header, chip(r.origin))

  local children = {
    ui.row({ gap = 8, align = "center" }, header),
    iconLine("filter", r.criteria ~= "" and ("when " .. r.criteria) or "every notification"),
  }
  if r.actions ~= "" then
    table.insert(children, iconLine("player-play", r.actions))
  end
  -- Only rules that ask for Noctalia overrides (or a custom sound, which mutes
  -- Noctalia's own) need a native filter.
  if r.nativeWanted and r.nativeStatus ~= "none" then
    local text = NATIVE_TEXT[r.nativeStatus] or r.nativeStatus
    if r.nativeFilter ~= nil then
      text ..= " " .. r.nativeFilter
    end
    local color = r.nativeStatus == "exact" and "on_surface_variant" or "tertiary"
    if r.nativeStatus == "unsupported" then
      text = "Noctalia overrides ignored: no native filter possible"
    end
    table.insert(children, iconLine("settings", text, color))
    for _, reason in ipairs(r.nativeReasons or {}) do
      table.insert(children, caption("  · " .. reason, color))
    end
  end
  for _, err in ipairs(r.errors) do
    table.insert(children, iconLine("x", err, "error"))
  end
  if r.soundError ~= nil then
    table.insert(children, iconLine("volume-off", "sound: " .. r.soundError, "tertiary"))
  end
  for _, w in ipairs(r.warnings) do
    table.insert(children, iconLine("alert-triangle", w, "tertiary"))
  end
  return card(children)
end

local function rulesTab()
  local s = status()
  local items = {}

  local native = s.native or {}
  local nativeColor = native.state == "error" and "error" or "on_surface_variant"
  local nativeChildren = {
    iconLine("settings", "Noctalia overrides: " .. (native.message ~= "" and native.message or native.state or ""), nativeColor),
  }
  if s.nativeFile ~= nil and native.state == "ok" then
    table.insert(nativeChildren, caption(s.nativeFile))
  end
  if native.warning ~= nil then
    table.insert(nativeChildren, iconLine("alert-triangle", native.warning, "error"))
  end
  table.insert(items, ui.column({ gap = 4, paddingH = 4 }, nativeChildren))

  if s.rulesFile ~= nil and s.rulesFile ~= "" then
    table.insert(items, ui.column({ gap = 4, paddingH = 4 }, { caption("Rules file: " .. s.rulesFile) }))
  end
  for _, e in ipairs(s.fileErrors or {}) do
    table.insert(items, iconLine("x", e, "error"))
  end

  if #(s.rules or {}) == 0 then
    table.insert(items, ui.column({ gap = 6, padding = 24, align = "center" }, {
      ui.glyph({ name = "filter", size = 28, color = "on_surface_variant" }),
      ui.label({ text = "No rules yet.", color = "on_surface_variant" }),
      caption("Add rules in Settings → Plugins → Notification Rules, e.g. name 10-slack with value"),
      caption("appname=Slack; summary=*mention*; sound=message-new-instant"),
    }))
  end
  for _, r in ipairs(s.rules or {}) do
    table.insert(items, ruleCard(r))
  end
  return items
end

-- ---------------------------------------------------------------------------
-- Layout

local MONITOR_TEXT = {
  listening = "Listening",
  starting = "Starting…",
  reconnecting = "Reconnecting…",
  error = "Error",
}

function render()
  if not isOpen then
    return
  end
  local s = status()
  local h = history()
  local monitor = s.monitor or {}

  local stateText = s.paused and "Paused" or (MONITOR_TEXT[monitor.state] or tostring(monitor.state))
  local stateColor = "primary"
  if s.paused then
    stateColor = "tertiary"
  elseif monitor.state == "error" or monitor.state == "reconnecting" then
    stateColor = "error"
  end
  local summary = tostring(s.ruleCount or 0) .. ((s.ruleCount == 1) and " rule" or " rules")
  if (s.invalidCount or 0) > 0 then
    summary ..= ", " .. tostring(s.invalidCount) .. " with errors"
  end

  local header = ui.row({ gap = 8, align = "center" }, {
    ui.glyph({ name = s.paused and "bell-pause" or "bell-cog", size = 20, color = "primary" }),
    ui.column({ gap = 0, flexGrow = 1 }, {
      ui.label({ text = "Notification Rules", fontSize = 16, fontWeight = "bold", color = "on_surface" }),
      ui.label({ text = stateText .. " · " .. summary, fontSize = 11, color = stateColor, maxLines = 1 }),
    }),
    ui.button({
      glyph = s.paused and "player-play" or "player-pause",
      variant = "ghost",
      tooltip = s.paused and "Resume rules" or "Pause sounds and scripts",
      onClick = function()
        send("toggle")
      end,
    }),
    ui.button({
      glyph = "refresh",
      variant = "ghost",
      tooltip = "Reload rules and resync Noctalia filters",
      onClick = function()
        send("reload")
      end,
    }),
    ui.button({
      glyph = "settings",
      variant = "ghost",
      tooltip = "Edit rules",
      onClick = function()
        noctalia.openSettings()
      end,
    }),
    ui.button({
      glyph = "x",
      variant = "ghost",
      tooltip = "Close",
      onClick = function()
        panel.close()
      end,
    }),
  })

  local body = {}
  if monitor.state == "error" or (monitor.message ~= nil and monitor.message ~= "") then
    table.insert(body, iconLine("alert-triangle", "Bus monitor: " .. tostring(monitor.message), "error"))
  end

  local tabs = ui.row({ gap = 6, align = "center" }, {
    ui.button({
      text = "Recent (" .. tostring(#h) .. ")",
      controlSize = "sm",
      variant = tab == "recent" and "primary" or "ghost",
      selected = tab == "recent",
      onClick = function()
        tab = "recent"
        render()
      end,
    }),
    ui.button({
      text = "Rules (" .. tostring(s.ruleCount or 0) .. ")",
      controlSize = "sm",
      variant = tab == "rules" and "primary" or "ghost",
      selected = tab == "rules",
      onClick = function()
        tab = "rules"
        render()
      end,
    }),
    ui.spacer({ flexGrow = 1 }),
    tab == "recent" and #h > 0 and ui.button({
      text = "Clear",
      glyph = "trash",
      controlSize = "sm",
      variant = "ghost",
      onClick = function()
        expanded = {}
        send("clear-history")
      end,
    }) or ui.spacer({}),
  })

  local items = tab == "recent" and recentTab() or rulesTab()

  local children = { header }
  for _, b in ipairs(body) do
    table.insert(children, b)
  end
  table.insert(children, tabs)
  table.insert(children, ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, items))
  if flash ~= nil and noctalia.nowMs() < flash.untilMs then
    table.insert(children, caption(flash.text, "primary"))
  else
    flash = nil
  end

  panel.render(ui.column({ flexGrow = 1, gap = 12, align = "stretch" }, children))
end

function onOpen(_context)
  isOpen = true
  render()
end

function onClose()
  isOpen = false
end

noctalia.state.watch("status", function()
  render()
end)

noctalia.state.watch("history", function()
  render()
end)
