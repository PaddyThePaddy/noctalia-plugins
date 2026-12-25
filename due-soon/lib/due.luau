-- Due Soon - pure logic: todo.txt parsing, calendar filtering, urgency order.
--
-- Written in the syntax shared by Luau and Lua 5.4 so tests/run.lua can test
-- it with a stock interpreter. Times are local wall-clock: dates use os.time /
-- os.date, calendar events carry startMs / endMs like noctalia.nowMs().

local M = {}

local DAY = 86400

-- Day number of a calendar date, stable across DST (noon of that day).
function M.dayIndex(y, m, d)
  return os.time({ year = y, month = m, day = d, hour = 12 }) // DAY
end

function M.dayOfSec(sec)
  local t = os.date("*t", sec)
  return M.dayIndex(t.year, t.month, t.day)
end

-- "2026-12-25" parts -> y, m, d when it is a real date (no 2026-02-30).
local function validDate(ys, ms, ds)
  local y, m, d = tonumber(ys), tonumber(ms), tonumber(ds)
  if y == nil or m == nil or d == nil or m < 1 or m > 12 or d < 1 or d > 31 then
    return nil
  end
  local t = os.date("*t", os.time({ year = y, month = m, day = d, hour = 12 }))
  if t.year ~= y or t.month ~= m or t.day ~= d then
    return nil
  end
  return y, m, d
end

-- ---------------------------------------------------------------------------
-- todo.txt

-- One todo.txt line -> task table, or nil for blank / completed / no due date.
-- Accepts the standard `due:2026-12-25` and the spaced `due: 2026-12-25`,
-- anywhere in the line, case-insensitive. Fields:
--   text (description without priority, creation date and the due tag),
--   priority ("A".."Z" or nil), y, m, d, due ("YYYY-MM-DD"), line (1-based).
function M.parseTask(raw, lineNo)
  local line = (raw or ""):gsub("\r$", "")
  if line:match("^%s*$") or line:match("^x ") or line == "x" then
    return nil
  end

  -- " " prefix so a tag at the very start still follows whitespace
  local padded = " " .. line
  local s, e, ys, ms, ds = padded:lower():find("%sdue:%s*(%d%d%d%d)%-(%d%d)%-(%d%d)")
  if s == nil then
    return nil
  end
  -- the date must end there (not due:2026-12-255)
  if padded:sub(e + 1, e + 1):match("[%w%-]") then
    return nil
  end
  local y, m, d = validDate(ys, ms, ds)
  if y == nil then
    return nil
  end

  local rest = padded:sub(1, s) .. padded:sub(e + 1)
  rest = rest:gsub("^%s+", "")
  local priority = rest:match("^%(([A-Z])%)%s")
  if priority then
    rest = rest:gsub("^%([A-Z]%)%s+", "")
  end
  -- creation date (todo.txt: right after the priority)
  rest = rest:gsub("^%d%d%d%d%-%d%d%-%d%d%s+", "")
  local text = rest:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if text == "" then
    text = "(untitled task)"
  end

  return {
    kind = "task",
    text = text,
    priority = priority,
    y = y,
    m = m,
    d = d,
    due = string.format("%04d-%02d-%02d", y, m, d),
    line = lineNo,
  }
end

-- Whole file -> array of unfinished tasks with a due date, in file order.
function M.parseTodo(content)
  local tasks = {}
  local n = 0
  for raw in ((content or "") .. "\n"):gmatch("([^\n]*)\n") do
    n = n + 1
    local task = M.parseTask(raw, n)
    if task then
      table.insert(tasks, task)
    end
  end
  return tasks
end

-- ---------------------------------------------------------------------------
-- Selection

