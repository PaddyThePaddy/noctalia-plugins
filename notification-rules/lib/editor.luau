--!nonstrict
-- Rules made in the panel's rule editor.
--
-- The editor keeps every rule as a form: one value per field (app name,
-- summary, sound, ...) plus an "extra" spec for keys the form has no field for
-- (hint:*, icon, transient ...). The service stores the list as JSON in the
-- plugin's data folder; this module converts between that form and the
-- key/value pairs lib/rules.luau builds rules from.
--
-- An entry: { name = "slack", enabled = true, values = { appname = "Slack", ... }, extra = "" }
--
-- Written in the syntax subset shared by Luau and Lua 5.4 (see tests/run.lua).

local rules = require("./rules.luau")

local M = {}

M.VERSION = 1
M.FILE_NAME = "rules.json"

-- Form fields, in the order they are written out as key/value pairs.
--   kind: "text" free text, "bool" on/off (absent = off),
--         "tri" Noctalia default / true / false, "choice" one of `choices`
M.FIELDS = {
  -- what to match
  { key = "appname", kind = "text", section = "match" },
  { key = "summary", kind = "text", section = "match" },
  { key = "body", kind = "text", section = "match" },
  { key = "text", kind = "text", section = "match" },
  {
    key = "urgency",
    kind = "choice",
    section = "match",
    choices = { "", "low", "normal", "critical", "!low", "!critical" },
  },
  { key = "category", kind = "text", section = "match" },
  { key = "desktop_entry", kind = "text", section = "match" },
  { key = "case_sensitive", kind = "bool", section = "match" },
  -- what to do
  { key = "sound", kind = "text", section = "actions" },
  { key = "sound_on_update", kind = "bool", section = "actions" },
  { key = "script", kind = "text", section = "actions" },
  { key = "stop", kind = "bool", section = "actions" },
  -- Noctalia's own behaviour
  { key = "show_toast", kind = "tri", section = "noctalia" },
  { key = "save_history", kind = "tri", section = "noctalia" },
  { key = "play_sound", kind = "tri", section = "noctalia" },
  { key = "bypass_dnd", kind = "tri", section = "noctalia" },
  { key = "allow_permanent", kind = "tri", section = "noctalia" },
  { key = "timeout", kind = "text", section = "noctalia" },
}

local FIELD_BY_KEY = {}
for _, f in ipairs(M.FIELDS) do
  FIELD_BY_KEY[f.key] = f
end
M.FIELD_BY_KEY = FIELD_BY_KEY

local function trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

-- ---------------------------------------------------------------------------
-- Spec text (the Settings page syntax): key=value; key="quoted; value"

local function specValue(s)
  if string.find(s, '[;"\n]') or string.match(s, "^%s") or string.match(s, "%s$") or s == "" then
    return '"' .. string.gsub(string.gsub(s, "\\", "\\\\"), '"', '\\"') .. '"'
  end
  return s
end

function M.formatSpec(kvs)
  local parts = {}
  for _, kv in ipairs(kvs) do
    table.insert(parts, kv[1] .. "=" .. specValue(kv[2]))
  end
  return table.concat(parts, "; ")
end

-- ---------------------------------------------------------------------------
-- Entries

function M.newEntry(name)
  return { name = name or "", enabled = true, values = {}, extra = "" }
end

function M.copyEntry(e)
  local values = {}
  for k, v in pairs(e.values or {}) do
    values[k] = v
  end
  return { name = e.name, enabled = e.enabled ~= false, values = values, extra = e.extra or "" }
end

-- A form value as it is stored: text is kept as typed (trimmed), bools are
-- "true" or absent, tri-states "true"/"false" or absent.
local function storedValue(field, v)
  if v == nil then
    return nil
  end
  v = trim(tostring(v))
  if v == "" then
    return nil
  end
  if field.kind == "bool" then
    return rules.parseBool(v) == true and "true" or nil
  elseif field.kind == "tri" then
    local b = rules.parseBool(v)
    if b == nil then
      return nil
    end
    return b and "true" or "false"
  end
  return v
end

-- Turns an editor entry into the {key, value} pairs rules.build() takes.
-- Returns pairs, err (err when the extra spec does not parse).
function M.toPairs(e)
  local kvs = {}
  local values = e.values or {}
  for _, f in ipairs(M.FIELDS) do
    local v = storedValue(f, values[f.key])
    if v ~= nil then
      table.insert(kvs, { f.key, v })
    end
  end
  local err = nil
  local extra = trim(e.extra or "")
  if extra ~= "" then
    local extraKvs, parseErr = rules.parseSpec(extra)
    if extraKvs == nil then
      err = "more keys: " .. tostring(parseErr)
    else
      for _, kv in ipairs(extraKvs) do
        table.insert(kvs, kv)
      end
    end
  end
  if e.enabled == false then
    table.insert(kvs, { "enabled", "false" })
  end
  return kvs, err
end

-- The rule as one line of Settings syntax (for copying / display).
function M.toSpec(e)
  local kvs = M.toPairs(e)
  return M.formatSpec(kvs)
end

-- Builds the rule object for one entry (origin "editor").
function M.buildRule(e)
  local kvs, err = M.toPairs(e)
  local rule = rules.build(e.name, kvs, "editor")
  if err ~= nil then
    table.insert(rule.errors, err)
    rule.valid = false
  end
  return rule
end

function M.buildRules(list)
  local out = {}
  for _, e in ipairs(list) do
    table.insert(out, M.buildRule(e))
  end
  return out
end

