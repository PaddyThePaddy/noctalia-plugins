--!nonstrict
-- Maps rules onto Noctalia's native notification filters.
--
-- Toast visibility, history, Noctalia's own notification sound, DND bypass,
-- permanence and the display duration are decided inside Noctalia before any
-- plugin could react, so those overrides are written as native
-- [notification.filter.*] tables into a TOML file in Noctalia's config folder
-- (hot-reloaded by Noctalia).
--
-- A native filter can only match:
--   match          one token: app name substring, or exact desktop-entry/category
--   match_content  an ECMAScript regex searched in the summary OR the body
-- so rules are classified as:
--   exact        the filter selects the same notifications as the rule
--   approximate  the filter selects a superset (e.g. summary-only patterns are
--                also tried against the body)
--   unsupported  the rule needs criteria native filters cannot express
--                (urgency, icon, hints, negation, ...); no filter is written
--
-- Native filters are first-match-wins. To keep "first matching rule decides
-- each property" semantics, a filter inherits properties it does not set from
-- later rules that are certainly broader (catch-all rules, or rules with the
-- same app token and no content pattern), until a rule with stop=true.

local regex = require("./regex.luau")

local M = {}

M.PREFIX = "nrules-"
M.FILE_NAME = "zz-notification-rules.toml"

local PROPS = { "show_toast", "save_history", "play_sound", "bypass_dnd", "allow_permanent", "override_duration" }

local TOKEN_FIELDS = { appname = true, desktop_entry = true, category = true }
local CONTENT_FIELDS = { summary = true, body = true, text = true }

-- Returns the native properties a rule sets, including the implied
-- play_sound = false when the rule plays its own sound.
local function ruleProps(rule)
  local props = {}
  for _, key in ipairs(PROPS) do
    if rule.native[key] ~= nil then
      props[key] = rule.native[key]
    end
  end
  if rule.sound ~= nil and string.lower(rule.sound) ~= "none" and not rule.nativeExplicit.play_sound then
    props.play_sound = false
  end
  return props
end

local function tokenFromGlob(glob)
  local core = string.gsub(glob, "^%*+", "")
  core = string.gsub(core, "%*+$", "")
  if core == "" or not regex.globIsLiteral(core) then
    return nil
  end
  return string.lower(core)
end

-- Classifies one rule. Returns
--   { status = "none"|"exact"|"approximate"|"unsupported", props, match,
--     matchContent, reasons = {}, catchAll = bool }
function M.mapRule(rule)
  local out = { status = "none", reasons = {}, props = ruleProps(rule) }
  if not rule.valid or not rule.enabled then
    return out
  end
  local approximate = false
  local unsupported = {}
  local tokens = {}
  local contents = {}
  local contentFields = {}

  for _, c in ipairs(rule.criteria) do
    local f = c.field
    if c.negate then
      table.insert(unsupported, f .. " (negated)")
    elseif TOKEN_FIELDS[f] then
      local token = c.mode == "glob" and tokenFromGlob(c.glob) or nil
      if token == nil then
        table.insert(unsupported, f .. " (only plain names or *name* work natively)")
      else
        table.insert(tokens, token)
      end
    elseif CONTENT_FIELDS[f] then
      table.insert(contents, c.ecma)
      contentFields[f] = true
    else
      table.insert(unsupported, f)
    end
  end

  if #unsupported > 0 then
    out.status = "unsupported"
    for _, u in ipairs(unsupported) do
      table.insert(out.reasons, "cannot match " .. u .. " natively")
    end
    return out
  end

  if #tokens > 1 then
    approximate = true
    table.insert(out.reasons, "only the first of appname/desktop_entry/category is used natively")
  end
  out.match = tokens[1]

  if #contents == 1 then
    out.matchContent = contents[1]
  elseif #contents > 1 then
    local parts = {}
    for _, src in ipairs(contents) do
      table.insert(parts, "(?:" .. src .. ")")
    end
    out.matchContent = table.concat(parts, "|")
    approximate = true
    table.insert(out.reasons, "several text patterns are combined with OR natively")
  end
  if (contentFields.summary or contentFields.body) and #contents == 1 then
    approximate = true
    table.insert(out.reasons, "native filters search summary and body together")
  end
  if rule.caseSensitive then
    approximate = true
    table.insert(out.reasons, "native filters are case-insensitive")
  end

  out.catchAll = out.match == nil and out.matchContent == nil
  if out.catchAll then
    -- A native filter needs a match or a pattern; ".*" matches everything,
    -- including Noctalia's internal toasts.
    out.matchContent = ".*"
  end

  out.status = approximate and "approximate" or "exact"
  return out
