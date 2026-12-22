-- Integration test: runs the real entry scripts (service, panel, widget,
-- shortcut) against a mocked `noctalia` host. Luau-only syntax used by the
-- entries (compound assignment, bit32) is translated for Lua 5.4.
--
-- Scripts are really executed (through /bin/sh), and all files go to a
-- temporary directory, so this exercises env/argv building end to end
-- without touching the desktop.

local json = dofile((ROOT or ".") .. "/tests/json.lua")

local function sh(cmd)
  local p = io.popen(cmd)
  local out = p:read("a")
  local _, _, code = p:close()
  return out, code
end

local function q(s)
  return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function luauToLua(src)
  local out = {}
  for rawLine in (src .. "\n"):gmatch("([^\n]*)\n") do
    local line = rawLine
    local indent, lhs, op, rhs = line:match("^(%s*)([%w_%.]+)%s*([%+%-%*/])=%s*(.+)$")
    if lhs then
      line = indent .. lhs .. " = " .. lhs .. " " .. op .. " (" .. rhs .. ")"
    else
      local i2, l2, r2 = line:match("^(%s*)([%w_%.]+)%s*%.%.=%s*(.+)$")
      if l2 then
        line = i2 .. l2 .. " = " .. l2 .. " .. (" .. r2 .. ")"
      end
    end
    table.insert(out, line)
  end
  return table.concat(out, "\n")
end

-- ---------------------------------------------------------------------------
-- Mock host

