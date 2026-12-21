--!nonstrict
-- Rule parsing, validation, compilation and evaluation.
--
-- Rules come from two places:
--   * the plugin's Settings page: a string map of  name -> "key=value; key=value"
--   * an optional rules file in dunstrc-like INI syntax:
--         [name]
--         key = value
--
-- Both use the same keys. Criteria (all must match, like dunst):
--   appname summary body text icon category desktop_entry stack_tag hint:<name>
--     value is a glob (full match, case-insensitive by default), or a regular
--     expression with a "re:" prefix (search semantics). A leading "!" negates.
--   urgency      low | normal | critical, comma separated, "!" negates
--   transient    true | false
--   is_update    true | false   (the notification replaces an earlier one)
--
-- Actions:
--   sound            file path, or a sound-theme name (e.g. message-new-instant),
--                    or "none" to play no custom sound (shields later rules)
--   sound_on_update  also play the sound for replacing updates (default false)
--   script           executable path or shell command, run with dunst-compatible
--                    environment variables and arguments
--   stop             stop evaluating later rules after this one
--
-- Noctalia overrides (written to native [notification.filter] entries):
--   show_toast save_history play_sound bypass_dnd allow_permanent  (true|false)
--   override_duration (ms)   timeout (dunst style: 10s, 500ms, 2m; bare = s)
--   suppress = true   (no toast, no history, no sound)
--   dunst aliases: skip_display, history_ignore, msg_urgency, match_transient
--
-- Rule options: enabled (true|false), case_sensitive (true|false)
--
-- Order: rules are checked in order and, like Noctalia's own filters, the first
-- matching rule that sets a property wins. Scripts of all matching rules run.

local regex = require("./regex.luau")
local notification = require("./notification.luau")

local M = {}

local PATTERN_FIELDS = {
  appname = true, summary = true, body = true, text = true, icon = true,
  category = true, desktop_entry = true, stack_tag = true,
}

local BOOL_ACTIONS = { sound_on_update = true, stop = true, enabled = true, case_sensitive = true }

local NATIVE_BOOLS = {
  show_toast = true, save_history = true, play_sound = true, bypass_dnd = true, allow_permanent = true,
}

local ALIASES = {
  msg_urgency = "urgency",
  match_transient = "transient",
  final = "stop",
  ["desktop-entry"] = "desktop_entry",
  app_name = "appname",
  app = "appname",
  exec = "script",
}

-- dunst rule keys that only change dunst's own rendering: accepted with a
-- warning so an existing dunstrc can be pointed at without errors.
local DUNST_IGNORED = {
  format = true, background = true, foreground = true, highlight = true, frame_color = true,
  new_icon = true, default_icon = true, set_category = true, set_stack_tag = true,
  set_transient = true, fullscreen = true, icon_position = true, markup = true,
  word_wrap = true, ellipsize = true, alignment = true, hide_text = true, action_name = true,
  override_pause_level = true, match_dbus_timeout = true, icon_size = true, min_icon_size = true,
  max_icon_size = true, set_icon_size = true, history_length = true,
}

-- dunstrc sections that are not rules.
local DUNST_NON_RULE_SECTIONS = {
  global = true, experimental = true, urgency_low = true, urgency_normal = true,
  urgency_critical = true, shortcuts = true, frame = true, play_sound = true,
}

local function trim(s)
  return (string.gsub(s, "^%s*(.-)%s*$", "%1"))
end