-- Items to show at nowSec with a window of `days` days ahead (0 = today
-- only): every overdue task, tasks due up to today + days, and calendar
-- events that are running now or start before the end of today + days.
-- Sorted most urgent first. Each item:
--   kind ("task" | "event"), title, sortMs, dayDelta (due/start day - today),
--   overdue, ongoing, and the original task / event in `source`.
function M.collect(tasks, events, nowSec, days)
  days = math.max(0, math.floor(tonumber(days) or 0))
  local today = M.dayOfSec(nowSec)
  local nowMs = nowSec * 1000
  local items = {}

  for _, task in ipairs(tasks or {}) do
    local delta = M.dayIndex(task.y, task.m, task.d) - today
    if delta <= days then
      table.insert(items, {
        kind = "task",
        title = task.text,
        sortMs = os.time({ year = task.y, month = task.m, day = task.d, hour = 0 }) * 1000,
        dayDelta = delta,
        overdue = delta < 0,
        ongoing = false,
        priority = task.priority,
        source = task,
      })
    end
  end

  for _, ev in ipairs(events or {}) do
    local startMs = tonumber(ev.startMs)
    local endMs = tonumber(ev.endMs) or startMs
    if startMs ~= nil then
      if endMs < startMs then
        endMs = startMs
      end
      local delta = M.dayOfSec(startMs // 1000) - today
      local ended = endMs <= nowMs and not (endMs == startMs and delta == 0)
      if not ended and delta <= days then
        local title = ev.title
        if type(title) ~= "string" or title == "" then
          title = "(untitled event)"
        end
        table.insert(items, {
          kind = "event",
          title = title,
          sortMs = startMs,
          dayDelta = delta,
          overdue = false,
          ongoing = startMs <= nowMs and nowMs < endMs,
          allDay = ev.allDay == true,
          source = ev,
        })
      end
    end
  end

  table.sort(items, function(a, b)
    if a.sortMs ~= b.sortMs then
      return a.sortMs < b.sortMs
    end
    -- same moment: tasks before events, then by priority, then by title
    if a.kind ~= b.kind then
      return a.kind == "task"
    end
    local pa, pb = a.priority or "~", b.priority or "~"
    if pa ~= pb then
      return pa < pb
    end
    return a.title < b.title
  end)
  return items
end

-- ---------------------------------------------------------------------------
-- Text

local function clock(ms)
  return os.date("%H:%M", ms // 1000)
end

-- Short "when" for the bar and the panel's right column.
function M.whenText(item, nowSec)
  local delta = item.dayDelta
  if item.kind == "event" then
    if item.ongoing then
      if item.allDay then
        return "today"
      end
      return "now"
    end
    if delta == 0 then
      if item.allDay then
        return "today"
      end
      local mins = (item.sortMs - nowSec * 1000) // 60000
      if mins < 60 then
        return "in " .. tostring(math.max(1, mins)) .. "m"
      end
      return clock(item.sortMs)
    end
  end
  if delta < -1 then
    return tostring(-delta) .. "d overdue"
  elseif delta == -1 then
    return "1d overdue"
  elseif delta == 0 then
    return "today"
  elseif delta == 1 then
    return "tomorrow"
  end
  return "in " .. tostring(delta) .. "d"
end

-- Secondary line for the panel: the date / time range and details.
function M.detailText(item)
  local parts = {}
  if item.kind == "task" then
    local t = item.source
    table.insert(parts, "due " .. os.date("%a %d %b %Y", os.time({ year = t.y, month = t.m, day = t.d, hour = 12 })))
    if item.priority then
      table.insert(parts, "priority " .. item.priority)
    end
  else
    local ev = item.source
    local startSec = item.sortMs // 1000
    if item.allDay then
      table.insert(parts, os.date("%a %d %b", startSec) .. " · all day")
    else
      local range = os.date("%a %d %b %H:%M", startSec)
      local endMs = tonumber(ev.endMs)
      if endMs ~= nil and endMs > item.sortMs then
        if M.dayOfSec(endMs // 1000) == M.dayOfSec(startSec) then
          range = range .. "–" .. clock(endMs)
        else
          range = range .. " – " .. os.date("%a %d %b %H:%M", endMs // 1000)
        end
      end
      table.insert(parts, range)
    end
    if type(ev.calendarName) == "string" and ev.calendarName ~= "" then
      table.insert(parts, ev.calendarName)
    end
    if type(ev.location) == "string" and ev.location ~= "" then
      table.insert(parts, ev.location)
    end
  end
  return table.concat(parts, " · ")
end

-- Cuts to at most `max` characters (UTF-8 aware), adding "…".
function M.truncate(s, max)
  max = math.floor(tonumber(max) or 0)
  if max <= 0 then
    return s
  end
  local count = 0
  local cut = nil
  for pos in s:gmatch("()[^\128-\191][\128-\191]*") do
    count = count + 1
    if count == max then
      cut = pos
    end
  end
  if count <= max then
    return s
  end
  return s:sub(1, cut - 1) .. "…"
end

-- Panel section for an item: "Overdue", "Today", "Tomorrow", or
-- the day ("Mon 28 Dec").
function M.sectionLabel(item)
  if item.overdue then
    return "Overdue"
  end
  local delta = item.dayDelta
  if delta <= 0 then
    return "Today"
  elseif delta == 1 then
    return "Tomorrow"
  end
  return os.date("%a %d %b", item.sortMs // 1000)
end

-- ---------------------------------------------------------------------------
-- Loading (host = noctalia, or a mock in tests)

-- Returns a loader whose :items(nowSec) reads the configured todo.txt (again
-- only when its size / mtime change) and the calendar, and returns
-- items, status. status: { todoPath, todoError, tasks, calendar
-- ("off" | "waiting" | "ok"), events }.
function M.newLoader(host)
  local loader = { cacheKey = nil, tasks = {}, todoError = nil }

  local function cfg(key, fallback)
    local v = host.getConfig(key)
    if v == nil then
      return fallback
    end
    return v
  end

  function loader:readTodo()
    local path = cfg("todo_path", "")
    if type(path) ~= "string" or path:match("^%s*$") then
      self.cacheKey, self.tasks, self.todoError = nil, {}, nil
      return nil
    end
    path = host.expandPath(path)
    local info = host.fileInfo(path)
    if info == nil then
      self.cacheKey, self.tasks = nil, {}
      self.todoError = "not found: " .. path
      return path
    end
    if info.isDir then
      self.cacheKey, self.tasks = nil, {}
      self.todoError = "is a folder: " .. path
      return path
    end
    local key = path .. "|" .. tostring(info.size) .. "|" .. tostring(info.mtime)
    if key ~= self.cacheKey then
      local content, err = host.readFile(path)
      if content == nil then
        self.cacheKey, self.tasks = nil, {}
        self.todoError = "cannot read " .. path .. ": " .. tostring(err)
        return path
      end
      self.cacheKey = key
      self.tasks = M.parseTodo(content)
      self.todoError = nil
    end
    return path
  end

  function loader:items(nowSec)
    local path = self:readTodo()
    local events = {}
    local calendar = "off"
    if cfg("include_calendar", true) == true then
      local ok, list = pcall(host.calendarEvents)
      if ok and type(list) == "table" then
        events = list
        calendar = "ok"
      else
        calendar = "waiting"
      end
    end
    local items = M.collect(self.tasks, events, nowSec, cfg("days_before", 3))
    return items, {
      todoPath = path,
      todoError = self.todoError,
      tasks = #self.tasks,
      calendar = calendar,
      events = #events,
    }
  end

  return loader
end

return M
