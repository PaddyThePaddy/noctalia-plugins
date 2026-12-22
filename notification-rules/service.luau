--!nonstrict
-- Notification Rules - background service.
--
-- 1. Streams Notify calls from the session bus (scripts/monitor.sh, busctl).
-- 2. Evaluates the rules for every notification; plays custom sounds right
--    away and runs scripts once Noctalia's reply carries the notification id.
-- 3. Keeps Noctalia's native notification filters (toast / history / sound /
--    DND / duration overrides) in sync with the rules.
-- 4. Publishes status and recent matches for the panel, widget and shortcut
--    through noctalia.state.

local rules = require("./lib/rules.luau")
local notification = require("./lib/notification.luau")
local native = require("./lib/native.luau")
local script = require("./lib/script.luau")
local editor = require("./lib/editor.luau")

local PLUGIN_ID = "paddy/notification-rules"
local PANEL_ID = PLUGIN_ID .. ":inspector"
local ID_WAIT_MS = 1500 -- how long scripts wait for the notification id
local FILE_POLL_MS = 3000 -- rules file change detection
local NATIVE_RESYNC_MS = 10 * 60 * 1000 -- pick up filters the user added
local DND_CACHE_MS = 1000

-- ---------------------------------------------------------------------------
-- State

local ruleList = {}
local fileErrors = {}
local rulesFilePath = ""
local rulesFileMtime = nil
local nativePlan = { filters = {}, perRule = {} }
local nativeStatus = { state = "idle", message = "" }
local nativeGeneration = 0
local monitorStatus = { state = "starting", message = "", restarts = 0 }
local paused = false
local history = {}
local seq = 0
local pending = {} -- "sender:cookie" -> { entry, n, plan, deadline }
local sounds = {} -- resolved path -> { state, name, error, playWhenReady }
local soundQueue = {} -- paths waiting for a free load slot
local soundCounter = 0
local resolvedSounds = {} -- rule sound value -> { path } | { error }
local dndCache = { value = nil, at = 0 }
local lastFilePoll = 0
local lastNativeSync = 0
local lastCommandNonce = nil
local editorList = {} -- rules made in the panel's editor (lib/editor.luau entries)
local editorErrors = {}
local editorSaveNonce = nil -- the last panel save applied
local shadowed = {} -- names of Settings / file rules replaced by an editor rule
local openEditorSeen = false -- last value of the "Open rule editor" switch

local function cfg(key, fallback)
  local v = noctalia.getConfig(key)
  if v == nil then
    return fallback
  end
  return v
end

local function trim(s)
  return (string.gsub(s or "", "^%s*(.-)%s*$", "%1"))
end

local function clip(s, max)
  s = tostring(s or "")
  if #s > max then
    -- don't cut a UTF-8 sequence in half
    local cut = max
    while cut > 0 and string.byte(s, cut + 1) ~= nil and bit32.band(string.byte(s, cut + 1), 0xC0) == 0x80 do
      cut -= 1
    end
    return string.sub(s, 1, cut) .. "…"
  end
  return s
end

local function now()
  return noctalia.nowMs()
end

-- ---------------------------------------------------------------------------
-- Paths

local function envOr(name, fallback)
  local v = noctalia.getenv(name)
  if v == nil or v == "" then
    return fallback
  end
  return v
end

-- Mirrors Noctalia's own lookup: $NOCTALIA_CONFIG_HOME, else $XDG_CONFIG_HOME,
-- else ~/.config - each followed by /noctalia (same for the state dir).
local function configDir()
  local base = envOr("NOCTALIA_CONFIG_HOME", envOr("XDG_CONFIG_HOME", "~/.config"))
  return noctalia.expandPath(base) .. "/noctalia"
end

local function stateSettingsFile()
  local base = envOr("NOCTALIA_STATE_HOME", envOr("XDG_STATE_HOME", "~/.local/state"))
  return noctalia.expandPath(base) .. "/noctalia/settings.toml"
end

local function nativeFilePath()
  return configDir() .. "/" .. native.FILE_NAME
end

local function isFile(path)
  local info = noctalia.fileInfo(path)
  return info ~= nil and not info.isDir
end

local function basename(path)
  return string.match(path, "([^/]+)$") or path
end

-- ---------------------------------------------------------------------------
-- Publishing state for the other entries