-- Turns {key, value} pairs (from a Settings rule or a rules file) into an
-- editor entry. Keys the form shows go into their field, everything else
-- into `extra`, so nothing is lost.
function M.fromPairs(name, kvs)
  local e = M.newEntry(name)
  local extra = {}
  local function keep(k, v)
    table.insert(extra, { k, v })
  end
  local function setTri(key, b)
    if e.values[key] == nil then
      e.values[key] = b and "true" or "false"
    end
  end
  for _, kv in ipairs(kvs) do
    local raw, v = kv[1], kv[2]
    local key = rules.normalizeKey(raw)
    local field = FIELD_BY_KEY[key]
    local b = rules.parseBool(v)
    if key == "enabled" and b ~= nil then
      e.enabled = b
    elseif key == "suppress" and b ~= nil then
      if b then
        setTri("show_toast", false)
        setTri("save_history", false)
        setTri("play_sound", false)
      end
    elseif key == "skip_display" and b ~= nil then
      setTri("show_toast", not b)
    elseif key == "history_ignore" and b ~= nil then
      setTri("save_history", not b)
    elseif key == "override_duration" and tonumber(trim(v)) ~= nil and e.values.timeout == nil then
      e.values.timeout = trim(v) .. "ms"
    elseif field == nil or e.values[key] ~= nil then
      keep(raw, v) -- no field for it, or the field is taken (a second script ...)
    elseif field.kind == "text" then
      if trim(v) == "" then
        keep(raw, v)
      else
        e.values[key] = v
      end
    elseif field.kind == "choice" then
      local lower = string.lower(trim(v))
      local known = false
      for _, c in ipairs(field.choices) do
        if c ~= "" and c == lower then
          known = true
        end
      end
      if known then
        e.values[key] = lower
      else
        keep(raw, v)
      end
    elseif b == nil then
      keep(raw, v) -- not a boolean: keep it so the rule still shows the error
    elseif field.kind == "bool" then
      if b then
        e.values[key] = "true"
      end
    else
      e.values[key] = b and "true" or "false"
    end
  end
  e.extra = M.formatSpec(extra)
  return e
end

-- Editor entry for an existing rule object (Settings or rules file), using
-- the pairs it was built from.
function M.fromRule(rule)
  local e = M.fromPairs(rule.name, rule.pairs or {})
  if rule.spec ~= nil and rules.parseSpec(rule.spec) == nil then
    e.extra = rule.spec -- does not parse: keep the text so the error stays visible
  end
  if rule.enabled == false then
    e.enabled = false
  end
  return e
end

-- ---------------------------------------------------------------------------
-- Validation of stored / received lists

-- Cleans a decoded list (from rules.json or the panel). Returns list, errors.
function M.normalizeList(raw)
  local out = {}
  local errors = {}
  if type(raw) == "table" and type(raw.rules) == "table" then
    raw = raw.rules
  end
  if type(raw) ~= "table" then
    return out, { "expected a list of rules" }
  end
  local seen = {}
  for i, item in ipairs(raw) do
    if type(item) ~= "table" or type(item.name) ~= "string" or trim(item.name) == "" then
      table.insert(errors, "rule " .. i .. ": missing name, skipped")
    else
      local e = M.newEntry(trim(string.gsub(item.name, "[\r\n]", " ")))
      if seen[e.name] then
        table.insert(errors, "rule " .. i .. ": duplicate name '" .. e.name .. "', skipped")
      else
        seen[e.name] = true
        e.enabled = item.enabled ~= false
        if type(item.values) == "table" then
          for k, v in pairs(item.values) do
            local field = FIELD_BY_KEY[k]
            if field ~= nil and (type(v) == "string" or type(v) == "boolean" or type(v) == "number") then
              e.values[k] = storedValue(field, v)
            end
          end
        end
        if type(item.extra) == "string" then
          e.extra = item.extra
        end
        table.insert(out, e)
      end
    end
  end
  return out, errors
end

function M.encode(list, jsonEncode)
  local rulesOut = {}
  for _, e in ipairs(list) do
    table.insert(rulesOut, { name = e.name, enabled = e.enabled ~= false, values = e.values, extra = e.extra or "" })
  end
  return jsonEncode({ version = M.VERSION, rules = rulesOut })
end

-- Problems with a name for an entry being saved: nil when fine.
-- `list` is the editor list, `index` the position being edited (nil = new).
function M.nameError(list, name, index)
  name = trim(name or "")
  if name == "" then
    return "give the rule a name"
  end
  if string.find(name, "[\r\n]") then
    return "the name cannot contain line breaks"
  end
  for i, e in ipairs(list) do
    if i ~= index and e.name == name then
      return "another rule is already called '" .. name .. "'"
    end
  end
  return nil
end

-- A name not used by any entry yet: base, base-2, base-3 ...
function M.uniqueName(list, base)
  base = trim(base or "")
  if base == "" then
    base = "rule"
  end
  local used = {}
  for _, e in ipairs(list) do
    used[e.name] = true
  end
  if not used[base] then
    return base
  end
  local n = 2
  while used[base .. "-" .. n] do
    n = n + 1
  end
  return base .. "-" .. n
end

-- Short human description of an entry, e.g. "Slack · title *mention*".
function M.describeMatch(e)
  local v = e.values or {}
  local parts = {}
  local labels = {
    { "appname", "" }, { "summary", "title " }, { "body", "body " }, { "text", "text " },
    { "category", "category " }, { "desktop_entry", "entry " },
  }
  for _, l in ipairs(labels) do
    if v[l[1]] ~= nil and v[l[1]] ~= "" then
      table.insert(parts, l[2] .. v[l[1]])
    end
  end
  if v.urgency ~= nil and v.urgency ~= "" then
    table.insert(parts, "urgency " .. v.urgency)
  end
  if trim(e.extra or "") ~= "" then
    table.insert(parts, trim(e.extra))
  end
  if #parts == 0 then
    return "every notification"
  end
  return table.concat(parts, " · ")
end

return M