end

-- True when every notification `narrow` matches is certainly also matched by
-- `broad` (used for property inheritance between filters).
local function certainlyBroader(broad, narrow)
  if broad.catchAll then
    return true
  end
  return broad.matchContent == nil and broad.match ~= nil and broad.match == narrow.match
end

local function sanitizeName(name)
  local s = string.lower(name)
  s = string.gsub(s, "[^%w%-_]+", "-")
  s = string.gsub(s, "%-+", "-")
  s = string.gsub(s, "^%-", "")
  s = string.gsub(s, "%-$", "")
  if s == "" then
    s = "rule"
  end
  return string.sub(s, 1, 48)
end

M.sanitizeName = sanitizeName

-- Plans native filters for an ordered rule list.
-- Returns { filters = { {name, rule, map, props} }, perRule = { [ruleName] = map } }
function M.plan(rules)
  local maps = {}
  for i, rule in ipairs(rules) do
    maps[i] = M.mapRule(rule)
  end
  local filters = {}
  local perRule = {}
  for i, rule in ipairs(rules) do
    local map = maps[i]
    perRule[rule.name] = map
    local mappable = map.status == "exact" or map.status == "approximate"
    if mappable then
      local props = {}
      for k, v in pairs(map.props) do
        props[k] = v
      end
      local inherited = false
      if not rule.stop then
        for j = i + 1, #rules do
          local later = maps[j]
          local laterRule = rules[j]
          local laterMappable = later.status == "exact" or later.status == "approximate"
          if laterMappable and certainlyBroader(later, map) then
            for k, v in pairs(later.props) do
              if props[k] == nil then
                props[k] = v
                inherited = true
              end
            end
            if laterRule.stop then
              break
            end
          end
        end
      end
      -- A filter only matters when the rule itself sets properties, or when it
      -- shields its notifications from later filters (stop=true). A rule that
      -- sets nothing must not get a filter: its notifications have to fall
      -- through to the later filters, exactly like rule evaluation does.
      local ownProps = next(map.props) ~= nil
      local shields = rule.stop and not ownProps
      if ownProps or shields then
        local laterHasNative = false
        if shields then
          for j = i + 1, #rules do
            if next(maps[j].props) ~= nil then
              laterHasNative = true
              break
            end
          end
        end
        if ownProps or laterHasNative then
          map.inherited = inherited
          table.insert(filters, {
            name = string.format("%s%02d-%s", M.PREFIX, #filters + 1, sanitizeName(rule.name)),
            rule = rule,
            map = map,
            props = props,
          })
          map.filterName = filters[#filters].name
        end
      end
    end
  end
  return { filters = filters, perRule = perRule }
end

-- ---------------------------------------------------------------------------
-- TOML rendering

function M.tomlString(s)
  local out = string.gsub(s, '[%c"\\]', function(ch)
    if ch == "\\" then
      return "\\\\"
    elseif ch == '"' then
      return '\\"'
    elseif ch == "\n" then
      return "\\n"
    elseif ch == "\t" then
      return "\\t"
    elseif ch == "\r" then
      return "\\r"
    end
    return string.format("\\u%04X", string.byte(ch))
  end)
  return '"' .. out .. '"'
end

local function tomlArray(list)
  local parts = {}
  for _, s in ipairs(list) do
    table.insert(parts, M.tomlString(s))
  end
  return "[" .. table.concat(parts, ", ") .. "]"
end

-- Renders the generated config file. `otherOrder` lists the user's own filter
-- names (kept after ours in filter_order). Returns nil when there is nothing
-- to write.
function M.render(plan, otherOrder, pluginId)
  if #plan.filters == 0 then
    return nil
  end
  local lines = {
    "# Generated by the Notification Rules plugin (" .. (pluginId or "notification-rules") .. ").",
    "# Do not edit: this file is rewritten whenever the rules change and removed",
    "# when the plugin is disabled. Edit the rules in the plugin's settings instead.",
    "",
    "[notification]",
  }
  local order = {}
  for _, f in ipairs(plan.filters) do
    table.insert(order, f.name)
  end
  for _, name in ipairs(otherOrder or {}) do
    if string.sub(name, 1, #M.PREFIX) ~= M.PREFIX then
      table.insert(order, name)
    end
  end
  table.insert(lines, "filter_order = " .. tomlArray(order))
  for _, f in ipairs(plan.filters) do
    table.insert(lines, "")
    table.insert(lines, "# rule: " .. string.gsub(f.rule.name, "[\r\n]", " ") .. " (" .. f.map.status .. ")")
    table.insert(lines, "[notification.filter." .. f.name .. "]")
    table.insert(lines, "enabled = true")
    if f.map.match ~= nil then
      table.insert(lines, "match = " .. M.tomlString(f.map.match))
    end
    if f.map.matchContent ~= nil then
      table.insert(lines, "match_content = " .. M.tomlString(f.map.matchContent))
    end
    for _, key in ipairs(PROPS) do
      local v = f.props[key]
      if v ~= nil then
        if type(v) == "boolean" then
          table.insert(lines, key .. " = " .. (v and "true" or "false"))
        else
          table.insert(lines, key .. " = " .. string.format("%d", v))
        end
      end
    end
  end
  table.insert(lines, "")
  return table.concat(lines, "\n")
end

-- ---------------------------------------------------------------------------
-- Parsing `noctalia msg config-get` output

-- Parses a TOML array of strings such as  [ 'a', "b" ].
function M.parseStringArray(text)
  local out = {}
  if type(text) ~= "string" then
    return out
  end
  local i = 1
  local len = #text
  while i <= len do
    local ch = string.sub(text, i, i)
    if ch == "'" then
      local close = string.find(text, "'", i + 1, true)
      if close == nil then
        break
      end
      table.insert(out, string.sub(text, i + 1, close - 1))
      i = close + 1
    elseif ch == '"' then
      local buf = {}
      i = i + 1
      while i <= len do
        local c = string.sub(text, i, i)
        if c == "\\" then
          local nx = string.sub(text, i + 1, i + 1)
          if nx == "n" then
            table.insert(buf, "\n")
          elseif nx == "t" then
            table.insert(buf, "\t")
          else
            table.insert(buf, nx)
          end
          i = i + 2
        elseif c == '"' then
          break
        else
          table.insert(buf, c)
          i = i + 1
        end
      end
      table.insert(out, table.concat(buf))
      i = i + 1
    else
      i = i + 1
    end
  end
  return out
end

-- Parses the table headers ("[name]" lines) of a config-get table dump.
function M.parseTableNames(text)
  local out = {}
  if type(text) ~= "string" then
    return out
  end
  for line in string.gmatch(text, "[^\n]+") do
    local name = string.match(line, "^%s*%[(.-)%]%s*$")
    if name ~= nil and string.sub(name, 1, 1) ~= "[" then
      local quoted = string.match(name, "^['\"](.*)['\"]$")
      table.insert(out, quoted or name)
    end
  end
  return out
end

-- Returns the user's own filters that Noctalia runs ahead of at least one of
-- ours, given the effective filter_order (config-get output). Native filters
-- are first-match-wins, so these decide toast / sound / history first where
-- they match the same notifications. Happens when settings.toml (written by
-- Noctalia's Settings window) has its own filter_order: it overrides the order
-- in our file, and Noctalia appends our filters after the listed ones.
function M.userFiltersAhead(orderText)
  local ahead = {}
  local pendingNames = {}
  for _, name in ipairs(M.parseStringArray(orderText)) do
    if string.sub(name, 1, #M.PREFIX) == M.PREFIX then
      for _, other in ipairs(pendingNames) do
        table.insert(ahead, other)
      end
      pendingNames = {}
    else
      table.insert(pendingNames, name)
    end
  end
  return ahead
end

-- Merges the user's filter order with any filter names missing from it,
-- dropping our own generated names.
function M.otherFilterOrder(orderText, tableText)
  local seen = {}
  local out = {}
  local function add(name)
    if name ~= "" and not seen[name] and string.sub(name, 1, #M.PREFIX) ~= M.PREFIX then
      seen[name] = true
      table.insert(out, name)
    end
  end
  for _, name in ipairs(M.parseStringArray(orderText)) do
    add(name)
  end
  for _, name in ipairs(M.parseTableNames(tableText)) do
    add(name)
  end
  return out
end

return M