local function ruleView(rule, index)
  local map = nativePlan.perRule[rule.name]
  local criteria = {}
  for _, c in ipairs(rule.criteria) do
    table.insert(criteria, c.field .. "=" .. c.raw)
  end
  local actions = {}
  if rule.sound ~= nil then
    local r = resolvedSounds[rule.sound]
    local s = "sound=" .. rule.sound
    if r ~= nil and r.error ~= nil then
      s ..= " (" .. r.error .. ")"
    end
    table.insert(actions, s)
  end
  for _, cmd in ipairs(rule.scripts) do
    table.insert(actions, "script=" .. cmd)
  end
  for _, key in ipairs({ "show_toast", "save_history", "play_sound", "bypass_dnd", "allow_permanent" }) do
    if rule.native[key] ~= nil then
      table.insert(actions, key .. "=" .. tostring(rule.native[key]))
    end
  end
  if rule.native.override_duration ~= nil then
    table.insert(actions, "override_duration=" .. tostring(rule.native.override_duration))
  end
  if rule.stop then
    table.insert(actions, "stop")
  end
  local soundError = nil
  if rule.sound ~= nil and resolvedSounds[rule.sound] ~= nil then
    soundError = resolvedSounds[rule.sound].error
  end
  return {
    index = index,
    name = rule.name,
    origin = rule.origin,
    valid = rule.valid,
    enabled = rule.enabled,
    errors = rule.errors,
    warnings = rule.warnings,
    criteria = table.concat(criteria, "; "),
    actions = table.concat(actions, "; "),
    nativeStatus = map ~= nil and map.status or "none",
    nativeReasons = map ~= nil and map.reasons or {},
    nativeFilter = map ~= nil and map.filterName or nil,
    nativeWanted = map ~= nil and next(map.props) ~= nil,
    soundError = soundError,
    matches = 0,
    -- what the rule was written as, so the panel can open it in the editor
    pairs = rule.origin ~= "editor" and rule.pairs or nil,
    spec = rule.origin ~= "editor" and rule.spec or nil,
  }
end

local function publishStatus()
  local views = {}
  local counts = {}
  for _, e in ipairs(history) do
    for _, name in ipairs(e.matched) do
      counts[name] = (counts[name] or 0) + 1
    end
  end
  local invalid = 0
  for i, rule in ipairs(ruleList) do
    local v = ruleView(rule, i)
    v.matches = counts[rule.name] or 0
    if not rule.valid then
      invalid += 1
    end
    table.insert(views, v)
  end
  noctalia.state.set("status", {
    monitor = monitorStatus,
    native = nativeStatus,
    nativeFile = nativeFilePath(),
    paused = paused,
    ruleCount = #ruleList,
    invalidCount = invalid,
    rules = views,
    rulesFile = rulesFilePath,
    fileErrors = fileErrors,
    shadowed = shadowed,
    seq = seq,
  })
end

local function publishEditor()
  noctalia.state.set("editor", {
    rules = editorList,
    errors = editorErrors,
    savedNonce = editorSaveNonce,
  })
end

local function publishHistory()
  noctalia.state.set("history", history)
  publishStatus()
end

-- ---------------------------------------------------------------------------
-- Persistence (pause flag)

local function dataFile()
  local dir = noctalia.pluginDataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/state.json"
end

local function loadPersisted()
  local path = dataFile()
  if path == nil then
    return
  end
  local raw = noctalia.readFile(path)
  if raw ~= nil then
    local data = noctalia.json.decode(raw)
    if type(data) == "table" then
      paused = data.paused == true
    end
  end
end

local function savePersisted()
  local path = dataFile()
  if path ~= nil then
    noctalia.writeFile(path, noctalia.json.encode({ paused = paused }))
  end
end

-- ---------------------------------------------------------------------------
-- Rules made in the panel's editor (plugin data folder, rules.json)

local function editorFile()
  local dir = noctalia.pluginDataDir()
  if dir == nil then
    return nil
  end
  return dir .. "/" .. editor.FILE_NAME
end

local function loadEditorRules()
  editorList = {}
  editorErrors = {}
  local path = editorFile()
  if path == nil or not noctalia.fileExists(path) then
    return
  end
  local raw, err = noctalia.readFile(path)
  if raw == nil then
    table.insert(editorErrors, "cannot read " .. path .. ": " .. tostring(err))
    return
  end
  local data = noctalia.json.decode(raw)
  if type(data) ~= "table" then
    table.insert(editorErrors, path .. " is not valid JSON; fix or delete it (saving from the editor replaces it)")
    return
  end
  local errs
  editorList, errs = editor.normalizeList(data)
  for _, e in ipairs(errs) do
    table.insert(editorErrors, editor.FILE_NAME .. ": " .. e)
  end
end

