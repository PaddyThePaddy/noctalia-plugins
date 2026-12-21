--!nonstrict
-- Turns one `busctl monitor --json=short` record of an
-- org.freedesktop.Notifications.Notify call into a flat notification table.
--
--   Notify(app_name s, replaces_id u, app_icon s, summary s, body s,
--          actions as, hints a{sv}, expire_timeout i)
--
-- The body is sanitized the same way Noctalia does before display (only the
-- freedesktop markup tags are stripped, entities decoded), so rules match the
-- text the user actually sees.

local M = {}

local URGENCY_NAMES = { [0] = "low", [1] = "normal", [2] = "critical" }

local function trim(s)
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local MARKUP_TAGS = {
  ["b"] = true, ["/b"] = true, ["i"] = true, ["/i"] = true, ["u"] = true, ["/u"] = true,
  ["br"] = "\n", ["br/"] = "\n", ["br /"] = "\n", ["/br"] = true, ["/a"] = true,
}

local ENTITIES = {
  { "&lt;", "<" },
  { "&gt;", ">" },
  { "&amp;", "&" },
  { "&quot;", '"' },
  { "&apos;", "'" },
}

-- Port of Noctalia's StringUtils::sanitizeMarkup.
function M.sanitizeMarkup(s)
  if s == nil or s == "" then
    return ""
  end
  local out = {}
  local i = 1
  local len = #s
  while i <= len do
    local ch = string.sub(s, i, i)
    local handled = false
    if ch == "<" then
      local close = string.find(s, ">", i + 1, true)
      if close ~= nil then
        local tag = string.lower(trim(string.sub(s, i + 1, close - 1)))
        local known = MARKUP_TAGS[tag]
        if known == nil and (string.sub(tag, 1, 7) == "a href=" or string.sub(tag, 1, 8) == "img src=") then
          known = true
        end
        if known ~= nil then
          if known == "\n" then
            table.insert(out, "\n")
          end
          i = close + 1
          handled = true
        end
      end
    elseif ch == "&" then
      for _, pair in ipairs(ENTITIES) do
        local ent = pair[1]
        if string.sub(s, i, i + #ent - 1) == ent then
          table.insert(out, pair[2])
          i = i + #ent
          handled = true
          break
        end
      end
    end
    if not handled then
      table.insert(out, ch)
      i = i + 1
    end
  end
  return table.concat(out)
end

-- Converts a busctl variant {type = "...", data = ...} to a plain value.
local function variantValue(v)
  if type(v) ~= "table" then
    return v
  end
  if v.type ~= nil and v.data ~= nil then
    local t = v.type
    local d = v.data
    if t == "s" or t == "o" or t == "g" then
      return tostring(d)
    elseif t == "b" then
      return d == true
    elseif t == "y" or t == "n" or t == "q" or t == "i" or t == "u" or t == "x" or t == "t" or t == "d" then
      return tonumber(d)
    end
    return d -- arrays, structs, image data: kept as-is
  end
  return v
end

-- Stringifies a hint value for matching and for script environment variables.
function M.hintString(value)
  local t = type(value)
  if t == "string" then
    return value
  elseif t == "number" then
    if value == math.floor(value) then
      return string.format("%d", value)
    end
    return tostring(value)
  elseif t == "boolean" then
    return value and "true" or "false"
  end
  return ""
end

-- Builds the notification from a decoded busctl method_call record.
-- Returns nil when the record is not a Notify call.
function M.fromBusctl(record)
  if type(record) ~= "table" or record.type ~= "method_call" or record.member ~= "Notify" then
    return nil
  end
  local payload = record.payload
  if type(payload) ~= "table" or type(payload.data) ~= "table" then
    return nil
  end
  local d = payload.data
  local hints = {}
  if type(d[7]) == "table" then
    for name, variant in pairs(d[7]) do
      hints[name] = variantValue(variant)
    end
  end
  local n = M.build({
    appName = d[1],
    replacesId = d[2],
    appIcon = d[3],
    summary = d[4],
    body = d[5],
    actions = d[6],
    hints = hints,
    expireTimeout = d[8],
  })
  n.sender = record.sender
  n.cookie = record.cookie
  local ts = tonumber(record["timestamp-realtime"])
  if ts ~= nil then
    n.timestamp = math.floor(ts / 1000000)
    n.timestampUs = ts
  end
  return n
end

-- Builds a notification from plain fields (also used for `test` IPC events).
-- fields: appName, replacesId, appIcon, summary, body, actions (flat key/label
-- array), hints (name -> plain value), expireTimeout.
function M.build(fields)
  local hints = fields.hints or {}
  local n = {}
  n.appName = tostring(fields.appName or "")
  n.replacesId = tonumber(fields.replacesId) or 0
  n.isUpdate = n.replacesId ~= 0
  n.appIcon = tostring(fields.appIcon or "")
  n.summary = tostring(fields.summary or "")
  n.bodyRaw = tostring(fields.body or "")
  n.body = M.sanitizeMarkup(n.bodyRaw)
  n.expireTimeout = tonumber(fields.expireTimeout) or -1
  n.hints = hints

  local urgency = tonumber(hints["urgency"])
  if urgency == nil or URGENCY_NAMES[urgency] == nil then
    urgency = 1
  end
  n.urgencyLevel = urgency
  n.urgency = URGENCY_NAMES[urgency]

  n.category = hints["category"] ~= nil and M.hintString(hints["category"]) or ""
  n.desktopEntry = hints["desktop-entry"] ~= nil and M.hintString(hints["desktop-entry"]) or ""
  n.stackTag = ""
  if hints["x-dunst-stack-tag"] ~= nil then
    n.stackTag = M.hintString(hints["x-dunst-stack-tag"])
  elseif hints["x-canonical-private-synchronous"] ~= nil then
    n.stackTag = M.hintString(hints["x-canonical-private-synchronous"])
  end
  n.progress = tonumber(hints["value"])
  n.transient = hints["transient"] == true or hints["transient"] == 1
  n.resident = hints["resident"] == true or hints["resident"] == 1
  n.senderPid = tonumber(hints["sender-pid"])
  n.soundFile = hints["sound-file"] ~= nil and M.hintString(hints["sound-file"]) or ""
  n.soundName = hints["sound-name"] ~= nil and M.hintString(hints["sound-name"]) or ""
  n.suppressSound = hints["suppress-sound"] == true or hints["suppress-sound"] == 1

  local imagePath = ""
  for _, key in ipairs({ "image-path", "image_path" }) do
    if type(hints[key]) == "string" and hints[key] ~= "" then
      imagePath = hints[key]
      break
    end
  end
  n.imagePath = imagePath
  -- The icon dunst exposes as DUNST_ICON_PATH: app_icon, else the image path.
  n.icon = n.appIcon ~= "" and n.appIcon or imagePath

  n.actions = {}
  local raw = fields.actions
  if type(raw) == "table" then
    local idx = 1
    while raw[idx] ~= nil do
      table.insert(n.actions, { key = tostring(raw[idx]), label = tostring(raw[idx + 1] or "") })
      idx = idx + 2
    end
  end

  -- URLs found in the raw body (dunst exposes these as DUNST_URLS).
  local urls = {}
  for url in string.gmatch(n.bodyRaw, "https?://[^%s<>\"']+") do
    table.insert(urls, url)
  end
  n.urls = urls

  n.timestamp = fields.timestamp or os.time()
  return n
end

-- Returns the string a rule field matches against. `name` is a rule criterion
-- key (see rules.luau); hint criteria use "hint:<name>".
function M.field(n, name)
  if name == "appname" then
    return n.appName
  elseif name == "summary" then
    return n.summary
  elseif name == "body" then
    return n.body
  elseif name == "icon" then
    return n.icon
  elseif name == "category" then
    return n.category
  elseif name == "desktop_entry" then
    return n.desktopEntry
  elseif name == "stack_tag" then
    return n.stackTag
  elseif name == "urgency" then
    return n.urgency
  elseif string.sub(name, 1, 5) == "hint:" then
    local v = n.hints[string.sub(name, 6)]
    if v == nil then
      return nil
    end
    return M.hintString(v)
  end
  return nil
end

return M
