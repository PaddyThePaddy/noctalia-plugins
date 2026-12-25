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
--    Each entry also gets `image` (the notification's own image, when one
--    was kept) and `appIcon` (the app's icon from its desktop entry).
-- 3. Keeps notification images (scripts/capture.sh): dunst's history has
--    none for images sent as pixels, and image files are often temporary.
--    Each Notify call is paired with the daemon's reply (the id it gave it)
--    and its image is kept in a private folder under /tmp (converted to a
--    small PNG, or a copy of the file; identical images share one file)
--    until the notification is confirmed gone from dunst's history.
-- 4. Runs the panel's and widget's commands ("command" state, or IPC):
--      refresh, seen, pop <id>, remove <id>, clear, pause, resume,
--      toggle-pause, close-all, open-url <url>, use-dunst, debug
--   noctalia msg plugin paddy/dunst-history:service all <command> [payload]

local history = require("./lib/history.luau")
local capture = require("./lib/capture.luau")
local png = require("./lib/png.luau")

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
local owner = nil -- "<boot>/<daemon's bus name>" from the last snapshot
local images = {} -- tostring(id) -> { file, owner, at, closed }: kept images
local pending = {} -- "<caller>#<serial>" -> { image, at }: Notify calls awaiting their id
local appIcons = {} -- app name -> icon path, or false
local imageSeq = 0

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
-- Kept images
--
-- Everything lives in capture.sh's private folder under /tmp (it announces
-- the folder when it starts; nothing is kept before that):
--   images/index.json   id -> { file, owner, at, closed }
--   images/px-*.png     converted pixels, named by content: shared by
--                       every notification with the same image
--   images/f-*.<ext>    copied files, named by path, size and mtime
--   spool/              Notify lines too long for runStream

local tmpDir = nil -- capture.sh's folder
local onScreen = nil -- displayed + waiting, from the last snapshot

local function imageDir()
  return tmpDir ~= nil and (tmpDir .. "/images") or nil
end

local function spoolDir()
  return tmpDir ~= nil and (tmpDir .. "/spool") or nil
end

local function clearDir(dir, except)
  local names = dir ~= nil and noctalia.listDir(dir) or nil
  for _, name in ipairs(type(names) == "table" and names or {}) do
    if not (except and except[name]) then
      noctalia.removeFile(dir .. "/" .. name)
    end
  end
end

-- Version 1.1.0 kept images in the plugin data folder.
local function removeOldImageFolders()
  local data = noctalia.pluginDataDir()
  if data == nil then
    return
  end
  local found = false
  for _, sub in ipairs({ "images", "spool" }) do
    local dir = data .. "/" .. sub
    if noctalia.fileExists(dir) then
      found = true
      clearDir(dir)
    end
  end
  if found then
    noctalia.runAsync({ "rmdir", "--", data .. "/images", data .. "/spool" }, nil)
  end
end

local function saveImageIndex()
  local dir = imageDir()
  if dir ~= nil then
    noctalia.writeFile(dir .. "/index.json", noctalia.json.encode(images))
  end
end

local function fileUsed(file)
  for _, rec in pairs(images) do
    if rec.file == file then
      return true
    end
  end
  return false
end