-- Returns ok, err.
local function saveEditorRules(list)
  local path = editorFile()
  if path == nil then
    return false, "the plugin data folder is not available"
  end
  local text = editor.encode(list, noctalia.json.encode)
  if text == nil then
    return false, "cannot encode the rules"
  end
  local ok, err = noctalia.writeFile(path, text)
  if not ok then
    return false, "cannot write " .. path .. ": " .. tostring(err)
  end
  return true
end

-- ---------------------------------------------------------------------------
-- Sounds

local function soundSearchDirs()
  local dirs = { noctalia.expandPath(envOr("XDG_DATA_HOME", "~/.local/share")) .. "/sounds" }
  for dir in string.gmatch(envOr("XDG_DATA_DIRS", "/usr/local/share:/usr/share"), "[^:]+") do
    table.insert(dirs, dir .. "/sounds")
  end
  return dirs
end

-- Resolves a rule's sound value to a file path.
-- Accepts absolute and ~/ paths, or a freedesktop sound-theme name such as
-- "message-new-instant" looked up in Noctalia's [audio].sound_theme.
local function resolveSound(value)
  local cached = resolvedSounds[value]
  if cached ~= nil then
    return cached.path, cached.error
  end
  local result
  if string.find(value, "/", 1, true) ~= nil or string.sub(value, 1, 1) == "~" then
    if string.sub(value, 1, 1) ~= "/" and string.sub(value, 1, 1) ~= "~" then
      result = { error = "use an absolute or ~/ path" }
    else
      local path = noctalia.expandPath(value)
      if isFile(path) then
        result = { path = path }
      else
        result = { error = "file not found" }
      end
    end
  else
    local themes = {}
    local theme = noctalia.getSetting("audio.sound_theme")
    if type(theme) == "string" and theme ~= "" then
      table.insert(themes, theme)
    end
    if theme ~= "freedesktop" then
      table.insert(themes, "freedesktop")
    end
    for _, t in ipairs(themes) do
      for _, base in ipairs(soundSearchDirs()) do
        for _, sub in ipairs({ "/stereo/", "/" }) do
          for _, ext in ipairs({ ".oga", ".ogg", ".wav" }) do
            local candidate = base .. "/" .. t .. sub .. value .. ext
            if result == nil and isFile(candidate) then
              result = { path = candidate }
            end
          end
        end
      end
    end
    if result == nil then
      result = { error = "not found in sound theme" }
    end
  end
  resolvedSounds[value] = result
  return result.path, result.error
end

local startSoundLoad

local function pumpSoundQueue()
  while #soundQueue > 0 do
    local path = table.remove(soundQueue, 1)
    if not startSoundLoad(path) then
      table.insert(soundQueue, 1, path)
      return
    end
  end
end

-- Returns false when the host refused the request (too many pending loads).
startSoundLoad = function(path)
  local s = sounds[path]
  soundCounter += 1
  local name = "s" .. tostring(soundCounter)
  local previousName = s.name
  s.name = name
  local accepted = noctalia.sound.load(name, path, function(ok, err)
    local cur = sounds[path]
    if cur == nil or cur.name ~= name then
      return
    end
    if ok then
      cur.state = "ready"
      if cur.playWhenReady then
        cur.playWhenReady = false
        noctalia.sound.play(name)
      end
    else
      cur.state = "error"
      cur.error = err or "could not decode"
      noctalia.log("notification-rules: cannot load sound " .. path .. ": " .. tostring(err))
    end
    pumpSoundQueue()
    publishStatus()
  end)
  if not accepted then
    s.name = previousName
    return false
  end
  s.state = "loading"
  return true
end

local function ensureSound(path, playWhenReady)
  local s = sounds[path]
  if s == nil then
    s = { state = "queued", playWhenReady = playWhenReady }
    sounds[path] = s
    if not startSoundLoad(path) then
      table.insert(soundQueue, path)
    end
    return s
  end
  if playWhenReady and (s.state == "queued" or s.state == "loading") then
    s.playWhenReady = true
  end
  return s
end

-- Plays a resolved file. Returns status, detail.
local function playFile(path)
  local command = trim(cfg("sound_command", ""))
  if command ~= "" then
    local ok = noctalia.runAsync({ "/bin/sh", "-c", command .. ' "$1"', "notification-rules-sound", path })
    return ok and "played" or "failed", ok and command or "could not start sound command"
  end
  local s = ensureSound(path, true)
  if s.state == "ready" then
    noctalia.sound.play(s.name)
    return "played", nil
  elseif s.state == "error" then
    return "failed", s.error
  end
  return "played", "loading"
end