local function normalizeKey(key)
  key = trim(key)
  local lower = string.lower(key)
  for _, prefix in ipairs({ "hint:", "hint." }) do
    if string.sub(lower, 1, #prefix) == prefix then
      return "hint:" .. trim(string.sub(key, #prefix + 1))
    end
  end
  lower = string.gsub(lower, "%-", "_")
  return ALIASES[lower] or lower
end

local function parseBool(value)
  local v = string.lower(trim(value))
  if v == "true" or v == "yes" or v == "on" or v == "1" then
    return true
  end
  if v == "false" or v == "no" or v == "off" or v == "0" then
    return false
  end
  return nil
end

-- Parses dunst-style durations into milliseconds: "10s" "500ms" "2m" "1h";
-- a bare number is seconds (dunst semantics).
local function parseDuration(value)
  local v = string.lower(trim(value))
  local num, unit = string.match(v, "^(%d+%.?%d*)%s*(%a*)$")
  num = tonumber(num)
  if num == nil then
    return nil
  end
  local factor = ({ [""] = 1000, s = 1000, ms = 1, m = 60000, h = 3600000, d = 86400000 })[unit]
  if factor == nil then
    return nil
  end
  return math.floor(num * factor + 0.5)
end

-- ---------------------------------------------------------------------------
-- Spec syntax used in the Settings page: key=value pairs separated by ";" or
-- newlines. Values may be double-quoted (\" and \\ escapes); in unquoted
-- values "\;" is a literal semicolon. Returns a list of {key, value} or nil, err.

function M.parseSpec(spec)
  local pairsOut = {}
  local i = 1
  local len = #spec
  while i <= len do
    -- skip separators and whitespace
    while i <= len and string.find(string.sub(spec, i, i), "[%s;]") do
      i = i + 1
    end
    if i > len then
      break
    end
    local eq = string.find(spec, "=", i, true)
    if eq == nil then
      return nil, "expected key=value near '" .. trim(string.sub(spec, i, i + 20)) .. "'"
    end
    local key = trim(string.sub(spec, i, eq - 1))
    if key == "" or string.find(key, "[;\n]") then
      return nil, "expected key=value near '" .. trim(string.sub(spec, i, eq)) .. "'"
    end
    i = eq + 1
    while i <= len and string.find(string.sub(spec, i, i), "[ \t]") do
      i = i + 1
    end
    local value
    if string.sub(spec, i, i) == '"' then
      local buf = {}
      i = i + 1
      local closed = false
      while i <= len do
        local ch = string.sub(spec, i, i)
        if ch == "\\" and i < len then
          local nx = string.sub(spec, i + 1, i + 1)
          if nx == '"' or nx == "\\" then
            table.insert(buf, nx)
          else
            table.insert(buf, ch .. nx)
          end
          i = i + 2
        elseif ch == '"' then
          closed = true
          i = i + 1
          break
        else
          table.insert(buf, ch)
          i = i + 1
        end
      end
      if not closed then
        return nil, "unterminated quote in value of '" .. key .. "'"
      end
      value = table.concat(buf)
      while i <= len and string.find(string.sub(spec, i, i), "[ \t]") do
        i = i + 1
      end
      if i <= len and not string.find(string.sub(spec, i, i), "[;\n]") then
        return nil, "unexpected text after quoted value of '" .. key .. "'"
      end
    else
      local buf = {}
      while i <= len do
        local ch = string.sub(spec, i, i)
        if ch == "\\" and string.sub(spec, i + 1, i + 1) == ";" then
          table.insert(buf, ";")
          i = i + 2
        elseif ch == ";" or ch == "\n" then
          break
        else
          table.insert(buf, ch)
          i = i + 1
        end
      end
      value = trim(table.concat(buf))
    end
    table.insert(pairsOut, { key, value })
  end
  return pairsOut
end

-- ---------------------------------------------------------------------------
-- INI (dunstrc-like) rules file. Returns { {name=, pairs=, line=} ... }, errors.

local function unquoteIni(value)
  value = trim(value)
  if #value >= 2 and string.sub(value, 1, 1) == '"' and string.sub(value, -1) == '"' then
    local inner = string.sub(value, 2, -2)
    inner = string.gsub(inner, '\\(["\\])', "%1")
    return inner
  end
  return value
end

function M.parseIni(text)
  local sections = {}
  local errors = {}
  local current = nil
  local lineNo = 0
  for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
    lineNo = lineNo + 1
    local l = trim(string.gsub(line, "\r$", ""))
    if l == "" or string.sub(l, 1, 1) == "#" or string.sub(l, 1, 1) == ";" then
      -- blank or comment
    elseif string.sub(l, 1, 1) == "[" then
      local name = string.match(l, "^%[%s*(.-)%s*%]$")
      if name == nil or name == "" then
        table.insert(errors, "line " .. lineNo .. ": malformed section header")
        current = nil
      else
        current = { name = name, pairs = {}, line = lineNo }
        table.insert(sections, current)
      end
    else
      local key, value = string.match(l, "^([^=]-)%s*=%s*(.*)$")
      if key == nil or trim(key) == "" then
        table.insert(errors, "line " .. lineNo .. ": expected key = value")
      elseif current == nil then
        table.insert(errors, "line " .. lineNo .. ": key outside of a [section]")
      else
        table.insert(current.pairs, { trim(key), unquoteIni(value) })
      end
    end
  end
  return sections, errors
end

-- ---------------------------------------------------------------------------
-- Rule compilation

local function compilePattern(rule, field, raw, caseSensitive)
  local negate = false
  local body = raw
  if string.sub(body, 1, 1) == "!" then
    negate = true
    body = string.sub(body, 2)
  end
  local mode = "glob"
  local source
  local lower = string.lower(body)
  if string.sub(lower, 1, 3) == "re:" then
    mode = "regex"
    source = string.sub(body, 4)
  else
    if string.sub(lower, 1, 5) == "glob:" then
      body = string.sub(body, 6)
    end
    source = regex.fromGlob(body)
  end
  local compiled, err = regex.compile(source, { icase = not caseSensitive })
  if compiled == nil then
    table.insert(rule.errors, field .. ": invalid " .. mode .. " '" .. body .. "': " .. tostring(err))
    return nil
  end
  return {
    field = field,
    raw = raw,
    mode = mode,
    glob = mode == "glob" and body or nil,
    ecma = source,
    negate = negate,
    re = compiled,
  }
end

local URGENCY_SET = { low = true, normal = true, critical = true }

-- Builds a rule object from a name and a list of {key, value} pairs.
-- `origin` is a short label ("settings" / "file:12") for diagnostics.
function M.build(name, kvs, origin)
  local rule = {
    name = name,
    origin = origin,
    enabled = true,
    caseSensitive = false,
    criteria = {},
    sound = nil,
    soundOnUpdate = false,
    scripts = {},
    stop = false,
    native = {},
    nativeExplicit = {},
    errors = {},
    warnings = {},
    keys = {},
    pairs = kvs, -- as written, so the rule editor can import it
  }

  -- First pass: options that influence how criteria compile.
  for _, kv in ipairs(kvs) do
    if normalizeKey(kv[1]) == "case_sensitive" then
      local b = parseBool(kv[2])
      if b == nil then
        table.insert(rule.errors, "case_sensitive: expected true or false")
      else
        rule.caseSensitive = b
      end
    end
  end

  local pendingPatterns = {}
  for _, kv in ipairs(kvs) do
    local key = normalizeKey(kv[1])
    local value = kv[2]
    rule.keys[key] = value
    if value == "" and key ~= "script" then
      table.insert(rule.errors, key .. ": empty value")
    elseif PATTERN_FIELDS[key] or string.sub(key, 1, 5) == "hint:" then
      table.insert(pendingPatterns, { key, value })
    elseif key == "urgency" then
      local negate = false
      local list = value
      if string.sub(list, 1, 1) == "!" then
        negate = true
        list = string.sub(list, 2)
      end
      local set = {}
      local ok = true
      for item in string.gmatch(list, "[^,%s]+") do
        local u = string.lower(item)
        if not URGENCY_SET[u] then
          table.insert(rule.errors, "urgency: unknown level '" .. item .. "' (use low, normal, critical)")
          ok = false
        end
        set[u] = true
      end
      if ok then
        table.insert(rule.criteria, { field = "urgency", raw = value, set = set, negate = negate })
      end
    elseif key == "transient" or key == "is_update" then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, key .. ": expected true or false")
      else
        table.insert(rule.criteria, { field = key, raw = value, bool = b })
      end
    elseif key == "sound" then
      rule.sound = trim(value)
    elseif key == "script" then
      if trim(value) ~= "" then
        table.insert(rule.scripts, trim(value))
      end
    elseif BOOL_ACTIONS[key] then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, key .. ": expected true or false")
      elseif key == "sound_on_update" then
        rule.soundOnUpdate = b
      elseif key == "stop" then
        rule.stop = b
      elseif key == "enabled" then
        rule.enabled = b
      end
    elseif NATIVE_BOOLS[key] then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, key .. ": expected true or false")
      else
        rule.native[key] = b
        rule.nativeExplicit[key] = true
      end
    elseif key == "suppress" then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, "suppress: expected true or false")
      elseif b then
        rule.native.show_toast = false
        rule.native.save_history = false
        rule.native.play_sound = false
        rule.nativeExplicit.play_sound = true
      end
    elseif key == "skip_display" then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, "skip_display: expected true or false")
      else
        rule.native.show_toast = not b
      end
    elseif key == "history_ignore" then
      local b = parseBool(value)
      if b == nil then
        table.insert(rule.errors, "history_ignore: expected true or false")
      else
        rule.native.save_history = not b
      end
    elseif key == "override_duration" then
      local ms = tonumber(trim(value))
      if ms == nil or ms < 0 or ms ~= math.floor(ms) then
        table.insert(rule.errors, "override_duration: expected a whole number of milliseconds")
      else
        rule.native.override_duration = ms
      end
    elseif key == "timeout" then
      local ms = parseDuration(value)
      if ms == nil then
        table.insert(rule.errors, "timeout: expected a duration such as 10s, 500ms or 2m")
      else
        rule.native.override_duration = ms
      end
    elseif key == "case_sensitive" then
      -- handled in the first pass
    elseif DUNST_IGNORED[key] then
      table.insert(rule.warnings, key .. ": dunst display option, ignored")
    else
      table.insert(rule.errors, "unknown key '" .. kv[1] .. "'")
    end
  end

  for _, p in ipairs(pendingPatterns) do
    local c = compilePattern(rule, p[1], p[2], rule.caseSensitive)
    if c ~= nil then
      table.insert(rule.criteria, c)
    end
  end

  local hasAction = rule.sound ~= nil or #rule.scripts > 0 or rule.stop or next(rule.native) ~= nil
  if not hasAction and #rule.errors == 0 then
    table.insert(rule.warnings, "rule has no actions")
  end
  rule.valid = #rule.errors == 0
  return rule
