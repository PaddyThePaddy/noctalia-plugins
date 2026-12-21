--!nonstrict
-- Idle Indicator - bar widget.
--
-- Completely hidden while you are active. After the idle timeout it shows a
-- moon (or your own text / glyph) until the next input.
--
-- Idle is detected the way swayidle does it: the compositor's ext-idle-notify
-- protocol, honoring idle inhibitors (a fullscreen video, caffeine...).
-- With "Idle timeout" at 0 the timeout follows swayidle: the shortest
-- "timeout" event of the running swayidle (arguments and config file),
-- re-read every minute.

local swayidle = require("./lib/swayidle.luau")

local DEFAULT_TEXT = "🌙"
local FALLBACK_TIMEOUT = 300 -- swayidle not found / no timeout events
local RESOLVE_INTERVAL_MS = 60 * 1000
local RESOLVE_TIMEOUT_MS = 3000

local watchId = nil
local watchedSeconds = nil
local watchedIgnore = nil
local idle = false
local idleSince = nil
local glyphShown = false
local resolving = false
local lastResolve = nil
local timeoutSource = ""
local lastLogged = nil

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function describeSeconds(s)
  if s >= 3600 and s % 3600 == 0 then
    return tostring(s // 3600) .. " h"
  elseif s >= 60 and s % 60 == 0 then
    return tostring(s // 60) .. " min"
  end
  return tostring(s) .. " s"
end

local function render()
  if not idle then
    barWidget.setVisible(false)
    return
  end

  local glyph = ""
  if cfg("show_glyph", false) == true then
    glyph = cfg("glyph", "moon")
  end
  local text = cfg("text", DEFAULT_TEXT)
  if type(glyph) ~= "string" then
    glyph = ""
  end
  if type(text) ~= "string" then
    text = DEFAULT_TEXT
  end
  if glyph == "" and text == "" then
    text = DEFAULT_TEXT
  end

  if glyph ~= "" then
    barWidget.setGlyph(glyph)
    glyphShown = true
  elseif glyphShown then
    -- "Show glyph" was switched off while running
    pcall(barWidget.setGlyph, "")
    glyphShown = false
  end
  barWidget.setText(text)

  local tip = "Idle"
  if idleSince ~= nil then
    tip = tip .. " since " .. os.date("%H:%M", idleSince)
  end
  if watchedSeconds ~= nil then
    tip = tip .. " (timeout " .. describeSeconds(watchedSeconds) .. ", " .. timeoutSource .. ")"
  end
  barWidget.setTooltip(tip)
  barWidget.setVisible(true)
end

local function onIdle(isIdle)
  idle = isIdle == true
  if idle then
    idleSince = os.time()
  else
    idleSince = nil
  end
  render()
end

-- (Re)creates the idle watch when the timeout or inhibitor mode changes.
local function arm(seconds, source)
  timeoutSource = source
  local ignore = cfg("ignore_inhibitors", false) == true
  if watchId ~= nil and seconds == watchedSeconds and ignore == watchedIgnore then
    return
  end
  if watchId ~= nil then
    noctalia.idle.unwatch(watchId)
    watchId = nil
  end
  idle = false
  idleSince = nil
  render()

  local ok, result = pcall(noctalia.idle.watch, seconds, onIdle, { ignoreInhibitors = ignore })
  if not ok then
    noctalia.log("idle-indicator: cannot watch idle: " .. tostring(result))
    watchedSeconds = nil
    return
  end
  watchId = result
  watchedSeconds = seconds
  watchedIgnore = ignore

  local line = tostring(seconds) .. "|" .. source
  if line ~= lastLogged then
    lastLogged = line
    noctalia.log("idle-indicator: idle after " .. describeSeconds(seconds) .. " (" .. source .. ")")
  end
end

local function applySwayidle(stdout)
  local procs = swayidle.decodeProcs(stdout or "")
  local env = {
    HOME = noctalia.getenv("HOME"),
    XDG_CONFIG_HOME = noctalia.getenv("XDG_CONFIG_HOME"),
  }
  local found = swayidle.collect(procs, env, function(path)
    local info = noctalia.fileInfo(path)
    if info == nil or info.isDir then
      return nil
    end
    return noctalia.readFile(path)
  end)
  local shortest = swayidle.shortest(found.timeouts)
  if shortest == nil then
    local why = found.running and "swayidle has no timeout events" or "swayidle not running"
    arm(FALLBACK_TIMEOUT, why .. ", using default")
    return
  end
  local source = "swayidle"
  if not found.running then
    source = "swayidle config, swayidle not running"
  end
  arm(shortest, source)
end

local function resolve()
  lastResolve = noctalia.nowMs()
  local fixed = tonumber(cfg("timeout", 0)) or 0
  if fixed > 0 then
    arm(math.floor(fixed), "set in widget settings")
    return
  end
  if resolving then
    return
  end
  resolving = true
  local script = noctalia.pluginDir() .. "/scripts/swayidle-procs.sh"
  local started = noctalia.runAsync({ "/bin/sh", script }, function(res)
    resolving = false
    if res.timedOut then
      noctalia.log("idle-indicator: reading swayidle timed out")
      if watchId == nil then
        arm(FALLBACK_TIMEOUT, "swayidle unreadable, using default")
      end
      return
    end
    applySwayidle(res.stdout)
  end, RESOLVE_TIMEOUT_MS)
  if not started then
    resolving = false
    applySwayidle("")
  end
end

function update()
  if lastResolve == nil or noctalia.nowMs() - lastResolve >= RESOLVE_INTERVAL_MS then
    resolve()
  end
end

function onConfigChanged()
  -- arm() re-creates the watch only if the timeout or ignore_inhibitors changed
  resolve()
  render()
end

noctalia.setUpdateInterval(10 * 1000)
barWidget.setVisible(false)
resolve()