local function preloadSounds()
  if trim(cfg("sound_command", "")) ~= "" then
    return
  end
  for _, rule in ipairs(ruleList) do
    if rule.valid and rule.enabled and rule.sound ~= nil and string.lower(rule.sound) ~= "none" then
      local path = resolveSound(rule.sound)
      if path ~= nil then
        ensureSound(path, false)
      end
    end
  end
end

local function withDnd(callback)
  local t = now()
  if dndCache.value ~= nil and t - dndCache.at < DND_CACHE_MS then
    callback(dndCache.value)
    return
  end
  local started = noctalia.runAsync({ "noctalia", "msg", "notification-dnd-status" }, function(res)
    local on = res.exitCode == 0 and trim(res.stdout) == "on"
    dndCache = { value = on, at = now() }
    callback(on)
  end, 2000)
  if not started then
    callback(false)
  end
end

local function playForEntry(entry, value, bypassDnd, origin)
  local path, err = resolveSound(value)
  entry.sound = { value = value, origin = origin }
  if path == nil then
    entry.sound.status = "failed"
    entry.sound.detail = err
    return
  end
  entry.sound.path = path
  local function go()
    local status, detail = playFile(path)
    entry.sound.status = status
    entry.sound.detail = detail
    publishHistory()
  end
  if bypassDnd or not cfg("respect_dnd", true) then
    go()
    return
  end
  entry.sound.status = "checking"
  withDnd(function(on)
    if on then
      entry.sound.status = "muted"
      entry.sound.detail = "Do Not Disturb"
      publishHistory()
    else
      go()
    end
  end)
end

-- ---------------------------------------------------------------------------
-- Scripts

local function plainHints(hints)
  local out = {}
  for k, v in pairs(hints or {}) do
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" then
      out[k] = v
    end
  end
  return out
end

local function runScripts(entry, n, plan, id)
  entry.id = id
  local timeoutMs = math.floor(tonumber(cfg("script_timeout", 30)) or 30) * 1000
  local hintsJson = noctalia.json.encode(plainHints(n.hints)) or "{}"
  for _, s in ipairs(plan.scripts) do
    local argv = script.argv(s.command, n, {
      id = id,
      rule = s.rule,
      matched = plan.matched,
      sound = entry.sound ~= nil and entry.sound.path or nil,
      hintsJson = hintsJson,
      test = entry.test,
    }, { isFile = isFile, expandPath = noctalia.expandPath })
    local rec = { rule = s.rule, command = s.command, status = "running" }
    table.insert(entry.scripts, rec)
    local started = noctalia.runAsync(argv, function(res)
      if res.timedOut then
        rec.status = "timeout"
      elseif res.exitCode == 0 then
        rec.status = "ok"
      else
        rec.status = "failed"
      end
      rec.exitCode = res.exitCode
      local errText = trim(res.stderr or "")
      if errText ~= "" then
        rec.stderr = clip(errText, 400)
      end
      if rec.status ~= "ok" then
        noctalia.log(
          "notification-rules: script for rule '" .. s.rule .. "' " .. rec.status
            .. " (exit " .. tostring(res.exitCode) .. "): " .. clip(errText, 200)
        )
      end
      publishHistory()
    end, timeoutMs)
    if not started then
      rec.status = "failed"
      rec.stderr = "could not start"
    end
  end
end

-- ---------------------------------------------------------------------------
-- Notification handling

local function trimHistory()
  local limit = math.floor(tonumber(cfg("history_size", 50)) or 50)
  while #history > limit do
    table.remove(history)
  end
end

local function pushHistory(entry)
  table.insert(history, 1, entry)
  trimHistory()
end

