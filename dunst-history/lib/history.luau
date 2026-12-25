--!nonstrict
-- Dunst History - pure helpers: decoding dunst's history (busctl JSON),
-- body markup, timestamps, day grouping, search and the unseen count.
--
-- Written in the syntax shared by Luau and Lua 5.4 so tests/run.lua can test
-- it with a stock interpreter.

local M = {}

local function trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

M.trim = trim

-- busctl's {type = "s", data = ...} variant -> plain value.
local function plain(v)
  if type(v) == "table" and v.data ~= nil then
    return v.data
  end
  return v
end

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'", nbsp = " " }

local function decodeEntities(s)
  return (string.gsub(s, "&(#?[%w]+);", function(name)
    local num = string.match(name, "^#(%d+)$")
    local hex = string.match(name, "^#[xX](%x+)$")
    local code = num and tonumber(num) or (hex and tonumber(hex, 16))
    if code ~= nil then
      if code < 128 then
        return string.char(code)
      end
      return utf8 and utf8.char(code) or "?"
    end
    return ENTITIES[string.lower(name)]
  end))
end

-- Notification bodies may carry the spec's markup subset (<b> <i> <u> <a>
-- <img> <br>) and entities; dunst keeps the raw text in history. Only real
-- tags are removed ("<3" and "a < b" survive).
function M.stripMarkup(s)
  if s == nil or s == "" then
    return ""
  end
  s = string.gsub(s, "<[bB][rR]%s*/?>", "\n")
  s = string.gsub(s, "<img[^>]-alt=\"([^\"]*)\"[^>]*>", "%1")
  s = string.gsub(s, "</?%a[%w]*[^<>]*>", "")
  return decodeEntities(s)
end

-- dunst timestamps are microseconds of CLOCK_BOOTTIME, the clock behind the
-- first field of /proc/uptime.
function M.parseUptime(text)
  return tonumber(string.match(text or "", "^%s*([%d%.]+)"))
end

-- Converts one entry of NotificationListHistory (a{sv}) to a plain table.
-- uptime/nowSec: /proc/uptime seconds and os.time() read at the same moment;
-- without them `time` is nil.
function M.entry(raw, uptime, nowSec)
  if type(raw) ~= "table" then
    return nil
  end
  local id = tonumber(plain(raw.id))
  if id == nil then
    return nil
  end
  local ts = tonumber(plain(raw.timestamp))
  local time = nil
  if ts ~= nil and uptime ~= nil and nowSec ~= nil then
    time = math.floor(nowSec - (uptime - ts / 1000000) + 0.5)
  end
  local urls = {}
  for url in string.gmatch(tostring(plain(raw.urls) or ""), "[^%s]+") do
    table.insert(urls, url)
  end
  local progress = tonumber(plain(raw.progress))
  local urgency = string.lower(tostring(plain(raw.urgency) or "normal"))
  if urgency ~= "low" and urgency ~= "critical" then
    urgency = "normal"
  end
  return {
    id = id,
    -- dunst's timestamp (µs of CLOCK_BOOTTIME): increases with every new
    -- notification during a boot, unlike ids (dunst reuses an unknown
    -- replaces_id as the id, so Electron apps send ids like 1458)
    stamp = ts or 0,
    appName = tostring(plain(raw.appname) or ""),
    summary = tostring(plain(raw.summary) or ""),
    body = M.stripMarkup(tostring(plain(raw.body) or "")),
    urgency = urgency,
    category = tostring(plain(raw.category) or ""),
    icon = tostring(plain(raw.icon_path) or ""),
    stackTag = tostring(plain(raw.stack_tag) or ""),
    urls = urls,
    progress = (progress ~= nil and progress >= 0) and progress or nil,
    time = time,
  }
end

-- Decoded `busctl --json=short call ... NotificationListHistory` output
-- ({type = "aa{sv}", data = {{...}}}) -> entries, newest first.
function M.fromHistory(record, uptime, nowSec)
  local out = {}
  if type(record) ~= "table" or type(record.data) ~= "table" then
    return out
  end
  local list = record.data[1]
  if type(list) ~= "table" then
    return out
  end
  for _, raw in ipairs(list) do
    local e = M.entry(raw, uptime, nowSec)
    if e ~= nil then
      table.insert(out, e)
    end
  end
  -- by arrival time, not id: dunst reuses an unknown replaces_id as the id,
  -- so an old Electron notification (id 1458) would sort above a new one (8)
  table.sort(out, function(a, b)
    if a.stamp ~= b.stamp then
      return a.stamp > b.stamp
    end
    return a.id > b.id
  end)
  return out
end