end

-- Builds rules from the Settings string map (name -> spec), ordered by name to
-- match the order the Settings page displays them in.
function M.fromSettingsMap(map)
  local names = {}
  if type(map) == "table" then
    for name in pairs(map) do
      table.insert(names, name)
    end
  end
  table.sort(names)
  local out = {}
  for _, name in ipairs(names) do
    local spec = tostring(map[name] or "")
    local kvs, err = M.parseSpec(spec)
    local rule
    if kvs == nil then
      rule = M.build(name, {}, "settings")
      rule.errors = { err }
      rule.warnings = {}
      rule.valid = false
    else
      rule = M.build(name, kvs, "settings")
    end
    rule.spec = spec
    table.insert(out, rule)
  end
  return out
end

-- Builds rules from rules-file text. Returns rules, fileErrors.
function M.fromIni(text, label)
  local sections, errors = M.parseIni(text)
  local out = {}
  for _, s in ipairs(sections) do
    if not DUNST_NON_RULE_SECTIONS[string.lower(s.name)] then
      local rule = M.build(s.name, s.pairs, (label or "file") .. ":" .. s.line)
      table.insert(out, rule)
    end
  end
  return out, errors
end

-- ---------------------------------------------------------------------------
-- Evaluation

-- Returns hit, slow (slow = the regex ran out of its backtracking budget and
-- the criterion was treated as not matching).
local function criterionMatches(c, n)
  local hit, slow = false, false
  if c.field == "urgency" then
    hit = c.set[n.urgency] == true
  elseif c.field == "transient" then
    hit = (n.transient == true) == c.bool
  elseif c.field == "is_update" then
    hit = (n.isUpdate == true) == c.bool
  elseif c.field == "text" then
    local a, errA = c.re:test(n.summary or "")
    hit = a == true
    if not hit then
      local b, errB = c.re:test(n.body or "")
      hit = b == true
      slow = errA ~= nil or errB ~= nil
    end
  else
    local value = notification.field(n, c.field)
    if value ~= nil then -- an absent hint never matches (but "!" turns that into a match)
      local r, err = c.re:test(value)
      hit = r == true
      slow = err ~= nil
    end
  end
  if slow then
    return false, true -- unknown result: never let it match, negated or not
  end
  if c.negate then
    return not hit, false
  end
  return hit, false