-- Reads the index of the folder capture.sh announced, and removes files
-- nothing points at (a crash between writing and indexing).
local function loadImageIndex()
  local dir = imageDir()
  local raw = dir ~= nil and noctalia.readFile(dir .. "/index.json") or nil
  local data = raw ~= nil and noctalia.json.decode(raw) or nil
  images = {}
  if type(data) == "table" then
    for key, rec in pairs(data) do
      if type(rec) == "table" and type(rec.file) == "string" and string.sub(rec.file, 1, #dir + 1) == dir .. "/"
        and noctalia.fileExists(rec.file) then
        images[tostring(key)] = rec
      end
    end
  end
  local used = { ["index.json"] = true }
  for _, rec in pairs(images) do
    used[string.match(rec.file, "[^/]+$")] = true
  end
  clearDir(dir, used)
end

-- Forgets the image of an id; the file goes once no other id shares it.
local function dropImage(key)
  local rec = images[key]
  if rec ~= nil then
    images[key] = nil
    if not fileUsed(rec.file) then
      noctalia.removeFile(rec.file)
    end
  end
end

local function appIcon(name)
  if name == nil or name == "" then
    return nil
  end
  local cached = appIcons[name]
  if cached == nil then
    cached = noctalia.appIconPath(name) or noctalia.appIconPath(string.lower(name)) or false
    appIcons[name] = cached
  end
  return cached or nil
end

-- Adds `image` and `appIcon` to the entries: the kept image of this id
-- from this dunst, else the history's icon_path while that file exists.
local function decorate()
  for _, e in ipairs(entries) do
    local rec = images[tostring(e.id)]
    if rec ~= nil and rec.owner == owner then
      e.image = rec.file
    elseif e.icon ~= "" and noctalia.fileExists(e.icon) then
      e.image = e.icon
    else
      e.image = nil
    end
    e.appIcon = appIcon(e.appName)
  end
end

-- Drops the images whose notification is confirmed gone (lib/capture.luau).
local function pruneImages()
  if owner == nil or next(images) == nil then
    return
  end
  local listed = {}
  for _, e in ipairs(entries) do
    listed[e.id] = true
  end
  local drop = capture.stale(images, { owner = owner, listed = listed, onScreen = onScreen, now = os.time() })
  for _, key in ipairs(drop) do
    dropImage(key)
  end
  -- remember which ones the history has shown: once one leaves it, it was
  -- removed (or shown again, which markReopened clears)
  local changed = #drop > 0
  for key, rec in pairs(images) do
    if listed[tonumber(key)] and not rec.listed and rec.owner == owner then
      rec.listed = true
      changed = true
    end
  end
  if changed then
    saveImageIndex()
  end
end

local publish
local recheckAt = nil -- nowMs of a refresh after a close's grace period

-- dunst closed a notification: its image goes once the history shows it
-- did not keep it (a refresh after the grace period checks).
local function markClosed(id)
  local rec = images[tostring(id)]
  if rec ~= nil and rec.closed == nil then
    rec.closed = os.time()
    saveImageIndex()
    -- the change feed refreshes at once; this one is for after the grace
    recheckAt = now() + (capture.CLOSED_GRACE_S + 1) * 1000
  end
end

-- "Show again": the notification leaves the history while it is on screen.
local function markReopened(id)
  local rec = images[tostring(id)]
  if rec ~= nil then
    rec.closed = nil
    rec.listed = nil
    rec.at = os.time()
    saveImageIndex()
  end
end

-- Images being converted, oldest first: { key, token, job, done }.
local jobs = {}
local current = {} -- key -> token of the newest capture of that id
local JOB_SLICE_S = 0.006 -- per update(); Noctalia stops a callback at ~20 ms
local IDLE_INTERVAL_MS, BUSY_INTERVAL_MS = 250, 30

local function setBusy(busy)
  noctalia.setUpdateInterval(busy and BUSY_INTERVAL_MS or IDLE_INTERVAL_MS)
end

-- A Notify call got its id: keep its image (or forget an older one of the
-- same id, which this notification replaces).
local function keepImage(id, busName, image)
  local key = tostring(id)
  local recOwner = tostring(boot or "") .. "/" .. tostring(busName or "")
  imageSeq += 1
  local token = imageSeq
  current[key] = token
  dropImage(key)
  local dir = imageDir()
  if image == nil or dir == nil then
    saveImageIndex()
    return
  end
  local function done(file)
    if current[key] ~= token then
      -- replaced meanwhile by a newer notification with this id
      if not fileUsed(file) then
        noctalia.removeFile(file)
      end
      return
    end
    current[key] = nil
    images[key] = { file = file, owner = recOwner, at = os.time() }
    saveImageIndex()
    decorate()
    publish()
  end
  if image.kind == "data" then
    local job, err = png.newJob(image.data, image.text, noctalia.json.decode)
    if job == nil then
      noctalia.log("dunst-history: notification " .. key .. ": image not kept (" .. tostring(err) .. ")")
      saveImageIndex()
      return
    end
    table.insert(jobs, { key = key, token = token, job = job, done = done })
    setBusy(true)
  else
    -- copied now: the sender may delete it when the notification closes.
    -- The same file (path, size, mtime) is copied once.
    local file = dir .. "/" .. capture.fileStem(png.crc32, image.path, noctalia.fileInfo(image.path))
      .. "." .. capture.extension(image.path)
    if noctalia.fileExists(file) then
      done(file)
      return
    end
    noctalia.runAsync({ "cp", "--", image.path, file }, function(res)
      if res.exitCode == 0 then
        done(file)
      end
    end, 5000)
  end
end

-- Converts images for about JOB_SLICE_S, then leaves the rest for the next
-- update().
local function runJobs()
  local stop = os.clock() + JOB_SLICE_S
  while #jobs > 0 and os.clock() < stop do
    local j = jobs[1]
    if current[j.key] ~= j.token then
      table.remove(jobs, 1) -- replaced: not worth finishing
    else
      local result, err = j.job:step(math.max(0.001, stop - os.clock()))
      if result ~= nil then
        table.remove(jobs, 1)
        local dir = imageDir()
        if result == false or dir == nil then
          current[j.key] = nil
          noctalia.log("dunst-history: notification " .. j.key .. ": image not kept (" .. tostring(err) .. ")")
        else
          -- named by content: an identical image is already on disk
          local file = dir .. "/px-" .. j.job.contentId .. ".png"
          local ok, werr = true, nil
          if not noctalia.fileExists(file) then
            ok, werr = noctalia.writeFile(file, result)
          end
          if ok then
            j.done(file)
          else
            noctalia.log("dunst-history: could not write " .. file .. ": " .. tostring(werr))
          end
        end
      end
    end
  end
  if #jobs == 0 then
    setBusy(false)
  end
end

local function onCaptureRecord(line)
  if not capture.wanted(line) then
    return
  end
  local stripped, texts = capture.stripBytes(line)
  local rec = capture.parseRecord(noctalia.json.decode(stripped))
  if rec == nil then
    return
  end
  if rec.kind == "call" then
    local image = rec.image
    if image ~= nil and image.kind == "data" then
      local ref = capture.bytesRef(image.data[7])
      image.text = ref ~= nil and texts[ref] or nil
    end
    pending[rec.key] = { image = image, at = now() }
  else
    local call = pending[rec.key]
    if call ~= nil then
      pending[rec.key] = nil
      keepImage(rec.id, rec.owner, call.image)
    end
  end
end

-- The folder capture.sh created (it checks that this user owns it).
local function useTmpDir(dir)
  if type(dir) ~= "string" or string.sub(dir, 1, 1) ~= "/" or dir == tmpDir then
    return
  end
  tmpDir = dir
  clearDir(spoolDir())
  loadImageIndex()
  decorate()
  publish()
end

local function onCaptureLine(line)
  if line == "" then
    return
  end
  -- capture.sh's own lines (busctl's start with {"type":"method_)
  if #line < 1024 and string.sub(line, 1, 17) == '{"type":"capture_' then
    local record = noctalia.json.decode(line)
    if type(record) == "table" then
      if record.type == "capture_file" then
        -- only files capture.sh wrote into the spool folder
        local dir = spoolDir()
        local path = tostring(record.path or "")
        if dir ~= nil and string.sub(path, 1, #dir + 1) == dir .. "/" and not string.find(path, "/../", 1, true) then
          local content = noctalia.readFile(path)
          noctalia.removeFile(path)
          if content ~= nil then
            -- trailing newline, without a pattern: gsub would scan the
            -- whole (megabyte) line and cost most of the callback's budget
            local last = #content
            while last > 0 and string.byte(content, last) == 10 do
              last = last - 1
            end
            onCaptureRecord(string.sub(content, 1, last))
          end
        end
      elseif record.type == "capture_started" then
        status.capture = "listening"
        useTmpDir(record.dir)
      elseif record.type == "capture_stopped" then
        status.capture = "reconnecting"
      elseif record.type == "capture_error" then
        status.capture = "error"
        noctalia.log("dunst-history: " .. tostring(record.error))
      end
    end
    return
  end
  onCaptureRecord(line)
end

local function startCapture()
  local dir = noctalia.pluginDir()
  if dir == nil or not noctalia.runStream("exec /bin/sh " .. shellQuote(dir .. "/scripts/capture.sh"), onCaptureLine) then
    status.capture = "error"
  end
end

local function expirePending()
  local t = now()
  for key, call in pairs(pending) do
    if t - call.at > capture.PENDING_MS then
      pending[key] = nil
    end
  end
end

-- ---------------------------------------------------------------------------
-- Publishing

function publish()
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
    capture = previous.capture,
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
    owner = snap.owner ~= nil and (tostring(boot or "") .. "/" .. snap.owner) or nil
    status.daemon = "dunst"
    status.server = "dunst " .. snap.server.version
    status.paused = snap.props.paused == true
    status.displayed = tonumber(snap.props.displayedLength) or 0
    status.waiting = tonumber(snap.props.waitingLength) or 0
    -- unknown (nil) unless both were read: then nothing proves "gone"
    local shown, waiting = tonumber(snap.props.displayedLength), tonumber(snap.props.waitingLength)
    onScreen = (shown ~= nil and waiting ~= nil) and (shown + waiting) or nil
    if snap.history ~= nil then
      entries = history.fromHistory(snap.history, snap.uptime, snap.now or os.time())
      pruneImages()
      decorate()
    else
      onScreen = nil
      status.error = "could not read dunst's history"
    end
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
  else
    local closed = capture.closedId(line)
    if closed ~= nil then
      markClosed(closed)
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
    markReopened(id)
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
  expirePending()
  if #jobs > 0 then
    runJobs()
  end
  if recheckAt ~= nil and t >= recheckAt then
    recheckAt = nil
    scheduleRefresh(0)
  end
  if refreshAt ~= nil and t >= refreshAt then
    refreshAt = nil
    refresh()
  elseif status.watch ~= "listening" and t - lastRefresh >= POLL_MS then
    refresh()
  end
end

loadPersisted()
removeOldImageFolders()
noctalia.state.watch("command", onCommand)
publish()
startWatch()
startCapture()
scheduleRefresh(0)
noctalia.setUpdateInterval(IDLE_INTERVAL_MS)
