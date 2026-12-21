--!nonstrict
-- Idle Indicator - swayidle timeout discovery (pure logic, no host calls).
--
-- Written in the syntax shared by Luau and Lua 5.4 so tests can run it with a
-- stock interpreter.
--
-- swayidle takes events from its command line and from its config file (both,
-- not either): -C <path>, else $XDG_CONFIG_HOME/swayidle/config (with
-- XDG_CONFIG_HOME defaulting to ~/.config), else ~/.swayidle/config.
-- Each "timeout <seconds> <command> [resume <command>]" event runs after that
-- many seconds without input; the shortest one is when swayidle first acts.

local M = {}

-- Events and how many arguments follow the keyword.
local EVENT_ARGS = {
  ["before-sleep"] = 1,
  ["after-resume"] = 1,
  ["lock"] = 1,
  ["unlock"] = 1,
  ["idlehint"] = 1,
}

-- Shell-like word splitting, as swayidle does for config lines:
-- whitespace separates words, '...' and "..." group, backslash escapes.
function M.splitArgs(line)
  local words = {}
  local cur = {}
  local inWord = false
  local quote = nil
  local i = 1
  local n = #line
  while i <= n do
    local c = string.sub(line, i, i)
    if quote ~= nil then
      if c == quote then
        quote = nil
      elseif c == "\\" and quote == '"' and i < n then
        i = i + 1
        table.insert(cur, string.sub(line, i, i))
      else
        table.insert(cur, c)
      end
    elseif c == "'" or c == '"' then
      quote = c
      inWord = true
    elseif c == "\\" and i < n then
      i = i + 1
      table.insert(cur, string.sub(line, i, i))
      inWord = true
    elseif c == " " or c == "\t" or c == "\r" or c == "\n" then
      if inWord then
        table.insert(words, table.concat(cur))
        cur = {}
        inWord = false
      end
    else
      table.insert(cur, c)
      inWord = true
    end
    i = i + 1
  end
  if inWord then
    table.insert(words, table.concat(cur))
  end
  return words
end

local function positiveInt(s)
  if type(s) ~= "string" or not string.match(s, "^%d+$") then
    return nil
  end
  local v = tonumber(s)
  if v == nil or v <= 0 then
    return nil
  end
  return v
end

-- Timeouts from a list of event words (command line or one config line).
-- Stops at the first word that is not an event, like swayidle's parser.
function M.eventTimeouts(words, out)
  out = out or {}
  local i = 1
  while i <= #words do
    local w = words[i]
    if w == "timeout" then
      local secs = positiveInt(words[i + 1])
      if secs ~= nil then
        table.insert(out, secs)
      end
      i = i + 3
      if words[i] == "resume" then
        i = i + 2
      end
    elseif EVENT_ARGS[w] ~= nil then
      i = i + 1 + EVENT_ARGS[w]
    else
      break
    end
  end
  return out
end

-- Timeouts from a config file's text.
function M.configTimeouts(text)
  local out = {}
  for line in string.gmatch((text or "") .. "\n", "([^\n]*)\n") do
    local s = string.match(line, "^%s*(.-)%s*$")
    if s ~= "" and string.sub(s, 1, 1) ~= "#" then
      M.eventTimeouts(M.splitArgs(s), out)
    end
  end
  return out
end

-- A swayidle argv (argv[1] is the program) -> { configPath, events }.
-- getopt("C:hdwS:") with GNU argument permutation.
function M.parseArgv(argv)
  local configPath = nil
  local events = {}
  local optionsDone = false
  local i = 2
  while i <= #argv do
    local a = argv[i]
    if not optionsDone and a == "--" then
      optionsDone = true
    elseif not optionsDone and string.sub(a, 1, 1) == "-" and #a > 1 then
      local j = 2
      while j <= #a do
        local o = string.sub(a, j, j)
        if o == "C" or o == "S" then
          local value = string.sub(a, j + 1)
          if value == "" then
            i = i + 1
            value = argv[i]
          end
          if o == "C" then
            configPath = value
          end
          break
        end
        j = j + 1
      end
    else
      table.insert(events, a)
    end
    i = i + 1
  end
  return { configPath = configPath, events = events }