end

-- Returns matched, slow.
function M.matches(rule, n)
  if not rule.valid or not rule.enabled then
    return false, false
  end
  for _, c in ipairs(rule.criteria) do
    local hit, slow = criterionMatches(c, n)
    if not hit then
      return false, slow
    end
  end
  return true, false
end

-- CPU time allowed for one evaluation (seconds). Noctalia gives a plugin
-- callback about 25 ms; the rest is left for sounds, scripts and bookkeeping.
M.EVAL_BUDGET = 0.012

-- Applies the matching rules in order. Like Noctalia's own filters, the first
-- matching rule that sets a property decides it (a sound, "sound=none",
-- bypass_dnd); scripts of every matching rule run; `stop` ends evaluation.
-- Returns { matched = {names}, sound = value|nil, soundRule, soundOnUpdate,
--           scripts = { {command, rule} }, bypassDnd = bool,
--           slow = {rules whose pattern ran out of budget}, truncated = bool }
function M.evaluate(rules, n)
  local plan = {
    matched = {}, sound = nil, soundRule = nil, soundOnUpdate = false, scripts = {}, bypassDnd = false,
    slow = {}, truncated = false,
  }
  local soundDecided = false
  local dndDecided = false
  local started = os.clock()
  for _, rule in ipairs(rules) do
    if os.clock() - started > M.EVAL_BUDGET then
      plan.truncated = true
      break
    end
    local matched, slow = M.matches(rule, n)
    if slow then
      table.insert(plan.slow, rule.name)
    end
    if matched then
      table.insert(plan.matched, rule.name)
      if rule.sound ~= nil and not soundDecided then
        soundDecided = true
        if string.lower(rule.sound) ~= "none" then
          plan.sound = rule.sound
          plan.soundRule = rule.name
          plan.soundOnUpdate = rule.soundOnUpdate
        end
      end
      for _, cmd in ipairs(rule.scripts) do
        table.insert(plan.scripts, { command = cmd, rule = rule.name })
      end
      if rule.native.bypass_dnd ~= nil and not dndDecided then
        dndDecided = true
        plan.bypassDnd = rule.native.bypass_dnd
      end
      if rule.stop then
        break
      end
    end
  end
  return plan
end

M.parseBool = parseBool
M.parseDuration = parseDuration
M.normalizeKey = normalizeKey

return M
