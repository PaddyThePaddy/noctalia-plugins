--!nonstrict
-- Dunst History - background service.
--
-- 1. Follows the notification daemon on the session bus (scripts/watch.sh):
--    every dunst change (history length, pause, a notification closed, the
--    daemon starting or stopping) triggers a re-read.
-- 2. Reads dunst's history and state (scripts/snapshot.sh) and publishes
--    them for the panel and the widget through noctalia.state:
--      "entries"  history entries, newest first (lib/history.luau)
--      "status"   { daemon = "dunst"|"other"|"none"|"unknown", server, paused,
--                   displayed, waiting, unseen, seenMark, error, watch }
-- 3. Runs the panel's and widget's commands ("command" state, or IPC):
--      refresh, seen, pop <id>, remove <id>, clear, pause, resume,
--      toggle-pause, close-all, open-url <url>, use-dunst, debug
--   noctalia msg plugin paddy/dunst-history:service all <command> [payload]

local history = require("./lib/history.luau")

local DEBOUNCE_MS = 150
local POLL_MS = 15 * 1000 -- only while the change feed is down
local DEST = { "org.freedesktop.Notifications", "/org/freedesktop/Notifications" }

local entries = {}
local status = { daemon = "unknown", watch = "starting", unseen = 0 }
local seen = { boot = nil, stamp = 0 } -- newest notification the panel showed
local boot = nil -- current boot id (from the snapshot)
local refreshAt = nil -- nowMs when a refresh is due
local inFlight = false
local againAfter = false -- a change arrived while a refresh was running
local lastRefresh = 0
local lastCommandNonce = nil

local function now()
  return noctalia.nowMs()
end

local function shellQuote(s)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

-- ---------------------------------------------------------------------------
-- Persistence: the newest notification the panel showed (for the unread
-- count), as dunst's timestamp plus the boot it belongs to

local function dataFile()
  local dir = noctalia.pluginDataDir()
  return dir ~= nil and (dir .. "/state.json") or nil
end

local function loadPersisted()
  local path = dataFile()
  local raw = path ~= nil and noctalia.readFile(path) or nil
  local data = raw ~= nil and noctalia.json.decode(raw) or nil
  if type(data) == "table" and data.seenStamp ~= nil then
    seen = { boot = data.seenBoot ~= "" and data.seenBoot or nil, stamp = tonumber(data.seenStamp) or 0 }
  end
end

local function savePersisted()
  local path = dataFile()
  if path ~= nil then
    noctalia.mkdirAll(noctalia.pluginDataDir())
    -- the stamp as a string: µs timestamps outgrow 32-bit JSON integers
    noctalia.writeFile(path, noctalia.json.encode({
      seenBoot = seen.boot or "",
      seenStamp = string.format("%.0f", seen.stamp or 0),
    }))
  end
end

-- ---------------------------------------------------------------------------
-- Publishing

local function publish()
  status.unseen = history.unseen(entries, seen, boot)
  -- lets the panel keep showing what was unread when it opened, after the
  -- "seen" it sends on opening has moved the mark
  status.seenMark = history.seenMark(seen, boot)
  status.count = #entries
  noctalia.state.set("status", status)
  noctalia.state.set("entries", entries)
end

local function scheduleRefresh(delay)
  local due = now() + (delay or DEBOUNCE_MS)
  if refreshAt == nil or due < refreshAt then
    refreshAt = due
  end
end

-- ---------------------------------------------------------------------------
-- Reading dunst

local function applySnapshot(text)
  local snap = history.parseSnapshot(text, noctalia.json.decode)
  local previous = status
  status = {
    watch = previous.watch,
    watchError = previous.watchError,
    switching = previous.switching,
  }
  if snap.server == nil then
    status.daemon = "none"
    entries = {}
  elseif string.lower(snap.server.name) ~= "dunst" then
    status.daemon = "other"
    status.server = snap.server.name
    entries = {}
  else
    boot = snap.boot ~= "" and snap.boot or nil
    status.daemon = "dunst"
    status.server = "dunst " .. snap.server.version
    if snap.history ~= nil then
      entries = history.fromHistory(snap.history, snap.uptime, snap.now or os.time())
    else
      status.error = "could not read dunst's history"
    end
    status.paused = snap.props.paused == true
    status.displayed = tonumber(snap.props.displayedLength) or 0
    status.waiting = tonumber(snap.props.waitingLength) or 0
  end
  publish()
end

local function refresh()
  if inFlight then
    againAfter = true
    return
  end
  local dir = noctalia.pluginDir()
  if dir == nil then
    return
  end
  inFlight = true
  lastRefresh = now()
  local started = noctalia.runAsync({ "/bin/sh", dir .. "/scripts/snapshot.sh" }, function(res)
    inFlight = false
    if res.exitCode == 0 then
      applySnapshot(res.stdout or "")
    else
      status.error = "reading the notification daemon failed"
        .. ((res.stderr ~= nil and res.stderr ~= "") and (": " .. history.trim(res.stderr)) or "")
      publish()
    end
    if againAfter then
      againAfter = false
      scheduleRefresh()
    end
  end, 5000)
  if not started then
    inFlight = false
    scheduleRefresh(1000)
  end
end

-- ---------------------------------------------------------------------------
-- Change feed