-- Splits scripts/snapshot.sh output: one "<tag> <json>" line per item.
function M.parseSnapshot(text, decode)
  local snap = { props = {} }
  for line in string.gmatch((text or "") .. "\n", "([^\n]*)\n") do
    local tag, rest = string.match(line, "^(%S+)%s?(.*)$")
    if tag == "server" then
      local r = decode(rest)
      if type(r) == "table" and type(r.data) == "table" then
        snap.server = { name = tostring(r.data[1] or ""), vendor = tostring(r.data[2] or ""), version = tostring(r.data[3] or "") }
      end
    elseif tag == "history" then
      snap.history = decode(rest)
    elseif tag == "uptime" then
      snap.uptime = M.parseUptime(rest)
    elseif tag == "boot" then
      snap.boot = rest
    elseif tag == "now" then
      snap.now = tonumber(rest)
    elseif tag == "owner" then
      local r = decode(rest)
      if type(r) == "table" and type(r.data) == "table" and type(r.data[1]) == "string" then
        snap.owner = r.data[1]
      end
    elseif tag == "prop" then
      local name, json = string.match(rest, "^(%S+)%s(.*)$")
      if name ~= nil then
        local r = decode(json)
        if type(r) == "table" then
          snap.props[name] = r.data
        end
      end
    end
  end
  return snap
end

function M.maxId(entries)
  local m = 0
  for _, e in ipairs(entries or {}) do
    if e.id > m then
      m = e.id
    end
  end
  return m
end

function M.maxStamp(entries)
  local m = 0
  for _, e in ipairs(entries or {}) do
    if (e.stamp or 0) > m then
      m = e.stamp
    end
  end
  return m
end

-- The dunst timestamp of the newest notification the panel showed. `seen`
-- is { boot = boot id, stamp = dunst timestamp }; a mark from another boot
-- (the clock started over) counts as nothing seen.
function M.seenMark(seen, boot)
  if type(seen) == "table" and (boot == nil or seen.boot == boot) then
    return tonumber(seen.stamp) or 0
  end
  return 0
end

-- Whether the panel had not shown this entry yet, given a seenMark.
function M.isUnseen(e, mark)
  return (e.stamp or 0) > (mark or 0)
end

-- Entries that arrived after the newest one the panel showed.
function M.unseen(entries, seen, boot)
  local mark = M.seenMark(seen, boot)
  local n = 0
  for _, e in ipairs(entries or {}) do
    if M.isUnseen(e, mark) then
      n = n + 1
    end
  end
  return n
end

-- Case-insensitive plain-text search over app name, summary and body.
function M.matches(e, query)
  query = string.lower(trim(query))
  if query == "" then
    return true
  end
  for _, field in ipairs({ e.appName, e.summary, e.body }) do
    if string.find(string.lower(field or ""), query, 1, true) ~= nil then
      return true
    end
  end
  return false
end

local function dayStart(t)
  local d = os.date("*t", t)
  d.hour, d.min, d.sec = 0, 0, 0
  return os.time(d)
end

-- "Today", "Yesterday", "Monday" (this week), else "21 December 2026".
function M.dayLabel(t, now)
  if t == nil then
    return "Earlier"
  end
  local today = dayStart(now)
  local day = dayStart(t)
  local days = math.floor((today - day) / 86400 + 0.5)
  if days <= 0 then
    return "Today"
  elseif days == 1 then
    return "Yesterday"
  elseif days < 7 then
    return os.date("%A", t)
  end
  return (string.gsub(os.date("%d %B %Y", t), "^0", ""))
end

function M.timeText(t)
  if t == nil then
    return ""
  end
  return os.date("%H:%M", t)
end

-- "just now", "5 min ago", "3 h ago", else the clock time.
function M.relativeText(t, now)
  if t == nil then
    return ""
  end
  local d = now - t
  if d < 60 then
    return "just now"
  elseif d < 3600 then
    return tostring(math.floor(d / 60)) .. " min ago"
  elseif d < 6 * 3600 then
    return tostring(math.floor(d / 3600)) .. " h ago"
  end
  return M.timeText(t)
end

-- Groups entries (newest first) into { label, entries } by day.
function M.groupByDay(entries, now)
  local groups = {}
  local current = nil
  for _, e in ipairs(entries) do
    local label = M.dayLabel(e.time, now)
    if current == nil or current.label ~= label then
      current = { label = label, entries = {} }
      table.insert(groups, current)
    end
    table.insert(current.entries, e)
  end
  return groups
end

-- Hover tooltip of a notification card: the fields a dunstrc rule can match
-- on, under dunst's own key names (desktop_entry is not in dunst's history),
-- then the exact time (the card shows "5 min ago") and what a click does.
function M.tooltipText(e, open)
  local lines = {}
  local function field(key, value, always)
    if always or (value ~= nil and value ~= "") then
      table.insert(lines, key .. " = " .. tostring(value or ""))
    end
  end
  field("appname", e.appName, true)
  field("msg_urgency", e.urgency or "normal", true)
  field("category", e.category)
  field("stack_tag", e.stackTag)
  field("icon", e.icon)
  if e.time ~= nil then
    local day = tostring(tonumber(os.date("%d", e.time)))
    table.insert(lines, "Received " .. os.date("%A ", e.time) .. day .. os.date(" %B %Y, %H:%M:%S", e.time))
  end
  table.insert(lines, open and "Click to collapse" or "Click to show again, copy or remove")
  return table.concat(lines, "\n")
end

-- Text put on the clipboard by "Copy".
function M.copyText(e)
  local parts = {}
  if e.summary ~= "" then
    table.insert(parts, e.summary)
  end
  if e.body ~= "" then
    table.insert(parts, e.body)
  end
  return table.concat(parts, "\n")
end

return M