local function newHost(root, tmp, config)
  local host = {
    config = config,
    clock = 1000000,
    queue = {},
    logs = {},
    stream = nil,
    state = {},
    watchers = {},
    played = {},
    loaded = {},
    runs = {},
    clipboard = nil,
    toggledPanel = nil,
    openedSettings = 0,
  }

  local function enqueue(fn)
    table.insert(host.queue, fn)
  end

  function host.drain()
    local guard = 0
    while #host.queue > 0 do
      guard = guard + 1
      assert(guard < 1000, "async queue does not settle")
      local fn = table.remove(host.queue, 1)
      fn()
    end
  end

  local env = {
    XDG_CONFIG_HOME = tmp .. "/config",
    XDG_STATE_HOME = tmp .. "/state",
    XDG_DATA_HOME = tmp .. "/data",
    XDG_DATA_DIRS = tmp .. "/share",
    HOME = tmp .. "/home",
  }

  local function expand(p)
    if p:sub(1, 1) == "~" then
      return env.HOME .. p:sub(2)
    end
    return p
  end

  local noctalia = {}
  host.noctalia = noctalia

  function noctalia.getConfig(key)
    return host.config[key]
  end
  function noctalia.getSetting(path)
    if path == "audio.sound_theme" then
      return "freedesktop"
    end
    return nil
  end
  function noctalia.log(msg)
    table.insert(host.logs, msg)
  end
  function noctalia.nowMs()
    return host.clock
  end
  function noctalia.getenv(name)
    return env[name]
  end
  noctalia.expandPath = expand
  function noctalia.setUpdateInterval() end
  function noctalia.fileInfo(path)
    local out = sh("stat -c '%F|%Y' " .. q(path) .. " 2>/dev/null")
    local kind, mtime = out:match("^(.-)|(%d+)")
    if not kind then
      return nil, "not found"
    end
    return { isDir = kind == "directory", mtime = tonumber(mtime), size = 0 }
  end
  function noctalia.fileExists(path)
    return noctalia.fileInfo(path) ~= nil
  end
  function noctalia.readFile(path)
    local f = io.open(path, "rb")
    if not f then
      return nil, "cannot open"
    end
    local s = f:read("a")
    f:close()
    return s
  end
  function noctalia.writeFile(path, content)
    local f = io.open(path, "wb")
    if not f then
      return false, "cannot write"
    end
    f:write(content)
    f:close()
    return true
  end
  function noctalia.removeFile(path)
    local ok, err = os.remove(path)
    return ok ~= nil, err
  end
  function noctalia.mkdirAll(path)
    sh("mkdir -p " .. q(path))
    return true
  end
  function noctalia.pluginDir()
    return root .. "/notification-rules"
  end
  function noctalia.pluginDataDir()
    sh("mkdir -p " .. q(tmp .. "/plugindata"))
    return tmp .. "/plugindata"
  end
  noctalia.json = { decode = json.decode, encode = json.encode }

  function noctalia.runStream(cmd, cb)
    host.streamCommand = cmd
    host.stream = cb
    return true
  end

  function noctalia.runAsync(argv, cb, timeoutMs)
    table.insert(host.runs, { argv = argv, timeoutMs = timeoutMs })
    if cb == nil then
      return true
    end
    local result = { exitCode = 0, stdout = "", stderr = "", timedOut = false }
    if type(argv) == "table" and argv[1] == "noctalia" then
      local sub = argv[3]
      if sub == "notification-dnd-status" then
        result.stdout = (host.dnd and "on" or "off") .. "\n"
      elseif sub == "config-get" and argv[4] == "notification.filter_order" then
        result.stdout = host.filterOrder or "[ 'contact-sounds' ]\n"
      elseif sub == "config-get" and argv[4] == "notification.filter" then
        result.stdout = host.filterTables or "[contact-sounds]\nenabled = true\n\n[my-own]\nenabled = true\n"
      end
    elseif type(argv) == "table" then
      local parts = {}
      for _, a in ipairs(argv) do
        table.insert(parts, q(a))
      end
      local errFile = tmp .. "/stderr.txt"
      -- keep the scripts inside the temporary HOME
      local out, code = sh("HOME=" .. q(env.HOME) .. " " .. table.concat(parts, " ") .. " 2>" .. q(errFile))
      result.stdout = out
      result.exitCode = code
      result.stderr = noctalia.readFile(errFile) or ""
    end
    enqueue(function()
      cb(result)
    end)
    return true
  end

  noctalia.sound = {
    load = function(name, path, cb)
      host.loaded[name] = path
      enqueue(function()
        cb(true, nil)
      end)
      return true
    end,
    play = function(name)
      table.insert(host.played, host.loaded[name])
    end,
  }

  noctalia.state = {
    set = function(key, value)
      host.state[key] = value
      for _, fn in ipairs(host.watchers[key] or {}) do
        fn(value)
      end
    end,
    get = function(key)
      return host.state[key]
    end,
    watch = function(key, fn)
      host.watchers[key] = host.watchers[key] or {}
      table.insert(host.watchers[key], fn)
    end,
  }

  function noctalia.togglePanel(id)
    host.toggledPanel = id
  end
  function noctalia.openSettings()
    host.openedSettings = host.openedSettings + 1
  end
  function noctalia.copyToClipboard(text)
    host.clipboard = text
    return true
  end

  -- ui.* constructors build inspectable tables
  host.ui = setmetatable({}, {
    __index = function(_, kind)
      return function(props, children)
        return { kind = kind, props = props or {}, children = children or {} }
      end
    end,
  })
  host.panel = {
    render = function(tree)
      host.tree = tree
    end,
    close = function()
      host.closed = true
    end,
  }
  host.barWidget = {
    setGlyph = function(g)
      host.glyph = g
    end,
    setText = function(t)
      host.text = t
    end,
    setTooltip = function(t)
      host.tooltip = t
    end,
  }
  host.shortcut = {
    setLabel = function(l)
      host.label = l
    end,
    setIcon = function() end,
    setActive = function(a)
      host.active = a
    end,
    setEnabled = function() end,
  }

  function host.load(entry)
    local path = root .. "/notification-rules/" .. entry
    local f = assert(io.open(path))
    local src = luauToLua(f:read("a"))
    f:close()
    local envTable = setmetatable({
      noctalia = noctalia,
      ui = host.ui,
      panel = host.panel,
      barWidget = host.barWidget,
      shortcut = host.shortcut,
      bit32 = { band = function(a, b) return a & b end },
    }, { __index = _G })
    local chunk, err = load(src, "@" .. entry, "t", envTable)
    assert(chunk, err)
    chunk()
    return envTable
  end

  return host