local function onWatchLine(line)
  if line == "" then
    return
  end
  if string.find(line, '"type":"watch_', 1, true) ~= nil then
    local record = noctalia.json.decode(line)
    if type(record) == "table" then
      if record.type == "watch_started" then
        status.watch = "listening"
        status.watchError = nil
      elseif record.type == "watch_stopped" then
        status.watch = "reconnecting"
      elseif record.type == "watch_error" then
        status.watch = "error"
        status.watchError = tostring(record.error)
        noctalia.log("dunst-history: " .. status.watchError)
      end
      publish()
    end
  end
  scheduleRefresh()
end

local function startWatch()
  local dir = noctalia.pluginDir()
  if dir == nil then
    status.watch = "error"
    status.watchError = "plugin directory unknown"
    return
  end
  if not noctalia.runStream("exec /bin/sh " .. shellQuote(dir .. "/scripts/watch.sh"), onWatchLine) then
    status.watch = "error"
    status.watchError = "could not start the change feed"
  end
end

-- ---------------------------------------------------------------------------
-- Commands

local function busCall(args, onDone)
  local argv = { "busctl", "--user", "--auto-start=no" }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  local started = noctalia.runAsync(argv, function(res)
    if res.exitCode ~= 0 then
      status.error = history.trim(res.stderr ~= "" and res.stderr or "busctl failed")
      publish()
    end
    if onDone then
      onDone(res)
    end
    scheduleRefresh()
  end, 5000)
  if not started then
    status.error = "could not run busctl"
    publish()
  end
end

local function dunstCall(method, ...)
  local args = { "call", DEST[1], DEST[2], "org.dunstproject.cmd0", method }
  for _, a in ipairs({ ... }) do
    table.insert(args, a)
  end
  busCall(args)
end

local function setPaused(on)
  busCall({ "set-property", DEST[1], DEST[2], "org.dunstproject.cmd0", "paused", "b", on and "true" or "false" })
end

-- Turns Noctalia's own daemon off and starts dunst in its place.
local function useDunst()
  status.error = nil
  status.switching = true
  publish()
  noctalia.runAsync({ "noctalia", "msg", "config-set", "notification.enable_daemon", "false" }, function(r1)
    if r1.exitCode ~= 0 then
      status.switching = nil
      status.error = "could not turn off Noctalia's notification daemon: " .. history.trim(r1.stderr or "")
      publish()
      return
    end
    -- Give Noctalia a moment to release the bus name, then start dunst
    -- (its systemd user unit; plain `dunst` when that is not available).
    noctalia.runAsync({
      "/bin/sh", "-c",
      "sleep 1; systemctl --user start dunst.service 2>/dev/null || (setsid dunst >/dev/null 2>&1 &); sleep 1",
    }, function()
      status.switching = nil
      publish()
      scheduleRefresh(0)
    end, 10000)
  end, 5000)
end

local function runCommand(op, payload)
  local id = tonumber(payload)
  if op == "refresh" then
    scheduleRefresh(0)
  elseif op == "seen" then
    local newest = history.maxStamp(entries)
    local mark = (seen.boot == boot) and seen.stamp or 0
    if newest > mark then
      seen = { boot = boot, stamp = newest }
      savePersisted()
      publish()
    end
  elseif op == "pop" and id ~= nil then
    dunstCall("NotificationPopHistory", "u", tostring(id))
  elseif op == "remove" and id ~= nil then
    dunstCall("NotificationRemoveFromHistory", "u", tostring(id))
  elseif op == "clear" then
    dunstCall("NotificationClearHistory")
  elseif op == "close-all" then
    dunstCall("NotificationCloseAll")
  elseif op == "pause" then
    setPaused(true)
  elseif op == "resume" then
    setPaused(false)
  elseif op == "toggle-pause" then
    setPaused(status.paused ~= true)
  elseif op == "open-url" and type(payload) == "string" and string.match(payload, "^%a[%w+.-]*://") then
    noctalia.runAsync({ "xdg-open", payload }, nil)
  elseif op == "use-dunst" then
    useDunst()
  elseif op == "debug" then
    local stamps = {}
    for i, e in ipairs(entries) do
      if i > 5 then
        break
      end
      table.insert(stamps, tostring(e.id) .. "@" .. string.format("%.0f", e.stamp or 0))
    end
    noctalia.log("dunst-history: daemon=" .. tostring(status.daemon) .. " unseen=" .. tostring(status.unseen)
      .. " seen=" .. tostring(seen.boot) .. "/" .. string.format("%.0f", seen.stamp or 0)
      .. " boot=" .. tostring(boot) .. " entries=" .. table.concat(stamps, ","))
  end
end

local function onCommand(cmd)
  if type(cmd) ~= "table" or cmd.nonce == nil or cmd.nonce == lastCommandNonce then
    return
  end
  lastCommandNonce = cmd.nonce
  runCommand(cmd.op, cmd.payload)
end

function onIpc(event, payload)
  runCommand(event, payload)
end

-- ---------------------------------------------------------------------------
-- Lifecycle

function update()
  local t = now()
  if refreshAt ~= nil and t >= refreshAt then
    refreshAt = nil
    refresh()
  elseif status.watch ~= "listening" and t - lastRefresh >= POLL_MS then
    refresh()
  end
end

loadPersisted()
noctalia.state.watch("command", onCommand)
publish()
startWatch()
scheduleRefresh(0)
noctalia.setUpdateInterval(250)
