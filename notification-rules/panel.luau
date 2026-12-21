--!nonstrict
-- Notification Rules - inspector panel.
--
--   noctalia msg panel-toggle paddy/notification-rules:inspector
--
-- "Recent" lists the notifications the service saw, the rules that matched
-- and what happened (sound played / muted, script exit codes). "Copy as rule"
-- puts a ready-made rule for that notification on the clipboard.
-- "Rules" is the rule editor: add, edit, reorder, enable and delete rules in
-- a form with one field per property, with errors and Noctalia filter status
-- shown as you type. Rules from the Settings page or a rules file are listed
-- read-only and can be moved into the editor.

local editor = require("./lib/editor.luau")
local native = require("./lib/native.luau")

local tab = "recent"
local isOpen = false
local expanded = {} -- history seq -> true
local flash = nil -- { text, until }
local commandCounter = 0

-- Rule editor state.
local localList = nil -- editor entries as the panel last saved or received them
local pendingNonce = nil -- a save the service has not confirmed yet
local form = nil -- { index, draft, rev, reseed, confirmDelete, previewAt, imported }
local formCounter = 0
local confirmDelete = nil -- entry name awaiting a second click in the list
local createRuleFrom -- defined with the rule editor below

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

local function newNonce()
  commandCounter += 1
  return tostring(noctalia.nowMs()) .. "-" .. tostring(commandCounter)
end

local function send(op, payload, nonce)
  nonce = nonce or newNonce()
  noctalia.state.set("command", {
    op = op,
    payload = payload,
    nonce = nonce,
  })
  return nonce
end

local function setFlash(text)
  flash = { text = text, untilMs = noctalia.nowMs() + 4000 }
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

local function trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