local function handleNotification(n, opts)
  opts = opts or {}
  seq += 1
  local plan = rules.evaluate(ruleList, n)
  local entry = {
    seq = seq,
    time = n.timestamp or os.time(),
    appName = n.appName,
    summary = clip(n.summary, 200),
    body = clip(n.body, 400),
    urgency = n.urgency,
    category = n.category,
    desktopEntry = n.desktopEntry,
    stackTag = n.stackTag,
    icon = n.icon,
    isUpdate = n.isUpdate,
    transient = n.transient,
    hints = {},
    matched = plan.matched,
    slow = plan.slow,
    truncated = plan.truncated,
    scripts = {},
    test = opts.test == true,
    dryRun = opts.dryRun == true,
    paused = paused,
  }
  for k, v in pairs(plainHints(n.hints)) do
    if k ~= "urgency" and k ~= "category" and k ~= "desktop-entry" and k ~= "sender-pid" then
      entry.hints[k] = clip(notification.hintString(v), 120)
    end
  end
  pushHistory(entry)
  if #plan.slow > 0 or plan.truncated then
    noctalia.log(
      "notification-rules: slow rule patterns (" .. table.concat(plan.slow, ", ") .. ")"
        .. (plan.truncated and "; evaluation stopped early to stay within the plugin time budget" or "")
    )
  end

  if paused or opts.dryRun then
    if plan.sound ~= nil then
      entry.sound = { value = plan.sound, status = "skipped", detail = paused and "paused" or "dry run" }
    end
    for _, s in ipairs(plan.scripts) do
      table.insert(entry.scripts, { rule = s.rule, command = s.command, status = "skipped" })
    end
    publishHistory()
    return entry
  end

  -- Sound: immediately, so it lines up with the toast.
  if plan.sound ~= nil then
    if n.isUpdate and not plan.soundOnUpdate then
      entry.sound = { value = plan.sound, status = "skipped", detail = "update (set sound_on_update=true)" }
    else
      playForEntry(entry, plan.sound, plan.bypassDnd, plan.soundRule)
    end
  elseif cfg("honor_sound_hints", false) and not n.isUpdate and not n.suppressSound then
    local hinted = n.soundFile ~= "" and n.soundFile or n.soundName
    if hinted ~= "" then
      playForEntry(entry, hinted, plan.bypassDnd, "hint")
    end
  end

  -- Scripts: once Noctalia's reply gives us the notification id.
  if #plan.scripts > 0 then
    if n.sender ~= nil and n.cookie ~= nil and not opts.test then
      pending[tostring(n.sender) .. ":" .. tostring(n.cookie)] = {
        entry = entry, n = n, plan = plan, deadline = now() + ID_WAIT_MS,
      }
    else
      runScripts(entry, n, plan, nil)
    end
  end
  publishHistory()
  return entry
end

-- Ids the notification server handed out (Notify replies) for notifications
-- that are still open. Only a replaces_id found here is a real update: some
-- apps (Electron ones such as Vesktop) send their own counter as replaces_id,
-- which the server ignores, so `replaces_id ~= 0` alone is not enough.
local LIVE_ID_LIMIT = 512
local liveIds = {} -- id -> true
local liveOrder = {} -- ids, oldest first

local function rememberLiveId(id)
  if liveIds[id] then
    return
  end
  liveIds[id] = true
  table.insert(liveOrder, id)
  while #liveOrder > LIVE_ID_LIMIT do
    liveIds[table.remove(liveOrder, 1)] = nil
  end
end

local function forgetLiveId(id)
  if not liveIds[id] then
    return
  end
  liveIds[id] = nil
  for i, v in ipairs(liveOrder) do
    if v == id then
      table.remove(liveOrder, i)
      break
    end
  end
end

local function handleReply(record)
  local id = nil
  -- The only method of org.freedesktop.Notifications returning a single u32 is Notify.
  if type(record.payload) == "table" and record.payload.type == "u" and type(record.payload.data) == "table" then
    id = tonumber(record.payload.data[1])
  end
  if id ~= nil then
    rememberLiveId(id)
  end
  local key = tostring(record.destination) .. ":" .. tostring(record.reply_cookie)
  local p = pending[key]
  if p == nil then
    return
  end
  pending[key] = nil
  runScripts(p.entry, p.n, p.plan, id)
end

local function flushPending(force)
  local t = now()
  for key, p in pairs(pending) do
    if force or t >= p.deadline then
      pending[key] = nil
      runScripts(p.entry, p.n, p.plan, nil)
    end
  end
end

-- ---------------------------------------------------------------------------
-- Bus monitor

local function onMonitorLine(line)
  if line == "" then
    return
  end
  local record = noctalia.json.decode(line)
  if type(record) ~= "table" then
    return
  end
  local t = record.type
  if t == "method_call" then
    local n = notification.fromBusctl(record)
    if n ~= nil then
      n.isUpdate = n.replacesId ~= 0 and liveIds[n.replacesId] == true
      local ok, err = pcall(handleNotification, n)
      if not ok then
        noctalia.log("notification-rules: error while handling a notification: " .. tostring(err))
      end
    end
  elseif t == "method_return" then
    handleReply(record)
  elseif t == "signal" and record.member == "NotificationClosed" then
    local data = type(record.payload) == "table" and record.payload.data or nil
    local id = type(data) == "table" and tonumber(data[1]) or nil
    if id ~= nil then
      forgetLiveId(id)
    end
  elseif t == "monitor_started" then
    monitorStatus.state = "listening"
    monitorStatus.message = ""
    publishStatus()
  elseif t == "monitor_stopped" then
    monitorStatus.state = "reconnecting"
    monitorStatus.restarts += 1
    monitorStatus.message = "busctl exited (" .. tostring(record.code) .. ")"
      .. ((record.error ~= nil and record.error ~= "") and (": " .. record.error) or "")
    noctalia.log("notification-rules: " .. monitorStatus.message)
    publishStatus()
  elseif t == "monitor_error" then
    monitorStatus.state = "error"
    monitorStatus.message = tostring(record.error)
    noctalia.log("notification-rules: " .. monitorStatus.message)
    publishStatus()
  end