end

-- Output of scripts/swayidle-procs.sh -> list of
-- { pid, cwd, env = {HOME, XDG_CONFIG_HOME}, argv = {...} }.
-- Arguments come with backslashes and newlines escaped (\\ and \n).
local function unescape(s)
  return (string.gsub(s, "\\(.)", function(c)
    if c == "n" then
      return "\n"
    end
    return c
  end))
end

function M.decodeProcs(text)
  local procs = {}
  local cur = nil
  for line in string.gmatch((text or "") .. "\n", "([^\n]*)\n") do
    local kind, rest = string.match(line, "^(%a+) (.*)$")
    if kind == "pid" then
      cur = { pid = rest, cwd = nil, env = {}, argv = {} }
      table.insert(procs, cur)
    elseif cur ~= nil and kind == "arg" then
      table.insert(cur.argv, unescape(rest))
    elseif cur ~= nil and kind == "cwd" and rest ~= "" then
      cur.cwd = rest
    elseif cur ~= nil and kind == "env" then
      local k, v = string.match(rest, "^([%w_]+)=(.*)$")
      if k ~= nil and v ~= "" then
        cur.env[k] = v
      end
    end
  end
  return procs
end

-- Config files swayidle would try, in order.
function M.configCandidates(configPath, env, cwd)
  if configPath ~= nil and configPath ~= "" then
    if string.sub(configPath, 1, 1) ~= "/" and cwd ~= nil then
      configPath = cwd .. "/" .. configPath
    end
    return { configPath }
  end
  local home = env.HOME
  local xdg = env.XDG_CONFIG_HOME
  if (xdg == nil or xdg == "") and home ~= nil then
    xdg = home .. "/.config"
  end
  local list = {}
  if xdg ~= nil and xdg ~= "" then
    table.insert(list, xdg .. "/swayidle/config")
  end
  if home ~= nil and home ~= "" then
    table.insert(list, home .. "/.swayidle/config")
  end
  return list
end

-- All timeouts that swayidle uses.
--   procs:    from decodeProcs (empty: swayidle is not running; the default
--             config is read with fallbackEnv so a restart is anticipated)
--   readFile: function(path) -> text | nil
-- Returns { timeouts = {...}, sources = {...}, running = bool }.
function M.collect(procs, fallbackEnv, readFile)
  local timeouts = {}
  local sources = {}
  local seenConfig = {}

  local function readConfig(candidates)
    for _, path in ipairs(candidates) do
      if seenConfig[path] then
        return
      end
      local text = readFile(path)
      if text ~= nil then
        seenConfig[path] = true
        local found = M.configTimeouts(text)
        for _, t in ipairs(found) do
          table.insert(timeouts, t)
        end
        table.insert(sources, path)
        return
      end
    end
  end

  for _, p in ipairs(procs) do
    local parsed = M.parseArgv(p.argv)
    local fromArgs = M.eventTimeouts(parsed.events)
    for _, t in ipairs(fromArgs) do
      table.insert(timeouts, t)
    end
    if #fromArgs > 0 then
      table.insert(sources, "swayidle arguments (pid " .. tostring(p.pid) .. ")")
    end
    local env = {
      HOME = p.env.HOME or fallbackEnv.HOME,
      XDG_CONFIG_HOME = p.env.XDG_CONFIG_HOME,
    }
    if p.env.HOME == nil then
      env.XDG_CONFIG_HOME = env.XDG_CONFIG_HOME or fallbackEnv.XDG_CONFIG_HOME
    end
    readConfig(M.configCandidates(parsed.configPath, env, p.cwd))
  end

  if #procs == 0 then
    readConfig(M.configCandidates(nil, fallbackEnv, nil))
  end

  return { timeouts = timeouts, sources = sources, running = #procs > 0 }
end

function M.shortest(timeouts)
  local best = nil
  for _, t in ipairs(timeouts) do
    if best == nil or t < best then
      best = t
    end
  end
  return best
end

return M