local function firstLine(s)
  s = string.gsub(s or "", "\n.*", "")
  return (string.gsub(s, "…$", ""))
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
        text = "Create rule",
        glyph = "plus",
        variant = "primary",
        controlSize = "sm",
        tooltip = "Open the rule editor with a rule for notifications like this one",
        onClick = function()
          createRuleFrom(e)
        end,
      }),
      ui.button({
        text = "Copy as rule",
        glyph = "copy",
        variant = "outline",
        controlSize = "sm",
        tooltip = "Copy a rule for notifications like this one in Settings syntax",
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
-- Rule editor: data

local function editorState()
  local st = noctalia.state.get("editor")
  if type(st) ~= "table" then
    return { rules = {}, errors = {} }
  end
  return st
end

local function copyList(list)
  local out = {}
  for _, e in ipairs(list or {}) do
    table.insert(out, editor.copyEntry(e))
  end
  return out
end

-- The editor list as the panel shows it: what it saved last until the service
-- confirms that save, then the service's copy.
local function entries()
  if localList == nil then
    localList = copyList(editorState().rules)
  end
  return localList
end

local function syncFromService()
  local st = editorState()
  -- savedNonce is nil after a service restart, which drops unapplied saves
  if pendingNonce == nil or st.savedNonce == pendingNonce or st.savedNonce == nil then
    pendingNonce = nil
    localList = copyList(st.rules)
  end
end

local function saveList(list)
  localList = list
  pendingNonce = newNonce() -- before sending: the reply may arrive at once
  send("editor-save", copyList(list), pendingNonce)
end

local function ruleViews()
  local editorViews, others = {}, {}
  for _, r in ipairs(status().rules or {}) do
    if r.origin == "editor" then
      editorViews[r.name] = r
    else
      table.insert(others, r)
    end
  end
  return editorViews, others
end

local function openForm(draft, index, imported)
  formCounter += 1
  form = {
    index = index,
    draft = draft,
    rev = formCounter,
    reseed = {},
    confirmDelete = false,
    previewAt = nil,
    imported = imported,
  }
  confirmDelete = nil
  tab = "rules"
  render()
end

local function closeForm()
  form = nil
  render()
end

createRuleFrom = function(e)
  local draft = editor.newEntry("")
  local base = "rule"
  if e.appName ~= nil and e.appName ~= "" then
    draft.values.appname = globEscape(e.appName)
    base = string.lower(e.appName)
  elseif e.desktopEntry ~= nil and e.desktopEntry ~= "" then
    draft.values.desktop_entry = globEscape(e.desktopEntry)
    base = string.lower(e.desktopEntry)
  end
  base = string.gsub(base, "[^%w%-_%.]+", "-")
  draft.name = editor.uniqueName(entries(), base)
  draft.example = e -- placeholders show this notification's texts
  openForm(draft, nil, nil)
end

-- An editor entry for a Settings / rules-file rule view.
local function importView(view)
  return editor.fromRule({ name = view.name, pairs = view.pairs or {}, spec = view.spec, enabled = view.enabled })
end

-- ---------------------------------------------------------------------------
-- Rule editor: shared rule card parts

local NATIVE_TEXT = {
  exact = "native filter",
  approximate = "approximate native filter",
  unsupported = "no native filter possible",
  none = "",
}

local function statusGlyph(r)
  if not r.valid then
    return "alert-triangle", "error"
  elseif not r.enabled then
    return "player-pause", "on_surface_variant"
  elseif #(r.warnings or {}) > 0 or r.soundError ~= nil then
    return "alert-triangle", "tertiary"
  end
  return "circle-check", "primary"
end

-- Criteria, actions, native filter status, errors and warnings of a rule view.
local function ruleDetails(r, children)
  table.insert(children, iconLine("filter", r.criteria ~= "" and ("when " .. r.criteria) or "every notification"))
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
  for _, err in ipairs(r.errors or {}) do
    table.insert(children, iconLine("x", err, "error"))
  end
  if r.soundError ~= nil then
    table.insert(children, iconLine("volume-off", "sound: " .. r.soundError, "tertiary"))
  end
  for _, w in ipairs(r.warnings or {}) do
    table.insert(children, iconLine("alert-triangle", w, "tertiary"))
  end
end

-- ---------------------------------------------------------------------------
-- Rule editor: list

local function moveEntry(index, delta)
  local list = copyList(entries())
  local target = index + delta
  if target < 1 or target > #list then
    return
  end
  list[index], list[target] = list[target], list[index]
  saveList(list)
  render()
end

local function editorCard(e, index, view, count)
  local glyph, glyphColor = "circle-check", "primary"
  if view ~= nil then
    glyph, glyphColor = statusGlyph(view)
  elseif not e.enabled then
    glyph, glyphColor = "player-pause", "on_surface_variant"
  end

  local header = {
    ui.glyph({ name = glyph, size = 15, color = glyphColor }),
    ui.label({ text = e.name, fontSize = 13, fontWeight = "bold", color = "on_surface", maxLines = 1, flexGrow = 1 }),
  }
  if view ~= nil and view.matches > 0 then
    table.insert(header, chip(tostring(view.matches) .. " recent", "primary"))
  end
  table.insert(header, ui.toggle({
    key = "enabled-" .. e.name,
    checked = e.enabled,
    onChange = function(v)
      local list = copyList(entries())
      list[index].enabled = v == "true"
      saveList(list)
      render()
    end,
  }))

  local children = { ui.row({ gap = 8, align = "center" }, header) }
  if view ~= nil then
    ruleDetails(view, children)
  else
    table.insert(children, iconLine("filter", editor.describeMatch(e)))
  end

  local deleting = confirmDelete == e.name
  table.insert(children, ui.row({ gap = 6, align = "center" }, {
    ui.button({
      text = "Edit",
      glyph = "pencil",
      variant = "outline",
      controlSize = "sm",
      onClick = function()
        openForm(editor.copyEntry(e), index, nil)
      end,
    }),
    ui.button({
      glyph = "arrow-up",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Move up (rules run top to bottom)",
      enabled = index > 1,
      onClick = function()
        moveEntry(index, -1)
      end,
    }),
    ui.button({
      glyph = "arrow-down",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Move down",
      enabled = index < count,
      onClick = function()
        moveEntry(index, 1)
      end,
    }),
    ui.spacer({ flexGrow = 1 }),
    deleting and ui.button({
      text = "Cancel",
      variant = "ghost",
      controlSize = "sm",
      onClick = function()
        confirmDelete = nil
        render()
      end,
    }) or ui.spacer({}),
    ui.button({
      text = deleting and "Really delete" or nil,
      glyph = "trash",
      variant = deleting and "destructive" or "ghost",
      controlSize = "sm",
      tooltip = (not deleting) and "Delete this rule" or nil,
      onClick = function()
        if confirmDelete ~= e.name then
          confirmDelete = e.name
          render()
          return
        end
        confirmDelete = nil
        local list = copyList(entries())
        table.remove(list, index)
        saveList(list)
        setFlash("Deleted rule " .. e.name)
        render()
      end,
    }),
  }))

  return ui.column({
    key = "rule-" .. e.name,
    gap = 4,
    padding = 10,
    radius = 10,
    fill = "surface_variant",
    align = "stretch",
  }, children)
end

local function otherRuleCard(r)
  local glyph, glyphColor = statusGlyph(r)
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
  local children = { ui.row({ gap = 8, align = "center" }, header) }
  ruleDetails(r, children)
  table.insert(children, ui.row({ gap = 8, justify = "end" }, {
    ui.button({
      text = "Edit in rule editor",
      glyph = "pencil",
      variant = "outline",
      controlSize = "sm",
      tooltip = "Open this rule in the editor; once saved, the editor's copy replaces it",
      onClick = function()
        openForm(importView(r), nil, r.origin)
      end,
    }),
  }))
  return card(children)
end

local function rulesList()
  local s = status()
  local st = editorState()
  local list = entries()
  local editorViews, others = ruleViews()
  local items = {}

  table.insert(items, ui.row({ gap = 8, align = "center" }, {
    ui.button({
      text = "Add rule",
      glyph = "plus",
      variant = "primary",
      controlSize = "sm",
      onClick = function()
        openForm(editor.newEntry(editor.uniqueName(entries(), "rule")), nil, nil)
      end,
    }),
    ui.spacer({ flexGrow = 1 }),
    #others > 0 and ui.button({
      text = "Move all into editor",
      glyph = "download",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Copy every rule from Settings and the rules file into the editor (they then replace the originals)",
      onClick = function()
        local newList = copyList(entries())
        for _, r in ipairs(others) do
          if editor.nameError(newList, r.name, nil) == nil then
            table.insert(newList, importView(r))
          end
        end
        saveList(newList)
        setFlash("Moved " .. tostring(#others) .. " rules into the editor. You can delete the originals from Settings.")
        render()
      end,
    }) or ui.spacer({}),
  }))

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
  for _, e in ipairs(s.fileErrors or {}) do
    table.insert(nativeChildren, iconLine("x", e, "error"))
  end
  -- errors from a failed save (load errors are already in fileErrors)
  local known = {}
  for _, e in ipairs(s.fileErrors or {}) do
    known[e] = true
  end
  for _, e in ipairs(st.errors or {}) do
    if not known[e] then
      table.insert(nativeChildren, iconLine("x", e, "error"))
    end
  end
  if s.shadowed ~= nil and #s.shadowed > 0 then
    table.insert(nativeChildren, caption(
      "Replaced by editor rules of the same name: " .. table.concat(s.shadowed, ", ")
        .. ". You can delete these from Settings / the rules file."))
  end
  table.insert(items, ui.column({ gap = 4, paddingH = 4 }, nativeChildren))

  if #list == 0 then
    table.insert(items, ui.column({ gap = 6, padding = 24, align = "center" }, {
      ui.glyph({ name = "filter", size = 28, color = "on_surface_variant" }),
      ui.label({ text = "No rules yet.", color = "on_surface_variant" }),
      caption("Click Add rule, or Create rule on a notification in the Recent tab."),
    }))
  end
  for i, e in ipairs(list) do
    table.insert(items, editorCard(e, i, editorViews[e.name], #list))
  end

  if #others > 0 then
    table.insert(items, ui.column({ gap = 2, paddingH = 4 }, {
      ui.label({ text = "From Settings and the rules file", fontSize = 13, fontWeight = "bold", color = "on_surface" }),
      caption("These run after the rules above. Edit them where they are defined, or move them into the editor."),
    }))
    if s.rulesFile ~= nil and s.rulesFile ~= "" then
      table.insert(items, ui.column({ gap = 4, paddingH = 4 }, { caption("Rules file: " .. s.rulesFile) }))
    end
    for _, r in ipairs(others) do
      table.insert(items, otherRuleCard(r))
    end
  end
  return items
end

-- ---------------------------------------------------------------------------
-- Rule editor: form

local TRI_OPTIONS = { "Noctalia default", "Yes", "No" }
local TRI_VALUES = { [0] = nil, [1] = "true", [2] = "false" }

local URGENCY_LABELS = { "Any urgency", "Low", "Normal", "Critical", "Not low", "Not critical" }

local SOUND_PRESETS = {
  { label = "Pick a theme sound…", value = nil },
  { label = "message-new-instant (chat)", value = "message-new-instant" },
  { label = "message (mail)", value = "message" },
  { label = "bell", value = "bell" },
  { label = "complete", value = "complete" },
  { label = "dialog-information", value = "dialog-information" },
  { label = "dialog-warning", value = "dialog-warning" },
  { label = "dialog-error", value = "dialog-error" },
  { label = "phone-incoming-call", value = "phone-incoming-call" },
  { label = "alarm-clock-elapsed", value = "alarm-clock-elapsed" },
  { label = "none (no sound at all)", value = "none" },
}

local LABEL_WIDTH = 150

local function formKey(name)
  return "form" .. tostring(form.rev) .. "-" .. name .. "-" .. tostring(form.reseed[name] or 0)
end

local function setValue(key, v)
  if v == nil or trim(v) == "" then
    form.draft.values[key] = nil
  else
    form.draft.values[key] = v
  end
  form.confirmDelete = false
  render()
end

-- Sets a text field from code: the input is uncontrolled, so give it a new
-- key to seed it with the new value.
local function setTextValue(key, v)
  form.reseed[key] = (form.reseed[key] or 0) + 1
  setValue(key, v)
end

local function fieldRow(labelText, control, help)
  local children = {
    ui.row({ gap = 10, align = "center" }, {
      ui.label({ text = labelText, fontSize = 12, color = "on_surface", width = LABEL_WIDTH, maxLines = 2 }),
      control,
    }),
  }
  if help ~= nil then
    table.insert(children, ui.row({ gap = 10 }, {
      ui.spacer({ width = LABEL_WIDTH }),
      ui.label({ text = help, fontSize = 10, color = "on_surface_variant", maxLines = 4, flexGrow = 1 }),
    }))
  end
  return ui.column({ gap = 2 }, children)
end

local function textInput(key, placeholder)
  return ui.input({
    key = formKey(key),
    value = form.draft.values[key] or "",
    placeholder = placeholder or "",
    controlSize = "sm",
    flexGrow = 1,
    onChange = function(v)
      setValue(key, v)
    end,
  })
end

local function boolToggle(key)
  return ui.row({ flexGrow = 1 }, {
    ui.toggle({
      key = formKey(key),
      checked = form.draft.values[key] == "true",
      onChange = function(v)
        setValue(key, v == "true" and "true" or nil)
      end,
    }),
  })
end

local function triSelect(key)
  local v = form.draft.values[key]
  local index = v == "true" and 1 or (v == "false" and 2 or 0)
  return ui.select({
    key = formKey(key),
    options = TRI_OPTIONS,
    selectedIndex = index,
    controlSize = "sm",
    flexGrow = 1,
    onChange = function(i)
      setValue(key, TRI_VALUES[tonumber(i) or 0])
    end,
  })
end

local function sectionCard(title, glyph, children)
  local all = {
    ui.row({ gap = 6, align = "center" }, {
      ui.glyph({ name = glyph, size = 15, color = "primary" }),
      ui.label({ text = title, fontSize = 13, fontWeight = "bold", color = "on_surface" }),
    }),
  }
  for _, c in ipairs(children) do
    table.insert(all, c)
  end
  return ui.column({ gap = 8, padding = 12, radius = 10, fill = "surface_variant", align = "stretch" }, all)
end

local function exampleText(field)
  local ex = form.draft.example
  if ex == nil then
    return nil
  end
  local v = field == "summary" and ex.summary or (field == "body" and ex.body or nil)
  if v == nil or v == "" then
    return nil
  end
  return "this notification: " .. firstLine(v)
end

local function matchSection()
  local d = form.draft
  local urgencyIndex = 0
  for i, c in ipairs(editor.FIELD_BY_KEY.urgency.choices) do
    if c ~= "" and c == d.values.urgency then
      urgencyIndex = i - 1
    end
  end
  return sectionCard("When a notification matches", "filter", {
    caption("Fill in only what you want to match; empty fields match anything. "
      .. "* matches any text, ? one character. Start with re: for a regular expression, ! to negate."),
    fieldRow("App name", textInput("appname", "e.g. Slack, *firefox*")),
    fieldRow("Title (summary)", textInput("summary", "e.g. *mention*"), exampleText("summary")),
    fieldRow("Body", textInput("body", "e.g. *invoice*"), exampleText("body")),
    fieldRow("Title or body", textInput("text", "e.g. re:\\b\\d{6}\\b")),
    fieldRow("Urgency", ui.select({
      key = formKey("urgency"),
      options = URGENCY_LABELS,
      selectedIndex = urgencyIndex,
      controlSize = "sm",
      flexGrow = 1,
      onChange = function(i)
        local choice = editor.FIELD_BY_KEY.urgency.choices[(tonumber(i) or 0) + 1]
        setValue("urgency", choice)
      end,
    })),
    fieldRow("Category", textInput("category", "e.g. im.received, email.arrived")),
    fieldRow("Desktop entry", textInput("desktop_entry", "e.g. org.mozilla.firefox")),
    fieldRow("Case sensitive", boolToggle("case_sensitive")),
  })
end

local function previewLine()
  local p = noctalia.state.get("soundPreview")
  if form.previewAt == nil or type(p) ~= "table" or (p.at or 0) < form.previewAt then
    return nil
  end
  if p.status == "played" then
    return iconLine("volume", "playing " .. tostring(p.path or p.value), "primary")
  end
  return iconLine("volume-off", "cannot play " .. tostring(p.value) .. ": " .. tostring(p.detail), "error")
end

local function actionsSection()
  local soundControls = ui.row({ gap = 6, align = "center", flexGrow = 1 }, {
    textInput("sound", "file path or theme sound name"),
    ui.button({
      glyph = "player-play",
      variant = "outline",
      controlSize = "sm",
      tooltip = "Play this sound",
      enabled = form.draft.values.sound ~= nil,
      onClick = function()
        form.previewAt = noctalia.nowMs()
        send("preview-sound", form.draft.values.sound)
        render()
      end,
    }),
  })
  local presetLabels = {}
  for _, p in ipairs(SOUND_PRESETS) do
    table.insert(presetLabels, p.label)
  end
  local children = {
    fieldRow("Sound", soundControls,
      "A file (~/sounds/ping.ogg; wav, ogg, flac, opus, mp3) or a sound-theme name."),
    fieldRow("", ui.select({
      key = formKey("sound-preset") .. "-" .. tostring(form.reseed.sound or 0),
      options = presetLabels,
      selectedIndex = 0,
      controlSize = "sm",
      flexGrow = 1,
      onChange = function(i)
        local preset = SOUND_PRESETS[(tonumber(i) or 0) + 1]
        if preset ~= nil and preset.value ~= nil then
          setTextValue("sound", preset.value)
        end
      end,
    })),
  }
  local preview = previewLine()
  if preview ~= nil then
    table.insert(children, preview)
  end
  table.insert(children, fieldRow("Sound on updates", boolToggle("sound_on_update"),
    "Also play it when a notification replaces itself (progress bars, edited messages)."))
  table.insert(children, fieldRow("Run script", textInput("script", "~/bin/on-notify.sh or a shell command"),
    "Gets $1 app, $2 title, $3 body, $4 icon, $5 urgency and DUNST_* variables."))
  table.insert(children, fieldRow("Stop here", boolToggle("stop"),
    "Don't check the rules below this one."))
  return sectionCard("Then do this", "player-play", children)
end

local function noctaliaSection()
  return sectionCard("Noctalia's own behaviour", "bell-cog", {
    caption("Leave on Noctalia default to keep your normal notification settings."),
    fieldRow("Show popup", triSelect("show_toast")),
    fieldRow("Keep in history", triSelect("save_history")),
    fieldRow("Noctalia's sound", triSelect("play_sound"),
      "A custom sound above already mutes Noctalia's sound unless this is Yes."),
    fieldRow("Show during Do Not Disturb", triSelect("bypass_dnd")),
    fieldRow("Allow staying forever", triSelect("allow_permanent"),
      "No forces a timeout on notifications that ask to stay until dismissed."),
    fieldRow("Display time", textInput("timeout", "e.g. 10s, 500ms, 2m")),
    ui.row({ gap = 8, justify = "end" }, {
      ui.button({
        text = "Silence completely",
        glyph = "bell-off",
        variant = "outline",
        controlSize = "sm",
        tooltip = "No popup, no history, no Noctalia sound",
        onClick = function()
          form.draft.values.show_toast = "false"
          form.draft.values.save_history = "false"
          form.draft.values.play_sound = "false"
          render()
        end,
      }),
    }),
  })
end

local function advancedSection()
  return sectionCard("More keys", "code", {
    caption("Anything the form has no field for, in Settings syntax (key=value; key=value): "
      .. "icon, stack_tag, transient, is_update, hint:<name>, a second script …"),
    ui.input({
      key = formKey("extra"),
      value = form.draft.extra or "",
      placeholder = "e.g. hint:x-kde-origin-name=*phone*; is_update=false",
      controlSize = "sm",
      onChange = function(v)
        form.draft.extra = v
        form.confirmDelete = false
        render()
      end,
    }),
  })
end

-- Live check of the draft. Returns items, canSave.
local function validation()
  local d = form.draft
  local items = {}
  local nameErr = editor.nameError(entries(), d.name, form.index)
  local rule = editor.buildRule(d)
  if nameErr ~= nil then
    table.insert(items, iconLine("x", nameErr, "error"))
  end
  for _, err in ipairs(rule.errors) do
    table.insert(items, iconLine("x", err, "error"))
  end
  for _, w in ipairs(rule.warnings) do
    table.insert(items, iconLine("alert-triangle", w, "tertiary"))
  end
  local map = native.mapRule(rule)
  if rule.valid and next(map.props) ~= nil then
    if map.status == "unsupported" then
      table.insert(items, iconLine("settings",
        "Noctalia overrides can't apply to this rule (no native filter possible):", "tertiary"))
      for _, reason in ipairs(map.reasons or {}) do
        table.insert(items, caption("  · " .. reason, "tertiary"))
      end
    elseif map.status == "approximate" then
      table.insert(items, iconLine("settings",
        "Noctalia overrides apply approximately (Noctalia tries the pattern on title and body):", "tertiary"))
      for _, reason in ipairs(map.reasons or {}) do
        table.insert(items, caption("  · " .. reason, "tertiary"))
      end
    end
  end
  if #items == 0 then
    table.insert(items, iconLine("circle-check", "Looks good.", "primary"))
  end
  return items, nameErr == nil and rule.valid
end

local function saveForm()
  local d = form.draft
  local entry = editor.copyEntry(d)
  entry.name = trim(entry.name)
  local list = copyList(entries())
  if form.index ~= nil and list[form.index] ~= nil then
    list[form.index] = entry
  else
    table.insert(list, entry)
  end
  saveList(list)
  if form.imported ~= nil then
    setFlash("Saved " .. entry.name .. ". It now replaces the rule from " .. form.imported .. "; you can delete that one.")
  else
    setFlash("Saved " .. entry.name)
  end
  form = nil
  render()
end

local function formView()
  local d = form.draft
  local items, canSave = validation()
  local isNew = form.index == nil

  local top = ui.row({ gap = 8, align = "center" }, {
    ui.button({
      glyph = "arrow-left",
      variant = "ghost",
      controlSize = "sm",
      tooltip = "Back to the rules (discards changes)",
      onClick = closeForm,
    }),
    ui.label({
      text = isNew and (form.imported ~= nil and "Move rule into the editor" or "New rule") or "Edit rule",
      fontSize = 14,
      fontWeight = "bold",
      color = "on_surface",
      flexGrow = 1,
    }),
    ui.button({ text = "Cancel", variant = "ghost", controlSize = "sm", onClick = closeForm }),
    ui.button({
      text = "Save",
      glyph = "device-floppy",
      variant = "primary",
      controlSize = "sm",
      enabled = canSave,
      tooltip = canSave and "Save and apply" or "Fix the problems below first",
      onClick = function()
        if canSave then
          saveForm()
        end
      end,
    }),
  })

  local nameSection = sectionCard("Rule", "tag", {
    fieldRow("Name", ui.input({
      key = formKey("name"),
      value = d.name,
      placeholder = "e.g. slack-mentions",
      controlSize = "sm",
      flexGrow = 1,
      focus = isNew,
      selectAll = isNew,
      onChange = function(v)
        d.name = v
        render()
      end,
    })),
    fieldRow("Enabled", ui.row({ flexGrow = 1 }, {
      ui.toggle({
        key = formKey("enabled"),
        checked = d.enabled ~= false,
        onChange = function(v)
          d.enabled = v == "true"
          render()
        end,
      }),
    })),
  })

  local checkChildren = {}
  for _, it in ipairs(items) do
    table.insert(checkChildren, it)
  end
  local spec = editor.toSpec(d)
  if spec ~= "" then
    table.insert(checkChildren, ui.row({ gap = 6, align = "center" }, {
      ui.label({ text = spec, fontSize = 10, color = "on_surface_variant", maxLines = 3, flexGrow = 1 }),
      ui.button({
        glyph = "copy",
        variant = "ghost",
        controlSize = "sm",
        tooltip = "Copy in Settings syntax (for config.toml)",
        onClick = function()
          if noctalia.copyToClipboard(spec, "text/plain") then
            setFlash("Copied: " .. spec)
          end
          render()
        end,
      }),
    }))
  end
  local check = sectionCard("Check", "checklist", checkChildren)

  local bottom = {}
  if not isNew then
    table.insert(bottom, ui.row({ gap = 8, justify = "end" }, {
      form.confirmDelete and ui.button({
        text = "Cancel",
        variant = "ghost",
        controlSize = "sm",
        onClick = function()
          form.confirmDelete = false
          render()
        end,
      }) or ui.spacer({}),
      ui.button({
        text = form.confirmDelete and "Really delete" or "Delete rule",
        glyph = "trash",
        variant = form.confirmDelete and "destructive" or "ghost",
        controlSize = "sm",
        onClick = function()
          if not form.confirmDelete then
            form.confirmDelete = true
            render()
            return
          end
          local list = copyList(entries())
          table.remove(list, form.index)
          saveList(list)
          setFlash("Deleted rule " .. d.name)
          form = nil
          render()
        end,
      }),
    }))
  end

  local scrollChildren = { nameSection, matchSection(), actionsSection(), noctaliaSection(), advancedSection(), check }
  for _, b in ipairs(bottom) do
    table.insert(scrollChildren, b)
  end
  return top, scrollChildren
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
      tooltip = "Plugin settings",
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

  local children = { header }
  if monitor.state == "error" or (monitor.message ~= nil and monitor.message ~= "") then
    table.insert(children, iconLine("alert-triangle", "Bus monitor: " .. tostring(monitor.message), "error"))
  end

  if tab == "rules" and form ~= nil then
    local top, formItems = formView()
    table.insert(children, top)
    table.insert(children, ui.scroll({ key = "form-scroll-" .. tostring(form.rev), flexGrow = 1, gap = 10, align = "stretch" }, formItems))
  else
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
    table.insert(children, tabs)
    local items = tab == "recent" and recentTab() or rulesList()
    table.insert(children, ui.scroll({ flexGrow = 1, gap = 8, align = "stretch" }, items))
  end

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

noctalia.state.watch("editor", function()
  syncFromService()
  render()
end)

-- "Open rule editor" in Settings opens the panel on the Rules tab.
noctalia.state.watch("panelTab", function(v)
  if type(v) == "table" and v.tab == "rules" then
    tab = "rules"
    render()
  end
end)

noctalia.state.watch("soundPreview", function()
  render()
end)