end

local function shellQuote(s)
  return "'" .. string.gsub(s, "'", "'\\''") .. "'"
end

local function startMonitor()
  local dir = noctalia.pluginDir()
  if dir == nil then
    monitorStatus = { state = "error", message = "plugin directory unknown", restarts = 0 }
    return
  end
  -- run through sh so the script needs no executable bit after export
  local ok = noctalia.runStream("exec /bin/sh " .. shellQuote(dir .. "/scripts/monitor.sh"), onMonitorLine)
  if not ok then
    monitorStatus = { state = "error", message = "could not start the bus monitor", restarts = 0 }
  end
end

-- ---------------------------------------------------------------------------
-- Native filters

local function removeNativeFile()
  local path = nativeFilePath()
  if noctalia.fileExists(path) then
    local ok, err = noctalia.removeFile(path)
    if not ok then
      noctalia.log("notification-rules: cannot remove " .. path .. ": " .. tostring(err))
    end
  end
end

local function checkSettingsCopies()
  -- Editing notification filters in Noctalia's Settings window saves the whole
  -- filter list, generated ones included, to settings.toml, where those copies
  -- override this plugin's file.
  local text = noctalia.readFile(stateSettingsFile())
  if text ~= nil and string.find(text, "filter." .. native.PREFIX, 1, true) ~= nil then
    return "settings.toml contains copies of generated '" .. native.PREFIX .. "*' filters (saved by "
      .. "Noctalia's Settings window). They override the plugin: delete those "
      .. "[notification.filter." .. native.PREFIX .. "*] tables and the filter_order line from "
      .. stateSettingsFile()
  end
  return nil
end