end

local function notifyLine(fields)
  local hints = {}
  for k, v in pairs(fields.hints or {}) do
    hints[k] = v
  end
  return json.encode({
    type = "method_call",
    sender = fields.sender or ":1.77",
    cookie = fields.cookie or 9,
    ["timestamp-realtime"] = 1797851693310211,
    destination = "org.freedesktop.Notifications",
    interface = "org.freedesktop.Notifications",
    member = "Notify",
    payload = {
      type = "susssasa{sv}i",
      data = {
        fields.app or "", fields.replaces or 0, fields.icon or "", fields.summary or "", fields.body or "",
        fields.actions or {}, next(hints) and hints or setmetatable({}, {}), fields.timeout or -1,
      },
    },
  })
end

local function replyLine(destination, cookie, id)
  return json.encode({
    type = "method_return",
    sender = ":1.5",
    destination = destination,
    reply_cookie = cookie,
    payload = { type = "u", data = { id } },
  })
end

local function walk(node, fn)
  if type(node) ~= "table" then
    return
  end
  fn(node)
  for _, c in ipairs(node.children or {}) do
    walk(c, fn)
  end
end

local function findButton(tree, pred)
  local found
  walk(tree, function(n)
    if found == nil and n.kind == "button" and pred(n.props) then
      found = n
    end
  end)
  return found
end

local function allText(tree)
  local parts = {}
  walk(tree, function(n)
    if n.kind == "label" then
      table.insert(parts, n.props.text)
    end
  end)
  return table.concat(parts, "\n")
end