local function syncNative()
  nativeGeneration += 1
  local generation = nativeGeneration
  lastNativeSync = now()
  nativePlan = native.plan(ruleList)

  if not cfg("native_overrides", true) then
    removeNativeFile()
    nativeStatus = { state = "disabled", message = "Noctalia overrides are turned off" }
    publishStatus()
    return
  end
  if #nativePlan.filters == 0 then
    removeNativeFile()
    nativeStatus = { state = "idle", message = "no rule needs a native filter" }
    publishStatus()
    return
  end

  local function finish(orderText, tableText)
    if generation ~= nativeGeneration then
      return -- a newer sync started meanwhile
    end
    local others = native.otherFilterOrder(orderText, tableText)
    local text = native.render(nativePlan, others, PLUGIN_ID)
    local path = nativeFilePath()
    local current = noctalia.readFile(path)
    if current ~= text then
      noctalia.mkdirAll(configDir())
      local ok, err = noctalia.writeFile(path, text)
      if not ok then
        nativeStatus = { state = "error", message = "cannot write " .. path .. ": " .. tostring(err) }
        noctalia.log("notification-rules: " .. nativeStatus.message)
        publishStatus()
        return
      end
    end
    local count = #nativePlan.filters
    local warnings = {}
    local copies = checkSettingsCopies()
    if copies ~= nil then
      table.insert(warnings, copies)
    end
    local ahead = native.userFiltersAhead(orderText)
    if #ahead > 0 then
      table.insert(warnings, "Noctalia runs your own filter" .. (#ahead == 1 and " '" or "s '")
        .. table.concat(ahead, "', '") .. "' before this plugin's: where "
        .. (#ahead == 1 and "it matches" or "they match") .. " the same notifications, "
        .. (#ahead == 1 and "it decides" or "they decide") .. " popup, sound and history instead of the rules. "
        .. "The filter_order line in " .. stateSettingsFile() .. " (saved by Noctalia's Settings window) "
        .. "overrides the plugin's order: delete that line, or remove the overlapping filter in Settings.")
    end
    nativeStatus = {
      state = "ok",
      message = tostring(count) .. (count == 1 and " native filter" or " native filters") .. " active",
      warning = #warnings > 0 and table.concat(warnings, "\n") or nil,
    }
    publishStatus()
  end

  -- The user's own filters keep their order after ours.
  local started = noctalia.runAsync({ "noctalia", "msg", "config-get", "notification.filter_order" }, function(r1)
    local orderText = r1.exitCode == 0 and r1.stdout or ""
    local again = noctalia.runAsync({ "noctalia", "msg", "config-get", "notification.filter" }, function(r2)
      finish(orderText, r2.exitCode == 0 and r2.stdout or "")
    end, 3000)
    if not again then
      finish(orderText, "")
    end
  end, 3000)
  if not started then
    finish("", "")
  end
end

-- ---------------------------------------------------------------------------
-- Rules loading

local function loadRules()
  loadEditorRules()
  local list = editor.buildRules(editorList)
  local editorNames = {}
  for _, e in ipairs(editorList) do
    editorNames[e.name] = true
  end
  shadowed = {}
  -- An editor rule replaces a Settings / file rule of the same name: that is
  -- how a rule is moved into the editor.
  local function addAll(from)
    for _, r in ipairs(from) do
      if editorNames[r.name] then
        table.insert(shadowed, r.name)
      else
        table.insert(list, r)
      end
    end
  end
  addAll(rules.fromSettingsMap(cfg("rules", {})))
  fileErrors = {}
  for _, e in ipairs(editorErrors) do
    table.insert(fileErrors, e)
  end
  rulesFilePath = trim(cfg("rules_file", ""))
  rulesFileMtime = nil
  if rulesFilePath ~= "" then
    local path = noctalia.expandPath(rulesFilePath)
    local info = noctalia.fileInfo(path)
    rulesFileMtime = info ~= nil and info.mtime or nil
    local text, err = noctalia.readFile(path)
    if text == nil then
      table.insert(fileErrors, "cannot read " .. rulesFilePath .. ": " .. tostring(err))
    else
      local fileRules, errs = rules.fromIni(text, basename(path))
      addAll(fileRules)
      for _, e in ipairs(errs) do
        table.insert(fileErrors, e)
      end
    end
  end

  -- Rule names identify rules in the panel and in native filter names.
  local seen = {}
  for _, r in ipairs(list) do
    if seen[r.name] then
      table.insert(r.warnings, "another rule has the same name")
    end
    seen[r.name] = true
  end

  ruleList = list
  resolvedSounds = {}
  for _, rule in ipairs(ruleList) do
    if rule.sound ~= nil and string.lower(rule.sound) ~= "none" then
      resolveSound(rule.sound)
    end
  end
  preloadSounds()
  syncNative()
  publishEditor()
  publishStatus()
end

local function rulesFileChanged()
  if rulesFilePath == "" then
    return false
  end
  local info = noctalia.fileInfo(noctalia.expandPath(rulesFilePath))
  local mtime = info ~= nil and info.mtime or nil
  return mtime ~= rulesFileMtime
end

-- ---------------------------------------------------------------------------
-- Commands (IPC and from other entries)

local function setPaused(value)
  paused = value
  savePersisted()
  noctalia.state.set("paused", paused)
  publishStatus()
end

local function testNotification(payload)
  local data = noctalia.json.decode(payload or "")
  if type(data) ~= "table" then
    data = { summary = tostring(payload or "test") }
  end
  local hints = {}
  if type(data.hints) == "table" then
    for k, v in pairs(data.hints) do
      hints[k] = v
    end
  end
  local urgencyMap = { low = 0, normal = 1, critical = 2 }
  if data.urgency ~= nil then
    hints.urgency = urgencyMap[string.lower(tostring(data.urgency))] or tonumber(data.urgency) or 1
  end
  if data.category ~= nil then
    hints.category = tostring(data.category)
  end
  if data.desktop_entry ~= nil then
    hints["desktop-entry"] = tostring(data.desktop_entry)
  end
  if data.stack_tag ~= nil then
    hints["x-dunst-stack-tag"] = tostring(data.stack_tag)
  end
  if data.transient ~= nil then
    hints.transient = data.transient == true
  end
  return notification.build({
    appName = data.appname or data.app_name or "notification-rules",
    summary = data.summary or "",
    body = data.body or "",
    appIcon = data.icon or "",
    replacesId = data.replaces_id or 0,
    hints = hints,
    expireTimeout = data.timeout or -1,
  })
end

local function previewSound(value)
  value = trim(tostring(value or ""))
  local result = { value = value, at = now() }
  if value == "" or string.lower(value) == "none" then
    result.status = "failed"
    result.detail = "no sound"
  else
    resolvedSounds[value] = nil -- the user may just have added the file
    local path, err = resolveSound(value)
    if path == nil then
      result.status = "failed"
      result.detail = err
    else
      result.status, result.detail = playFile(path)
      result.path = path
    end
  end
  noctalia.state.set("soundPreview", result)
end

local function editorSave(payload, nonce)
  if type(payload) == "string" then
    payload = noctalia.json.decode(payload)
  end
  local list, errs = editor.normalizeList(payload)
  editorSaveNonce = nonce
  if #errs > 0 then
    noctalia.log("notification-rules: editor rules not saved: " .. table.concat(errs, "; "))
    editorErrors = errs
    publishEditor()
    return false
  end
  local ok, err = saveEditorRules(list)
  if not ok then
    noctalia.log("notification-rules: " .. tostring(err))
    editorErrors = { err }
    publishEditor()
    return false
  end
  loadRules()
  return true
end

local function runCommand(op, payload, nonce)
  if op == "reload" then
    loadRules()
  elseif op == "resync" then
    syncNative()
  elseif op == "pause" then
    setPaused(true)
  elseif op == "resume" then
    setPaused(false)
  elseif op == "toggle" then
    setPaused(not paused)
  elseif op == "clear-history" then
    history = {}
    publishHistory()
  elseif op == "editor-save" then
    return editorSave(payload, nonce)
  elseif op == "preview-sound" then
    previewSound(payload)
  elseif op == "test" or op == "dry-run" then
    local n = testNotification(payload)
    handleNotification(n, { test = true, dryRun = op == "dry-run" })
  else
    noctalia.log("notification-rules: unknown command '" .. tostring(op) .. "'")
    return false
  end
  return true
end

function onIpc(event, payload)
  runCommand(event, payload)
end

-- Other entries send { op, payload, nonce } through shared state.
local function onCommand(cmd)
  if type(cmd) ~= "table" or cmd.nonce == nil or cmd.nonce == lastCommandNonce then
    return
  end
  lastCommandNonce = cmd.nonce
  runCommand(cmd.op, cmd.payload, cmd.nonce)
end

-- ---------------------------------------------------------------------------
-- Lifecycle

function update()
  local t = now()
  if next(pending) ~= nil then
    flushPending(false)
  end
  if t - lastFilePoll >= FILE_POLL_MS then
    lastFilePoll = t
    if rulesFileChanged() then
      loadRules()
      return
    end
  end
  if t - lastNativeSync >= NATIVE_RESYNC_MS then
    syncNative()
  end
end

-- The "Open rule editor" switch in Settings works as a button: opening the
-- panel when it is switched on, then switching itself back off.
local function resetOpenEditorSwitch()
  noctalia.runAsync({
    "noctalia", "msg", "config-set", 'plugin_settings."' .. PLUGIN_ID .. '".open_editor', "false",
  }, function(res)
    if res.exitCode ~= 0 or string.find(res.stdout or "", "^error") then
      noctalia.log("notification-rules: cannot switch 'Open rule editor' back off: "
        .. trim((res.stdout or "") .. " " .. (res.stderr or "")))
    end
  end, 3000)
end

local function checkOpenEditorSwitch(atStart)
  local on = cfg("open_editor", false) == true
  if on and not openEditorSeen then
    if not atStart then -- left on from before: just switch it off
      noctalia.state.set("panelTab", { tab = "rules", at = now() })
      noctalia.togglePanel(PANEL_ID)
    end
    resetOpenEditorSwitch()
  end
  openEditorSeen = on
end

function onConfigChanged()
  checkOpenEditorSwitch(false)
  loadRules()
  trimHistory() -- the history size may have shrunk
  publishHistory()
end

function onResume()
  dndCache = { value = nil, at = 0 }
end

function onExit(_signal, reason)
  flushPending(true)
  if reason == "disable" or reason == "uninstall" then
    removeNativeFile()
  end
end

-- Top level: runs at every service start.
noctalia.setUpdateInterval(250)
loadPersisted()
noctalia.state.set("paused", paused)
-- Shared state outlives service restarts: remember the last command before
-- watching, so a restart does not replay it.
do
  local cmd = noctalia.state.get("command")
  lastCommandNonce = type(cmd) == "table" and cmd.nonce or nil
end
noctalia.state.watch("command", onCommand)
local previous = noctalia.state.get("history")
if type(previous) == "table" then
  history = previous -- survives service restarts (settings changes)
  for _, e in ipairs(history) do
    if type(e.seq) == "number" and e.seq > seq then
      seq = e.seq
    end
  end
end
checkOpenEditorSwitch(true)
loadRules()
startMonitor()
publishHistory()