return function(t)
  local root = ROOT or "."
  local tmp = sh("mktemp -d"):gsub("%s+$", "")
  sh("mkdir -p " .. q(tmp .. "/share/sounds/freedesktop/stereo") .. " " .. q(tmp .. "/home/bin"))
  sh("touch " .. q(tmp .. "/share/sounds/freedesktop/stereo/message-new-instant.oga"))
  local hook = tmp .. "/home/bin/hook.sh"
  do
    local f = io.open(hook, "w")
    f:write("#!/bin/sh\nprintf '%s|%s|%s|%s|%s|%s\\n' \"$DUNST_ID\" \"$1\" \"$2\" \"$DUNST_URGENCY\" "
      .. "\"$NOCTALIA_NOTIFICATION_RULE\" \"$NOCTALIA_NOTIFICATION_CATEGORY\" >> \"$HOME/hook.log\"\n")
    f:close()
    sh("chmod +x " .. q(hook))
  end

  local config = {
    rules = {
      ["10-slack"] = "appname=Slack; summary=*mention*; sound=message-new-instant; script=~/bin/hook.sh",
      ["20-spotify"] = "appname=Spotify; suppress=true",
      ["30-critical"] = "urgency=critical; bypass_dnd=true; sound=message-new-instant",
      ["40-broken"] = "appname=re:(unclosed; sound=x.ogg",
      ["zz-all"] = 'script=echo "$1/$NOCTALIA_NOTIFICATION_IS_UPDATE" >> "$HOME/all.log"',
    },
    rules_file = "",
    open_editor = false,
    native_overrides = true,
    respect_dnd = true,
    honor_sound_hints = false,
    sound_command = "",
    script_timeout = 30,
    history_size = 50,
    glyph = "bell-cog",
    show_count = true,
  }

  local host = newHost(root, tmp, config)
  local service
  local nativeFile = tmp .. "/config/noctalia/zz-notification-rules.toml"

  t.case("service: loads and writes native filters", function()
    service = host.load("service.luau")
    host.drain()
    t.truthy(host.stream, "bus monitor stream started")
    t.truthy(host.streamCommand:find("scripts/monitor.sh", 1, true))
    local text = host.noctalia.readFile(nativeFile)
    t.truthy(text, "native file written")
    t.truthy(text:find('filter_order = ["nrules-01-10-slack", "nrules-02-20-spotify", "contact-sounds", "my-own"]', 1, true), text)
    t.truthy(text:find('match = "slack"', 1, true))
    t.truthy(text:find("play_sound = false", 1, true))
    t.falsy(text:find("30-critical", 1, true) and text:find("[notification.filter.nrules-03", 1, true),
      "urgency rule cannot be native")
    local status = host.state.status
    t.eq(status.ruleCount, 5)
    t.eq(status.invalidCount, 1)
    t.eq(status.native.state, "ok")
  end)

  t.case("service: matching notification plays sound and runs scripts with the id", function()
    host.stream('{"type":"monitor_started"}')
    t.eq(host.state.status.monitor.state, "listening")
    host.stream(notifyLine({
      app = "Slack", summary = "You got a mention", body = "<b>hi</b>", cookie = 21,
      hints = { urgency = { type = "y", data = 1 }, category = { type = "s", data = "im.received" } },
    }))
    host.drain()
    t.eq(#host.played, 1)
    t.truthy(host.played[1]:find("message-new-instant.oga", 1, true))
    -- scripts wait for Noctalia's reply with the id
    t.eq(host.noctalia.readFile(tmp .. "/home/hook.log"), nil)
    host.stream(replyLine(":1.77", 21, 4242))
    host.drain()
    local log = host.noctalia.readFile(tmp .. "/home/hook.log")
    t.eq(log, "4242|Slack|You got a mention|NORMAL|10-slack|im.received\n")
    t.eq(host.noctalia.readFile(tmp .. "/home/all.log"), "Slack/false\n")
    local e = host.state.history[1]
    t.eq(table.concat(e.matched, ","), "10-slack,zz-all")
    t.eq(e.sound.status, "played")
    t.eq(e.id, 4242)
    t.eq(e.scripts[1].status, "ok")
    t.eq(e.scripts[2].status, "ok")
  end)

  t.case("service: scripts run without an id when no reply arrives", function()
    host.stream(notifyLine({ app = "Mail", summary = "x", cookie = 30, sender = ":1.90" }))
    host.drain()
    t.eq(host.noctalia.readFile(tmp .. "/home/all.log"), "Slack/false\n")
    host.clock = host.clock + 2000
    service.update()
    host.drain()
    t.eq(host.noctalia.readFile(tmp .. "/home/all.log"), "Slack/false\nMail/false\n")
  end)

  t.case("service: DND mutes custom sounds unless bypassed", function()
    host.dnd = true
    host.clock = host.clock + 5000
    local before = #host.played
    host.stream(notifyLine({ app = "Slack", summary = "mention again", cookie = 40 }))
    host.drain()
    t.eq(#host.played, before)
    t.eq(host.state.history[1].sound.status, "muted")
    host.stream(notifyLine({
      app = "Pager", summary = "down", cookie = 41, hints = { urgency = { type = "y", data = 2 } },
    }))
    host.drain()
    t.eq(#host.played, before + 1, "critical rule bypasses DND")
    host.dnd = false
  end)

  t.case("service: updates skip the sound by default", function()
    host.clock = host.clock + 5000
    host.stream(replyLine(":1.77", 49, 12)) -- the server handed out id 12
    local before = #host.played
    host.stream(notifyLine({ app = "Slack", summary = "mention edit", replaces = 12, cookie = 50 }))
    host.drain()
    t.eq(#host.played, before)
    t.eq(host.state.history[1].sound.status, "skipped")
    t.eq(host.state.history[1].isUpdate, true)
  end)

  t.case("service: a replaces_id the server never issued is not an update", function()
    -- Electron apps (Vesktop) send their own counter as replaces_id.
    host.clock = host.clock + 5000
    local before = #host.played
    host.stream(notifyLine({ app = "Slack", summary = "mention one", replaces = 1396, cookie = 51 }))
    host.drain()
    t.eq(host.state.history[1].isUpdate, false)
    t.eq(#host.played, before + 1)
  end)

  t.case("service: replacing a closed notification is not an update", function()
    host.clock = host.clock + 5000
    host.stream(replyLine(":1.77", 52, 77))
    host.stream(json.encode({
      type = "signal", member = "NotificationClosed", interface = "org.freedesktop.Notifications",
      payload = { type = "uu", data = { 77, 2 } },
    }))
    local before = #host.played
    host.stream(notifyLine({ app = "Slack", summary = "mention two", replaces = 77, cookie = 53 }))
    host.drain()
    t.eq(host.state.history[1].isUpdate, false)
    t.eq(#host.played, before + 1)
  end)

  t.case("service: large and odd payloads", function()
    host.stream('{"type":"method_call","member":"Notify","payload":{"type":"susssasa{sv}i","data":["A",0,"","s","b",[],{"image-data":{"type":"s","data":"<omitted>"}},-1]}}')
    host.stream("not json at all")
    host.stream('{"type":"monitor_stopped","code":1,"error":"boom"}')
    host.drain()
    t.eq(host.state.status.monitor.state, "reconnecting")
    t.truthy(host.state.status.monitor.message:find("boom", 1, true))
    host.stream('{"type":"monitor_started"}')
  end)

  t.case("service: IPC test, dry-run and pause", function()
    local before = #host.played
    service.onIpc("dry-run", '{"appname":"Slack","summary":"a mention"}')
    host.drain()
    local e = host.state.history[1]
    t.eq(e.dryRun, true)
    t.eq(e.sound.status, "skipped")
    t.eq(#host.played, before)

    service.onIpc("test", '{"appname":"Slack","summary":"a mention","urgency":"critical"}')
    host.drain()
    t.eq(#host.played, before + 1)

    service.onIpc("toggle", "")
    t.eq(host.state.paused, true)
    t.truthy(host.noctalia.readFile(tmp .. "/plugindata/state.json"):find('"paused":true', 1, true))
    host.stream(notifyLine({ app = "Slack", summary = "mention while paused", cookie = 60 }))
    host.drain()
    t.eq(#host.played, before + 1)
    t.eq(host.state.history[1].paused, true)
    -- commands from other entries go through shared state
    host.noctalia.state.set("command", { op = "resume", nonce = "n1" })
    t.eq(host.state.paused, false)
  end)

  t.case("service: rules file is loaded and watched", function()
    local rulesFile = tmp .. "/home/rules.conf"
    local f = io.open(rulesFile, "w")
    f:write("[global]\nfont = x\n\n[from-file]\nappname = Discord\nsound = ~/missing.ogg\n")
    f:close()
    config.rules_file = "~/rules.conf"
    service.onConfigChanged()
    host.drain()
    local status = host.state.status
    t.eq(status.ruleCount, 6)
    local last = status.rules[6]
    t.eq(last.name, "from-file")
    t.eq(last.origin, "rules.conf:4")
    t.eq(last.soundError, "file not found")
  end)

  t.case("panel: renders both tabs and actions", function()
    local panelEnv = host.load("panel.luau")
    panelEnv.onOpen(nil)
    t.truthy(host.tree, "panel rendered")
    local text = allText(host.tree)
    t.truthy(text:find("Notification Rules", 1, true))
    t.truthy(text:find("matched: 10-slack, zz-all", 1, true), text)

    -- expand a card and copy it as a rule
    local cardNode
    walk(host.tree, function(n)
      if cardNode == nil and n.kind == "column" and type(n.props.onClick) == "function" then
        cardNode = n
      end
    end)
    t.truthy(cardNode, "history card is clickable")
    cardNode.props.onClick()
    local copy = findButton(host.tree, function(p)
      return p.text == "Copy as rule"
    end)
    t.truthy(copy, "copy button shown on expand")
    copy.props.onClick()
    t.truthy(host.clipboard:find("^appname=") ~= nil, host.clipboard)

    local rulesTab = findButton(host.tree, function(p)
      return p.text and p.text:find("^Rules") ~= nil
    end)
    rulesTab.props.onClick()
    local rtext = allText(host.tree)
    t.truthy(rtext:find("40-broken", 1, true))
    t.truthy(rtext:find("invalid regex", 1, true), rtext)
    t.truthy(rtext:find("no native filter possible", 1, true) or rtext:find("Noctalia overrides ignored", 1, true))

    local settings = findButton(host.tree, function(p)
      return p.tooltip == "Plugin settings"
    end)
    settings.props.onClick()
    t.eq(host.openedSettings, 1)

    -- the panel re-renders on state changes while open
    host.stream(notifyLine({ app = "Slack", summary = "mention live", cookie = 70 }))
    host.drain()
    t.truthy(allText(host.tree):find("Rules", 1, true))
  end)

  local function findInput(tree, field)
    local found
    walk(tree, function(n)
      if found == nil and n.kind == "input" and n.props.key and n.props.key:find("-" .. field .. "-", 1, true) then
        found = n
      end
    end)
    return found
  end
  local function buttonText(text)
    return findButton(host.tree, function(p)
      return p.text == text
    end)
  end

  t.case("panel: rule editor adds a rule that works", function()
    buttonText("Add rule").props.onClick()
    t.truthy(allText(host.tree):find("When a notification matches", 1, true), "form shown")
    t.eq(findInput(host.tree, "name").props.value, "rule")
    findInput(host.tree, "name").props.onChange("mail")
    findInput(host.tree, "appname").props.onChange("Thunderbird")
    findInput(host.tree, "sound").props.onChange("message-new-instant")
    local save = buttonText("Save")
    t.eq(save.props.enabled, true)
    save.props.onClick()
    host.drain()
    local list = json.decode(host.noctalia.readFile(tmp .. "/plugindata/rules.json"))
    t.eq(list.rules[1].name, "mail")
    t.eq(list.rules[1].values.appname, "Thunderbird")
    local first = host.state.status.rules[1]
    t.eq(first.name, "mail")
    t.eq(first.origin, "editor")
    t.truthy(allText(host.tree):find("Saved mail", 1, true))

    local before = #host.played
    host.stream(notifyLine({ app = "Thunderbird", summary = "New mail", cookie = 80 }))
    host.drain()
    t.eq(#host.played, before + 1)
    t.eq(host.state.history[1].matched[1], "mail")
    -- the custom sound mutes Noctalia's own through a native filter
    t.truthy(host.noctalia.readFile(nativeFile):find('match = "thunderbird"', 1, true))
  end)

  t.case("panel: form validation blocks bad rules", function()
    buttonText("Add rule").props.onClick()
    findInput(host.tree, "name").props.onChange("mail")
    t.eq(buttonText("Save").props.enabled, false)
    t.truthy(allText(host.tree):find("another rule is already called 'mail'", 1, true))
    findInput(host.tree, "name").props.onChange("pager")
    findInput(host.tree, "appname").props.onChange("re:(oops")
    t.eq(buttonText("Save").props.enabled, false)
    t.truthy(allText(host.tree):find("invalid regex", 1, true))
    findInput(host.tree, "appname").props.onChange("Pager")
    findInput(host.tree, "extra").props.onChange("hint:x=1; is_update=false")
    t.truthy(allText(host.tree):find("rule has no actions", 1, true))
    -- a Noctalia override on a rule native filters can't express
    findInput(host.tree, "extra").props.onChange("hint:x=1")
    buttonText("Silence completely").props.onClick()
    t.truthy(allText(host.tree):find("can't apply to this rule", 1, true), allText(host.tree))
    t.truthy(allText(host.tree):find("show_toast=false", 1, true), "spec preview")
    -- sound preview through the service
    findInput(host.tree, "sound").props.onChange("bell")
    findButton(host.tree, function(p)
      return p.tooltip == "Play this sound"
    end).props.onClick()
    t.eq(host.state.soundPreview.status, "failed")
    t.truthy(allText(host.tree):find("cannot play bell: not found in sound theme", 1, true))
    buttonText("Cancel").props.onClick()
    t.eq(#json.decode(host.noctalia.readFile(tmp .. "/plugindata/rules.json")).rules, 1, "cancel saves nothing")
  end)

  t.case("panel: Settings rules move into the editor", function()
    local count = host.state.status.ruleCount
    local edit = buttonText("Edit in rule editor")
    t.truthy(edit, "Settings rules offer the editor")
    edit.props.onClick()
    t.eq(findInput(host.tree, "appname").props.value, "Slack")
    t.eq(findInput(host.tree, "script").props.value, "~/bin/hook.sh")
    buttonText("Save").props.onClick()
    host.drain()
    local s = host.state.status
    t.eq(s.ruleCount, count, "the editor copy replaces the Settings rule")
    t.eq(s.rules[2].name, "10-slack")
    t.eq(s.rules[2].origin, "editor")
    t.eq(s.shadowed[1], "10-slack")
    t.truthy(allText(host.tree):find("Replaced by editor rules of the same name: 10-slack", 1, true))
  end)

  t.case("panel: reorder, disable and delete editor rules", function()
    local down = findButton(host.tree, function(p)
      return p.tooltip and p.tooltip:find("^Move down") ~= nil
    end)
    down.props.onClick()
    host.drain()
    t.eq(host.state.status.rules[1].name, "10-slack")
    t.eq(host.state.status.rules[2].name, "mail")
    local toggle
    walk(host.tree, function(n)
      if toggle == nil and n.kind == "toggle" and n.props.key == "enabled-mail" then
        toggle = n
      end
    end)
    toggle.props.onChange("false")
    host.drain()
    t.eq(host.state.status.rules[2].enabled, false)
    -- the trash button needs a second click
    local function trashFor()
      local cardNode
      walk(host.tree, function(n)
        if cardNode == nil and n.props and n.props.key == "rule-mail" then
          cardNode = n
        end
      end)
      return findButton(cardNode, function(p)
        return p.glyph == "trash"
      end)
    end
    trashFor().props.onClick()
    t.eq(host.state.status.rules[2].name, "mail")
    trashFor().props.onClick()
    host.drain()
    t.eq(host.state.status.rules[2].name, "20-spotify")
    t.eq(#json.decode(host.noctalia.readFile(tmp .. "/plugindata/rules.json")).rules, 1)
  end)

  t.case("panel: create a rule from a recent notification", function()
    findButton(host.tree, function(p)
      return p.text and p.text:find("^Recent") ~= nil
    end).props.onClick()
    local cardNode
    walk(host.tree, function(n)
      if cardNode == nil and n.kind == "column" and type(n.props.onClick) == "function" then
        cardNode = n
      end
    end)
    cardNode.props.onClick()
    buttonText("Create rule").props.onClick()
    t.eq(findInput(host.tree, "appname").props.value, "Thunderbird")
    t.eq(findInput(host.tree, "name").props.value, "thunderbird")
    t.truthy(allText(host.tree):find("this notification: New mail", 1, true))
    buttonText("Cancel").props.onClick()
  end)

  t.case("service: broken editor file is reported, not lost", function()
    host.noctalia.writeFile(tmp .. "/plugindata/rules.json", "{ nope")
    service.onIpc("reload", "")
    host.drain()
    local errs = table.concat(host.state.status.fileErrors, "\n")
    t.truthy(errs:find("not valid JSON", 1, true), errs)
    t.eq(host.noctalia.readFile(tmp .. "/plugindata/rules.json"), "{ nope")
    -- IPC save with JSON text works too
    service.onIpc("editor-save", '[{"name":"ipc","values":{"appname":"X","sound":"bell"}}]')
    host.drain()
    t.eq(host.state.status.rules[1].name, "ipc")
    service.onIpc("editor-save", "[]")
    host.drain()
    t.eq(host.state.status.rules[1].origin, "settings")
  end)

  t.case("service: 'Open rule editor' switch opens the panel and resets", function()
    host.toggledPanel = nil
    local runsBefore = #host.runs
    config.open_editor = true
    service.onConfigChanged()
    host.drain()
    t.eq(host.toggledPanel, "paddy/notification-rules:inspector")
    local reset
    for i = runsBefore + 1, #host.runs do
      local argv = host.runs[i].argv
      if type(argv) == "table" and argv[3] == "config-set" then
        reset = argv
      end
    end
    t.truthy(reset, "switch reset requested")
    t.eq(reset[4], 'plugin_settings."paddy/notification-rules".open_editor')
    t.eq(reset[5], "false")
    -- the panel follows to the Rules tab
    t.truthy(findButton(host.tree, function(p)
      return p.text == "Add rule"
    end), "rules tab shown")
    -- other setting changes while it is still on do not reopen it
    host.toggledPanel = nil
    service.onConfigChanged()
    t.eq(host.toggledPanel, nil)
    config.open_editor = false
    service.onConfigChanged()
    host.drain()
  end)

  t.case("widget and shortcut", function()
    local w = host.load("widget.luau")
    t.eq(host.glyph, "bell-cog")
    t.truthy(tonumber(host.text) ~= nil, "match count shown")
    w.onClick()
    t.eq(host.toggledPanel, "paddy/notification-rules:inspector")
    local s = host.load("shortcut.luau")
    t.eq(host.active, true)
    s.onClick()
    t.eq(host.state.paused, true)
    t.eq(host.active, false)
    t.eq(host.glyph, "bell-pause")
    w.onRightClick()
    t.eq(host.state.paused, false)
  end)

  t.case("service: warns about generated filters copied into settings.toml", function()
    t.eq(host.state.status.native.warning, nil)
    sh("mkdir -p " .. q(tmp .. "/state/noctalia"))
    host.noctalia.writeFile(tmp .. "/state/noctalia/settings.toml",
      "[notification]\nfilter_order = [\"nrules-01-10-slack\"]\n\n[notification.filter.nrules-01-10-slack]\nenabled = true\n")
    service.onIpc("resync", "")
    host.drain()
    t.truthy(host.state.status.native.warning ~= nil, "warning shown")
    t.truthy(host.state.status.native.warning:find(tmp .. "/state/noctalia/settings.toml", 1, true))
  end)

  t.case("service: warns when the user's filters run ahead of ours", function()
    sh("rm -f " .. q(tmp .. "/state/noctalia/settings.toml"))
    host.filterOrder = "[ 'my-own', 'nrules-01-10-slack', 'nrules-02-20-spotify' ]\n"
    service.onIpc("resync", "")
    host.drain()
    local w = host.state.status.native.warning
    t.truthy(w ~= nil and w:find("'my-own'", 1, true), tostring(w))
    host.filterOrder = nil
    service.onIpc("resync", "")
    host.drain()
    t.eq(host.state.status.native.warning, nil)
  end)

  t.case("service: disabling the plugin removes the native file", function()
    t.truthy(host.noctalia.readFile(nativeFile))
    service.onExit(0, "disable")
    t.eq(host.noctalia.readFile(nativeFile), nil)
  end)

  t.case("service: no log noise", function()
    for _, l in ipairs(host.logs) do
      if not l:find("boom", 1, true) then
        error("unexpected log: " .. l)
      end
    end
  end)

  sh("rm -rf " .. q(tmp))
end
