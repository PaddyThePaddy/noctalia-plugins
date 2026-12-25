-- Dunst History: lib/history.luau, and the service, panel and widget run
-- against a mocked host. The snapshot fixture is real scripts/snapshot.sh
-- output from dunst 1.13.2.
return function(t)
  local root = ROOT or "."
  local dir = root .. "/dunst-history"
  local json = dofile(root .. "/tests/json.lua")
  local history = assert(loadfile(dir .. "/lib/history.luau"))()
  -- Luau's bit32 library, for lib/png.luau under Lua 5.4
  _G.bit32 = _G.bit32 or {
    bxor = load("return function(a, b) return (a ~ b) & 0xFFFFFFFF end")(),
    band = load("return function(a, b) return a & b end")(),
    rshift = load("return function(a, n) return (a & 0xFFFFFFFF) >> n end")(),
  }
  local png = assert(loadfile(dir .. "/lib/png.luau"))()
  local capture = assert(loadfile(dir .. "/lib/capture.luau"))()
  local LIBS = { ["./lib/history.luau"] = history, ["./lib/png.luau"] = png, ["./lib/capture.luau"] = capture }

  local FIXTURE = table.concat({
    "uptime 92765.89",
    "boot b1",
    "now 1797948425",
    'server {"type":"ssss","data":["dunst","knopwob","1.13.2 (2026-03-18)","1.2"]}',
    'history {"type":"aa{sv}","data":[[{"body":{"type":"s","data":"two"},"message":{"type":"s","data":"<b>Second</b>\\ntwo"},'
      .. '"summary":{"type":"s","data":"Second"},"appname":{"type":"s","data":"Zen"},"category":{"type":"s","data":""},'
      .. '"default_action_name":{"type":"s","data":"default"},"icon_path":{"type":"s","data":""},"id":{"type":"i","data":3},'
      .. '"timestamp":{"type":"x","data":92763390085},"timeout":{"type":"x","data":1000000},"progress":{"type":"i","data":-1},'
      .. '"urgency":{"type":"s","data":"NORMAL"},"stack_tag":{"type":"s","data":""},"urls":{"type":"s","data":""}},'
      .. '{"body":{"type":"s","data":"Line 1<br>see https://example.com &amp; more"},"message":{"type":"s","data":"x"},'
      .. '"summary":{"type":"s","data":"Hello <b>there</b>"},"appname":{"type":"s","data":"Slack"},'
      .. '"category":{"type":"s","data":"im.received"},"default_action_name":{"type":"s","data":"default"},'
      .. '"icon_path":{"type":"s","data":""},"id":{"type":"i","data":2},"timestamp":{"type":"x","data":92763364090},'
      .. '"timeout":{"type":"x","data":1000000},"progress":{"type":"i","data":-1},"urgency":{"type":"s","data":"CRITICAL"},'
      .. '"stack_tag":{"type":"s","data":""},"urls":{"type":"s","data":"https://example.com"}}]]}',
    'prop paused {"type":"b","data":false}',
    'prop displayedLength {"type":"u","data":1}',
    'prop waitingLength {"type":"u","data":0}',
    'owner {"type":"s","data":[":1.50"]}',
  }, "\n") .. "\n"

  local NOCTALIA_SNAPSHOT = 'uptime 10\nnow 100\nserver {"type":"ssss","data":["noctalia","noctalia-dev","5.8.0","1.2"]}\n'

  -- -------------------------------------------------------------------------
  -- lib/history.luau

  t.case("dunst-history: markup stripping keeps text that only looks like tags", function()
    t.eq(history.stripMarkup("<b>bold</b> &amp; <i>it</i>"), "bold & it")
    t.eq(history.stripMarkup("a<br>b<br/>c"), "a\nb\nc")
    t.eq(history.stripMarkup('<a href="https://x">link</a>'), "link")
    t.eq(history.stripMarkup('<img src="x.png" alt="pic"/> ok'), "pic ok")
    t.eq(history.stripMarkup("I <3 you, a < b > c"), "I <3 you, a < b > c")
    t.eq(history.stripMarkup("&#65;&#x42;&lt;&nbsp;"), "AB< ")
  end)

  t.case("dunst-history: snapshot decoding", function()
    local snap = history.parseSnapshot(FIXTURE, json.decode)
    t.eq(snap.server.name, "dunst")
    t.eq(snap.uptime, 92765.89)
    t.eq(snap.boot, "b1")
    t.eq(snap.props.displayedLength, 1)
    t.eq(snap.props.paused, false)
    local list = history.fromHistory(snap.history, snap.uptime, snap.now)
    t.eq(#list, 2)
    local zen, slack = list[1], list[2]
    t.eq(zen.id, 3, "newest first")
    t.eq(zen.stamp, 92763390085)
    t.eq(zen.appName, "Zen")
    t.eq(slack.summary, "Hello <b>there</b>", "summary is plain text")
    t.eq(slack.body, "Line 1\nsee https://example.com & more")
    t.eq(slack.urgency, "critical")
    t.eq(slack.category, "im.received")
    t.eq(slack.urls[1], "https://example.com")
    t.eq(slack.progress, nil)
    -- 92765.89 s uptime at epoch 1797948425; the notification is 2.53 s older
    t.eq(zen.time, 1797948425 - 2)
    t.eq(slack.time, 1797948425 - 3)
  end)

  t.case("dunst-history: history is ordered by timestamp, not id", function()
    local function raw(id, ts)
      return { id = { type = "i", data = id }, timestamp = { type = "x", data = ts } }
    end
    -- Vesktop's reused id 1458 is older than notify-send's 8
    local rec = { type = "aa{sv}", data = { { raw(7, 100), raw(8, 300), raw(1458, 200), raw(9, 300) } } }
    local list = history.fromHistory(rec, 1000, 2000)
    local ids = {}
    for _, e in ipairs(list) do
      table.insert(ids, e.id)
    end
    t.eq(table.concat(ids, ","), "9,8,1458,7", "newest first; ties fall back to id")
  end)

  t.case("dunst-history: unread count follows timestamps, not ids", function()
    -- dunst reuses an unknown replaces_id as the id: Vesktop's 1458 is older
    -- than notify-send's 8
    local list = { { id = 8, stamp = 300 }, { id = 1458, stamp = 200 }, { id = 7, stamp = 100 } }
    t.eq(history.unseen(list, { boot = "b1", stamp = 200 }, "b1"), 1, "id 8 is newer than the seen 1458")
    t.eq(history.unseen(list, { boot = "b1", stamp = 300 }, "b1"), 0)
    t.eq(history.unseen(list, { boot = "old", stamp = 300 }, "b1"), 3, "a mark from another boot counts as nothing seen")
    t.eq(history.unseen(list, nil, "b1"), 3)
    t.eq(history.unseen({}, { boot = "b1", stamp = 1 }, "b1"), 0)
    t.eq(history.maxStamp(list), 300)
  end)

  t.case("dunst-history: search and day grouping", function()
    local e = { appName = "Slack", summary = "Hello", body = "Deploy FAILED" }
    t.truthy(history.matches(e, "failed"))
    t.truthy(history.matches(e, " slack "))
    t.truthy(history.matches(e, ""))
    t.falsy(history.matches(e, "zen"))
    t.falsy(history.matches(e, "(["), "plain text, not a Lua pattern (no error)")

    local now = os.time({ year = 2026, month = 12, day = 22, hour = 20 })
    t.eq(history.dayLabel(now - 3600, now), "Today")
    t.eq(history.dayLabel(now - 24 * 3600, now), "Yesterday")
    t.eq(history.dayLabel(now - 3 * 24 * 3600, now), os.date("%A", now - 3 * 24 * 3600))
    t.eq(history.dayLabel(os.time({ year = 2026, month = 12, day = 1, hour = 9 }), now), "1 December 2026")
    t.eq(history.dayLabel(nil, now), "Earlier")
    local groups = history.groupByDay({ { time = now - 60 }, { time = now - 120 }, { time = now - 86400 } }, now)
    t.eq(#groups, 2)
    t.eq(#groups[1].entries, 2)
    t.eq(history.relativeText(now - 30, now), "just now")
    t.eq(history.relativeText(now - 300, now), "5 min ago")
    t.eq(history.relativeText(now - 7200, now), "2 h ago")
    t.eq(history.copyText({ summary = "S", body = "" }), "S")
  end)

  t.case("dunst-history: card tooltip lists the rule fields, the exact time and the click hint", function()
    local at = os.time({ year = 2026, month = 12, day = 3, hour = 9, min = 5, sec = 7 })
    local e = { appName = "Slack", time = at, urgency = "critical", category = "im.received",
      stackTag = "", icon = "/tmp/slack.png" }
    t.eq(history.tooltipText(e, false),
      "appname = Slack\nmsg_urgency = critical\ncategory = im.received\nicon = /tmp/slack.png\n"
        .. "Received " .. os.date("%A", at) .. " 3 " .. os.date("%B", at) .. " 2026, 09:05:07\n"
        .. "Click to show again, copy or remove")
    t.eq(history.tooltipText({ appName = "", urgency = "normal", category = "", stackTag = "s1" }, true),
      "appname = \nmsg_urgency = normal\nstack_tag = s1\nClick to collapse",
      "appname and urgency always; empty fields and a missing time left out")
  end)

  t.case("dunst-history: the change feed is not piped through a buffering filter", function()
    local f = assert(io.open(dir .. "/scripts/watch.sh"))
    local src = f:read("a")
    f:close()
    local cmd = src:match("(busctl %-%-user monitor.-)\n%s*printf")
    t.truthy(cmd, "busctl monitor command found")
    t.falsy(cmd:find("|", 1, true), "a filter after busctl block-buffers into the pipe: lines arrive late")
  end)

  -- -------------------------------------------------------------------------
  -- Mocked host

  local function newHost(opts)
    local h = {
      state = {},
      watchers = {},
      runs = {},
      files = {},
      logs = {},
      clock = 1000,
      snapshot = FIXTURE,
      config = {},
      removed = {},
      appIcons = {},
    }
    local noctalia = {
      json = json,
      state = {},
      nowMs = function()
        return h.clock
      end,
      pluginDir = function()
        return dir
      end,
      pluginDataDir = function()
        return "/data"
      end,
      mkdirAll = function()
        return true
      end,
      readFile = function(p)
        return h.files[p]
      end,
      fileExists = function(p)
        return h.files[p] ~= nil
      end,
      removeFile = function(p)
        h.files[p] = nil
        table.insert(h.removed, p)
        return true
      end,
      listDir = function(d)
        local out = {}
        for p in pairs(h.files) do
          local name = p:match("^" .. d:gsub("%p", "%%%0") .. "/([^/]+)$")
          if name then
            table.insert(out, name)
          end
        end
        table.sort(out)
        return out
      end,
      appIconPath = function(name)
        return h.appIcons[name]
      end,
      writeFile = function(p, s)
        h.files[p] = s
        return true
      end,
      log = function(s)
        table.insert(h.logs, s)
      end,
      getConfig = function(k)
        return h.config[k]
      end,
      setUpdateInterval = function() end,
      copyToClipboard = function(text)
        h.clipboard = text
        return true
      end,
      togglePanel = function(id)
        h.toggled = id
      end,
      runStream = function(cmd, onLine)
        if cmd:find("capture.sh", 1, true) then
          h.captureCommand = cmd
          h.capture = onLine
        else
          h.streamCommand = cmd
          h.stream = onLine
        end
        return true
      end,
      runAsync = function(argv, cb)
        table.insert(h.runs, argv)
        local res = { exitCode = 0, stdout = "", stderr = "", timedOut = false }
        if argv[2] == dir .. "/scripts/snapshot.sh" then
          res.stdout = h.snapshot
        elseif argv[1] == "cp" then
          if h.files[argv[3]] ~= nil then
            h.files[argv[4]] = h.files[argv[3]]
          else
            res.exitCode = 1
          end
        end
        if cb then
          h.pending = h.pending or {}
          table.insert(h.pending, function()
            cb(res)
          end)
        end
        return true
      end,
    }
    function noctalia.state.get(k)
      return h.state[k]
    end
    function noctalia.state.set(k, v)
      h.state[k] = v
      for _, fn in ipairs(h.watchers[k] or {}) do
        fn(v)
      end
    end
    function noctalia.state.watch(k, fn)
      h.watchers[k] = h.watchers[k] or {}
      table.insert(h.watchers[k], fn)
    end
    -- runs queued async callbacks (and the ones they queue)
    function h.drain()
      while h.pending and #h.pending > 0 do
        table.remove(h.pending, 1)()
      end
    end
    function h.tick(ms)
      h.clock = h.clock + (ms or 300)
      h.service.update()
      h.drain()
    end
    function h.load(entry, extra)
      local env = setmetatable({
        noctalia = noctalia,
        require = function(name)
          return assert(LIBS[name], name)
        end,
      }, { __index = _G })
      for k, v in pairs(extra or {}) do
        env[k] = v
      end
      -- Luau's compound assignment (x += 1) is not Lua 5.4: rewrite it.
      local f = assert(io.open(dir .. "/" .. entry))
      local src = f:read("a"):gsub("([%w_%.%[%]\"]+) %+= ", "%1 = %1 + "):gsub("([%w_%.%[%]\"]+) %.%.= ", "%1 = %1 .. ")
      f:close()
      assert(load(src, entry, "t", env))()
      return env
    end
    function h.runsOf(prefix)
      local out = {}
      for _, argv in ipairs(h.runs) do
        if table.concat(argv, " "):find(prefix, 1, true) then
          table.insert(out, table.concat(argv, " "))
        end
      end
      return out
    end
    for k, v in pairs(opts or {}) do
      h[k] = v
    end
    h.service = h.load("service.luau")
    return h
  end

  -- UI mock: every ui.X returns a node; the panel's last render is kept.
  local function uiMock(h)
    local ui = setmetatable({}, {
      __index = function(_, kind)
        return function(props, children)
          return { kind = kind, props = props or {}, children = children or {} }
        end
      end,
    })
    local panel = {
      render = function(tree)
        h.tree = tree
      end,
      close = function()
        h.closed = true
      end,
    }
    return ui, panel
  end

  local function find(node, pred, out)
    out = out or {}
    if type(node) ~= "table" then
      return out
    end
    if node.kind ~= nil and pred(node) then
      table.insert(out, node)
    end
    for _, c in ipairs(node.children or {}) do
      find(c, pred, out)
    end
    return out
  end

  local function texts(tree)
    local out = {}
    for _, n in ipairs(find(tree, function(n)
      return n.kind == "label" or n.kind == "button"
    end)) do
      if n.props.text then
        table.insert(out, n.props.text)
      end
    end
    return table.concat(out, "|")
  end

  local function button(tree, text)
    local hits = find(tree, function(n)
      return n.kind == "button" and (n.props.text == text or n.props.tooltip == text)
    end)
    t.truthy(#hits > 0, "button " .. text .. " in " .. texts(tree))
    return hits[1]
  end

  -- -------------------------------------------------------------------------
  -- Service

  t.case("dunst-history service: reads dunst and publishes entries and status", function()
    local h = newHost()
    t.truthy(h.streamCommand:find("scripts/watch.sh", 1, true))
    h.tick()
    local s = h.state.status
    t.eq(s.daemon, "dunst")
    t.eq(s.server, "dunst 1.13.2 (2026-03-18)")
    t.eq(s.displayed, 1)
    t.eq(s.paused, false)
    t.eq(#h.state.entries, 2)
    t.eq(s.unseen, 2, "nothing seen yet")

    h.stream('{"type":"watch_started"}')
    t.eq(h.state.status.watch, "listening")
    local before = #h.runsOf("snapshot.sh")
    h.stream('{"type":"signal","member":"PropertiesChanged"}')
    h.stream('{"type":"signal","member":"NotificationClosed"}')
    h.tick()
    t.eq(#h.runsOf("snapshot.sh"), before + 1, "changes are debounced into one read")
    h.tick(20000)
    t.eq(#h.runsOf("snapshot.sh"), before + 1, "no polling while the feed is up")
  end)

  t.case("dunst-history service: commands call dunst without auto-starting it", function()
    local h = newHost()
    h.tick()
    local function cmd(op, payload)
      h.service.onIpc(op, payload)
      h.drain()
    end
    cmd("pop", "2")
    cmd("remove", "3")
    cmd("clear")
    cmd("toggle-pause")
    cmd("open-url", "https://example.com")
    cmd("open-url", "; rm -rf ~") -- not a URL: ignored
    local calls = h.runsOf("busctl --user --auto-start=no")
    t.eq(calls[1], "busctl --user --auto-start=no call org.freedesktop.Notifications /org/freedesktop/Notifications org.dunstproject.cmd0 NotificationPopHistory u 2")
    t.truthy(calls[2]:find("NotificationRemoveFromHistory u 3", 1, true))
    t.truthy(calls[3]:find("NotificationClearHistory", 1, true))
    t.truthy(calls[4]:find("set-property org.freedesktop.Notifications /org/freedesktop/Notifications org.dunstproject.cmd0 paused b true", 1, true))
    t.eq(#h.runsOf("xdg-open"), 1)
    t.eq(h.runsOf("xdg-open")[1], "xdg-open https://example.com")
  end)

  t.case("dunst-history service: seen ids persist and survive a restart of the plugin", function()
    local h = newHost()
    h.tick()
    h.service.onIpc("seen")
    t.eq(h.state.status.unseen, 0)
    local saved = json.decode(h.files["/data/state.json"])
    t.eq(saved.seenStamp, "92763390085", "a string: survives 32-bit JSON encoders")
    t.eq(saved.seenBoot, "b1")
    -- a new service instance reads it back
    h.service = h.load("service.luau")
    h.tick()
    t.eq(h.state.status.unseen, 0)
    -- a newer notification with a lower id still counts
    h.snapshot = FIXTURE:gsub('"id":{"type":"i","data":3},"timestamp":{"type":"x","data":92763390085}',
      '"id":{"type":"i","data":1},"timestamp":{"type":"x","data":92770000000}')
    h.service.onIpc("refresh")
    h.tick()
    t.eq(h.state.status.unseen, 1)
    -- after a reboot the old mark means nothing
    h.snapshot = FIXTURE:gsub("boot b1", "boot b2")
    h.service.onIpc("refresh")
    h.tick()
    t.eq(h.state.status.unseen, 2)
  end)

  t.case("dunst-history service: the old id-based marker is ignored", function()
    local h0 = newHost()
    h0.files["/data/state.json"] = '{"lastSeen":1458}'
    h0.service = h0.load("service.luau")
    h0.tick()
    t.eq(h0.state.status.unseen, 2)
  end)

  t.case("dunst-history service: another daemon, and switching to dunst", function()
    local h = newHost()
    h.snapshot = NOCTALIA_SNAPSHOT
    h.tick()
    t.eq(h.state.status.daemon, "other")
    t.eq(h.state.status.server, "noctalia")
    t.eq(#h.state.entries, 0)

    h.service.onIpc("use-dunst")
    t.eq(h.state.status.switching, true)
    h.snapshot = FIXTURE
    h.drain()
    t.eq(h.runsOf("config-set")[1], "noctalia msg config-set notification.enable_daemon false")
    t.truthy(h.runsOf("systemctl --user start dunst.service")[1])
    h.tick(0)
    t.eq(h.state.status.switching, nil)
    t.eq(h.state.status.daemon, "dunst")

    h.snapshot = "uptime 1\nnow 2\n" -- nothing owns the name
    h.service.onIpc("refresh")
    h.tick()
    t.eq(h.state.status.daemon, "none")
  end)

  t.case("dunst-history service: polls while the change feed is down", function()
    local h = newHost()
    h.tick()
    h.stream('{"type":"watch_error","error":"busctl not found"}')
    h.drain()
    local before = #h.runsOf("snapshot.sh")
    h.tick(16000)
    t.eq(#h.runsOf("snapshot.sh"), before + 1)
    t.eq(h.state.status.watch, "error")
  end)

  -- -------------------------------------------------------------------------
  -- Panel

  t.case("dunst-history panel: lists, searches, expands and acts", function()
    local h = newHost()
    local ui, panel = uiMock(h)
    local p = h.load("panel.luau", { ui = ui, panel = panel })
    h.tick()
    p.onOpen({})
    h.drain()
    t.eq(h.state.status.unseen, 0, "opening the panel marks the history seen")
    local all = texts(h.tree)
    t.truthy(all:find("Notifications|2 notifications · 1 on screen", 1, true), all)
    t.truthy(all:find("Zen", 1, true) and all:find("Hello <b>there</b>", 1, true), all)
    t.falsy(all:find("Show again", 1, true), "collapsed")

    -- search
    local input = find(h.tree, function(n)
      return n.kind == "input"
    end)[1]
    input.props.onChange("slack")
    all = texts(h.tree)
    t.truthy(all:find("Slack", 1, true))
    t.falsy(all:find("Zen", 1, true), "filtered out")
    input.props.onChange("nothing-like-this")
    t.truthy(texts(h.tree):find("Nothing matches", 1, true))
    input.props.onChange("")

    -- expand the Slack card and use its buttons
    local cards = find(h.tree, function(n)
      return n.kind == "row" and n.props.onClick ~= nil and n.props.tooltip ~= nil
    end)
    t.eq(#cards, 2)
    cards[2].props.onClick()
    button(h.tree, "Copy").props.onClick()
    t.eq(h.clipboard, "Hello <b>there</b>\nLine 1\nsee https://example.com & more")
    button(h.tree, "Open link").props.onClick()
    button(h.tree, "Show again").props.onClick()
    button(h.tree, "Remove from history").props.onClick()
    h.drain()
    t.eq(#h.runsOf("xdg-open https://example.com"), 1)
    t.eq(#h.runsOf("NotificationPopHistory u 2"), 1)
    t.eq(#h.runsOf("NotificationRemoveFromHistory u 2"), 1)

    -- clear needs two clicks
    button(h.tree, "Clear history").props.onClick()
    h.drain()
    t.eq(#h.runsOf("NotificationClearHistory"), 0)
    button(h.tree, "Click again to clear the whole history").props.onClick()
    h.drain()
    t.eq(#h.runsOf("NotificationClearHistory"), 1)
  end)

  t.case("dunst-history panel: notification cards have a hover tooltip", function()
    local h = newHost()
    local ui, panel = uiMock(h)
    local p = h.load("panel.luau", { ui = ui, panel = panel })
    h.tick()
    p.onOpen({})
    h.drain()
    local function cards()
      return find(h.tree, function(n)
        return n.kind == "row" and n.props.onClick ~= nil and n.props.tooltip ~= nil
      end)
    end
    local list = cards()
    t.truthy(#list > 0)
    for _, c in ipairs(list) do
      t.truthy(c.props.tooltip:find("^appname = "), c.props.tooltip)
      t.truthy(c.props.tooltip:find("\nmsg_urgency = ", 1, true), c.props.tooltip)
      t.truthy(c.props.tooltip:find("\nReceived ", 1, true), c.props.tooltip)
      t.truthy(c.props.tooltip:find("Click to show again", 1, true), c.props.tooltip)
    end
    list[1].props.onClick()
    t.truthy(cards()[1].props.tooltip:find("Click to collapse$"), "expanded card says how to collapse it")
  end)

  t.case("dunst-history panel: unread cards keep a primary border while the panel is open", function()
    local h = newHost()
    local ui, panel = uiMock(h)
    local p = h.load("panel.luau", { ui = ui, panel = panel })
    local function bordered()
      local out = {}
      for _, c in ipairs(find(h.tree, function(n)
        return n.kind == "row" and n.props.onClick ~= nil and n.props.tooltip ~= nil
      end)) do
        local name = c.children[2].children[1].children[1].props.text
        if c.props.border ~= nil then
          t.eq(c.props.border, "primary")
          t.eq(c.props.borderWidth, 2)
          table.insert(out, name)
        end
      end
      return table.concat(out, ",")
    end
    h.tick()
    -- Slack (older) was seen before; Zen (newer) was not
    h.service.onIpc("seen")
    h.drain()
    h.snapshot = FIXTURE:gsub('"id":{"type":"i","data":3},"timestamp":{"type":"x","data":92763390085}',
      '"id":{"type":"i","data":3},"timestamp":{"type":"x","data":92770000000}')
    h.service.onIpc("refresh")
    h.tick()
    t.eq(h.state.status.unseen, 1)

    p.onOpen({})
    h.drain()
    t.eq(h.state.status.unseen, 0, "opening marks the history seen")
    t.eq(bordered(), "Zen", "but the card that was unread keeps its border")
    -- re-renders (search, expanding) keep it
    find(h.tree, function(n)
      return n.kind == "input"
    end)[1].props.onChange("")
    t.eq(bordered(), "Zen")

    p.onClose()
    p.onOpen({})
    h.drain()
    t.eq(bordered(), "", "seen on the next opening")
  end)

  t.case("dunst-history panel: banner when dunst is not the daemon", function()
    local h = newHost()
    h.snapshot = NOCTALIA_SNAPSHOT
    local ui, panel = uiMock(h)
    local p = h.load("panel.luau", { ui = ui, panel = panel })
    h.tick()
    p.onOpen({})
    h.drain()
    local all = texts(h.tree)
    t.truthy(all:find("noctalia is the notification daemon, not dunst", 1, true), all)
    button(h.tree, "Switch to dunst").props.onClick()
    h.drain()
    t.eq(#h.runsOf("config-set notification.enable_daemon false"), 1)
  end)

  -- -------------------------------------------------------------------------
  -- Widget

  t.case("dunst-history widget: unread count, pause and daemon state", function()
    local h = newHost()
    local w = {}
    local barWidget = {
      setGlyph = function(g)
        w.glyph = g
      end,
      setText = function(s)
        w.text = s
      end,
      setTooltip = function(s)
        w.tip = s
      end,
      setGlyphColor = function(c)
        w.color = c
      end,
    }
    local widget = h.load("widget.luau", { barWidget = barWidget })
    h.tick()
    t.eq(w.glyph, "bell")
    t.eq(w.text, "2")
    t.eq(w.color, "primary", "unread highlights the bell")
    h.config.highlight_unread = false
    h.service.onIpc("refresh")
    h.tick()
    t.eq(w.color, "on_surface", "option off: the widget's own color")
    h.config.highlight_unread = nil
    h.service.onIpc("seen")
    h.drain()
    t.eq(w.color, "on_surface", "nothing unread")
    t.eq(w.text, "")
    h.service.onIpc("pop", "2") -- any change brings a re-read
    h.files["/data/state.json"] = nil
    h.service = h.load("service.luau") -- forget the mark: 2 unread again
    h.tick()
    t.eq(w.text, "2")
    h.config.show_count = false
    h.service.onIpc("refresh")
    h.tick()
    t.eq(w.text, "")
    h.snapshot = FIXTURE:gsub('prop paused {"type":"b","data":false}', 'prop paused {"type":"b","data":true}')
    h.service.onIpc("refresh")
    h.tick()
    t.eq(w.glyph, "bell-off")
    widget.onRightClick()
    h.drain()
    t.truthy(h.runsOf("paused b false")[1], "right click resumes")
    widget.onClick()
    t.eq(h.toggled, "paddy/dunst-history:history")
    h.snapshot = NOCTALIA_SNAPSHOT
    h.service.onIpc("refresh")
    h.tick()
    t.eq(w.glyph, "bell-exclamation")
  end)
  -- -------------------------------------------------------------------------
  -- Kept images: lib/png.luau, lib/capture.luau and the service's capture

  -- Reads a PNG back: signature, IHDR size and the chunk CRCs.
  local function readPng(bytes)
    t.eq(bytes:sub(1, 8), "\137PNG\r\n\26\n", "signature")
    local pos, info = 9, {}
    local function u32(i)
      local a, b, c, d = bytes:byte(i, i + 3)
      return ((a * 256 + b) * 256 + c) * 256 + d
    end
    while pos <= #bytes do
      local len, kind = u32(pos), bytes:sub(pos + 4, pos + 7)
      local data = bytes:sub(pos + 8, pos + 7 + len)
      t.eq(u32(pos + 8 + len), png.crc32(kind .. data), kind .. " CRC")
      if kind == "IHDR" then
        info.width, info.height = u32(pos + 8), u32(pos + 12)
      elseif kind == "IDAT" then
        info.idat = (info.idat or "") .. data
      end
      table.insert(info, kind)
      pos = pos + 12 + len
    end
    return info
  end

  -- Pixels of a stored-blocks zlib stream (what png.encode writes).
  local function inflateStored(z)
    local out, pos = {}, 3
    repeat
      local final = z:byte(pos)
      local n = z:byte(pos + 1) + z:byte(pos + 2) * 256
      table.insert(out, z:sub(pos + 5, pos + 4 + n))
      pos = pos + 5 + n
    until final == 1
    return table.concat(out)
  end

  t.case("dunst-history png: checksums", function()
    t.eq(png.crc32("IEND"), 0xAE426082)
    t.eq(png.crc32("123456789"), 0xCBF43926)
    t.eq(png.adler32("Wikipedia"), 0x11E60398)
  end)

  t.case("dunst-history png: an image-data hint becomes a valid RGBA PNG", function()
    -- the 2x2 image of a real Notify call (red, green, blue, transparent white)
    local bytes = png.fromHint({ 2, 2, 8, true, 8, 4, { 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 0 } })
    local info = readPng(bytes)
    t.eq(table.concat(info, ","), "IHDR,IDAT,IEND")
    t.eq(info.width, 2)
    t.eq(info.height, 2)
    local raw = inflateStored(info.idat)
    t.eq(png.adler32(raw), (((info.idat:byte(-4) * 256 + info.idat:byte(-3)) * 256 + info.idat:byte(-2)) * 256 + info.idat:byte(-1)))
    t.eq(table.concat({ raw:byte(1, -1) }, ","), "0,255,0,0,255,0,255,0,255,0,0,0,255,255,0,0,0,0", "fully transparent: no color")
  end)

  t.case("dunst-history png: large images are scaled down, RGB rows may be padded", function()
    t.eq(select(1, png.fitSize(200, 300)), 85)
    t.eq(select(2, png.fitSize(200, 300)), 128)
    t.eq(select(1, png.fitSize(64, 32)), 64, "small images keep their size")
    -- 300x200 RGB, rowstride padded to 904; left half red, right half blue
    local w, h, stride = 300, 200, 904
    local bytes = {}
    for y = 0, h - 1 do
      for x = 0, w - 1 do
        local i = y * stride + x * 3
        bytes[i + 1], bytes[i + 2], bytes[i + 3] = x < 150 and 255 or 0, 0, x < 150 and 0 or 255
      end
      for i = y * stride + w * 3 + 1, (y + 1) * stride do
        bytes[i] = 7
      end
    end
    local ow, oh, rgba = png.fromImageData({ w, h, stride, false, 8, 3, bytes })
    t.eq(ow, 128)
    t.eq(oh, 85)
    t.eq(table.concat({ rgba[1], rgba[2], rgba[3], rgba[4] }, ","), "255,0,0,255", "top left")
    local last = #rgba - 3
    t.eq(table.concat({ rgba[last], rgba[last + 1], rgba[last + 2], rgba[last + 3] }, ","), "0,0,255,255", "bottom right")
    local info = readPng(png.encode(ow, oh, rgba))
    t.eq(info.width, 128)
    t.eq(#inflateStored(info.idat), (128 * 4 + 1) * 85, "spans more than one stored block")
  end)

  t.case("dunst-history png: transparent pixels do not darken their neighbours", function()
    -- 2x1 -> 1x1: opaque red next to transparent black
    local w, h, rgba = png.fromImageData({ 2, 1, 8, true, 8, 4, { 255, 0, 0, 255, 0, 0, 0, 0 } }, 1)
    t.eq(w, 1)
    t.eq(h, 1)
    t.eq(table.concat(rgba, ","), "255,0,0,128")
  end)

  t.case("dunst-history png: malformed hints are refused", function()
    t.eq(select(2, png.fromHint({ 2, 2, 8, true, 8, 4, { 1, 2, 3 } })), "image data too short")
    t.eq(select(2, png.fromHint({ 2, 2, 8, true, 16, 4, {} })), "unsupported image format")
    t.eq(select(2, png.fromHint("x")), "not an image")
  end)

  -- Real busctl --json=short monitor lines (dunst 1.13.2): a Notify call with
  -- an image-data hint, and dunst's reply to another call.
  local NOTIFY_LINE = '{"type":"method_call","endian":"l","flags":0,"version":1,"cookie":3,"timestamp-realtime":1798208513594955,'
    .. '"sender":":1.17394","destination":"org.freedesktop.Notifications","path":"/org/freedesktop/Notifications",'
    .. '"interface":"org.freedesktop.Notifications","member":"Notify","payload":{"type":"susssasa{sv}i","data":["probe",0,"",'
    .. '"image-data probe","test from claude",[],{"image-data":{"type":"(iiibiiay)","data":[2,2,8,true,8,4,'
    .. '[255,0,0,255,0,255,0,255,0,0,255,255,255,255,255,255]]}},2000]}}'
  local REPLY_LINE = '{"type":"method_return","endian":"l","flags":1,"version":1,"cookie":985,"reply_cookie":9,'
    .. '"timestamp-realtime":1798209564499980,"sender":":1.16331","destination":":1.17483","payload":{"type":"u","data":[62]}}'

  -- in busctl's key order ("type" before "data"), as lib/capture.luau expects
  local function notifyLine(sender, cookie, appIcon, hints)
    if type(hints) == "table" then
      hints = next(hints) == nil and "{}" or json.encode(hints)
    end
    return '{"type":"method_call","cookie":' .. cookie .. ',"sender":"' .. sender .. '","member":"Notify",'
      .. '"destination":"org.freedesktop.Notifications","payload":{"type":"susssasa{sv}i","data":["app",0,'
      .. json.encode(appIcon or "") .. ',"s","b",[],' .. (hints or "{}") .. ',-1]}}'
  end

  local function imageHint(w, h, stride, bytes, name)
    return '{"' .. (name or "image-data") .. '":{"type":"(iiibiiay)","data":[' .. w .. "," .. h .. "," .. stride
      .. ',true,8,4,[' .. table.concat(bytes, ",") .. "]]}}"
  end

  local function replyLine(dest, cookie, id, sender)
    return json.encode({
      type = "method_return", cookie = 900, reply_cookie = cookie, sender = sender or ":1.50", destination = dest,
      payload = { type = "u", data = { id } },
    })
  end

  t.case("dunst-history capture: decodes Notify calls and dunst's replies", function()
    t.truthy(capture.wanted(NOTIFY_LINE))
    t.truthy(capture.wanted(REPLY_LINE))
    t.falsy(capture.wanted('{"type":"method_return","sender":":1.16331","payload":{"type":"aa{sv}","data":[[' .. string.rep(" ", 2000) .. ']]}}'),
      "the history list is not decoded")
    local call = capture.parseRecord(json.decode(NOTIFY_LINE))
    t.eq(call.kind, "call")
    t.eq(call.key, ":1.17394#3")
    t.eq(call.image.kind, "data")
    t.eq(call.image.data[1], 2)
    local reply = capture.parseRecord(json.decode(REPLY_LINE))
    t.eq(reply.kind, "reply")
    t.eq(reply.key, ":1.17483#9")
    t.eq(reply.id, 62)
    t.eq(reply.owner, ":1.16331")
  end)

  t.case("dunst-history capture: picks the image the way dunst does", function()
    local data = { type = "(iiibiiay)", data = { 1, 1, 4, true, 8, 4, { 0, 0, 0, 0 } } }
    t.eq(capture.pickImage("/a.png", { ["image-data"] = data }).kind, "data", "image-data first")
    t.eq(capture.pickImage("/a.png", { ["image-path"] = { type = "s", data = "file:///tmp/b%20c.png" } }).path, "/tmp/b c.png")
    t.eq(capture.pickImage("/a.png", { ["image-path"] = { type = "s", data = "dialog-information" } }), nil,
      "an icon name in image-path still beats app_icon (dunst's history resolves it)")
    t.eq(capture.pickImage("/a.png", {}).path, "/a.png")
    t.eq(capture.pickImage("file://localhost/a.png", {}).path, "/a.png")
    t.eq(capture.pickImage("file://other/a.png", {}), nil)
    t.eq(capture.pickImage("firefox", {}), nil, "icon names are left to dunst")
    t.eq(capture.pickImage("", { icon_data = data }).kind, "data", "deprecated icon_data last")
    t.eq(capture.extension("/x/y.JPG"), "jpg")
    t.eq(capture.extension("/x/y"), "png")
  end)

  t.case("dunst-history capture: which kept images are dropped", function()
    local now = 100000
    local index = {
      ["1"] = { file = "a", owner = "b/:1.5", at = now },
      ["2"] = { file = "b", owner = "b/:1.50", at = now - 10 },
      ["3"] = { file = "c", owner = "b/:1.50", at = now - capture.KEEP_UNLISTED_S - 1 },
      ["4"] = { file = "d", owner = "b/:1.50", at = now - capture.KEEP_UNLISTED_S - 1 },
    }
    local drop = capture.stale(index, "b/:1.50", { [4] = true }, now)
    t.eq(table.concat(drop, ","), "1,3", "another dunst; long gone from the history")
    t.eq(#capture.stale(index, nil, {}, now), 2, "owner unknown: only age counts")
  end)

  local function rawEntry(id, ts, icon)
    return string.format('{"id":{"type":"i","data":%d},"timestamp":{"type":"x","data":%d},"appname":{"type":"s","data":"Zen"},'
      .. '"icon_path":{"type":"s","data":"%s"}}', id, ts, icon or "")
  end

  local function snapshotWith(list, ownerName)
    return "uptime 92765.89\nboot b1\nnow 1797948425\n"
      .. 'server {"type":"ssss","data":["dunst","knopwob","1.13.2","1.2"]}\n'
      .. 'history {"type":"aa{sv}","data":[[' .. table.concat(list, ",") .. "]]}\n"
      .. 'owner {"type":"s","data":["' .. (ownerName or ":1.50") .. '"]}\n'
  end

  local function imageFiles(h)
    local out = {}
    for p in pairs(h.files) do
      if p:match("^/data/images/.*%.png$") or p:match("^/data/images/.*%.jpg$") then
        table.insert(out, p)
      end
    end
    table.sort(out)
    return out
  end

  t.case("dunst-history service: keeps a notification's pixels and shows them once it is in the history", function()
    local h = newHost({ appIcons = { Zen = "/usr/share/icons/zen.png" } })
    h.snapshot = snapshotWith({})
    h.tick()
    t.truthy(h.captureCommand:find("capture.sh", 1, true))
    h.capture('{"type":"capture_started"}')
    t.eq(h.state.status.capture, "listening")
    h.capture(notifyLine(":1.9", 4, "", imageHint(2, 2, 8, { 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255 })))
    h.capture(replyLine(":1.8", 4, 7)) -- another caller's serial 4: not this one
    t.eq(#imageFiles(h), 0)
    h.capture(replyLine(":1.9", 4, 7))
    t.eq(#imageFiles(h), 0, "converted on the next update")
    h.tick()
    local files = imageFiles(h)
    t.eq(#files, 1)
    t.truthy(files[1]:match("^/data/images/7%-"), files[1])
    t.eq(readPng(h.files[files[1]]).width, 2)
    -- the notification closes and enters the history
    h.snapshot = snapshotWith({ rawEntry(7, 92763390085), rawEntry(6, 92763000000) })
    h.service.onIpc("refresh")
    h.tick()
    local e7, e6 = h.state.entries[1], h.state.entries[2]
    t.eq(e7.id, 7)
    t.eq(e7.image, files[1])
    t.eq(e7.appIcon, "/usr/share/icons/zen.png")
    t.eq(e6.image, nil, "nothing kept for 6")
    t.eq(e6.appIcon, "/usr/share/icons/zen.png")
    -- the index survives a restart of the plugin
    h.service = h.load("service.luau")
    h.tick()
    t.eq(h.state.entries[1].image, files[1])
  end)

  t.case("dunst-history service: copies image files before their sender deletes them", function()
    local h = newHost()
    h.snapshot = snapshotWith({})
    h.tick()
    h.files["/tmp/org.chromium.Chromium.scoped_dir.x/icon.png"] = "PNGDATA"
    h.capture(notifyLine(":1.9", 5, "", { ["image-path"] = { type = "s", data = "/tmp/org.chromium.Chromium.scoped_dir.x/icon.png" } }))
    h.capture(replyLine(":1.9", 5, 8))
    h.drain()
    h.files["/tmp/org.chromium.Chromium.scoped_dir.x/icon.png"] = nil -- Chromium cleans up
    local files = imageFiles(h)
    t.eq(#files, 1)
    t.eq(h.files[files[1]], "PNGDATA")
    h.snapshot = snapshotWith({ rawEntry(8, 92763390085, "/tmp/org.chromium.Chromium.scoped_dir.x/icon.png") })
    h.service.onIpc("refresh")
    h.tick()
    t.eq(h.state.entries[1].image, files[1])
    t.eq(h.state.entries[1].icon, "/tmp/org.chromium.Chromium.scoped_dir.x/icon.png", "the rule field is unchanged")
  end)

  t.case("dunst-history service: falls back to dunst's icon_path while that file exists", function()
    local h = newHost()
    h.files["/usr/share/icons/dialog.svg"] = "<svg/>"
    h.snapshot = snapshotWith({ rawEntry(3, 30, "/usr/share/icons/dialog.svg"), rawEntry(2, 20, "/tmp/gone.png") })
    h.tick()
    t.eq(h.state.entries[1].image, "/usr/share/icons/dialog.svg")
    t.eq(h.state.entries[2].image, nil)
  end)

  t.case("dunst-history service: a replacing notification without an image drops the old one", function()
    local h = newHost()
    h.snapshot = snapshotWith({})
    h.tick()
    local hint = imageHint(1, 1, 4, { 1, 2, 3, 255 })
    h.capture(notifyLine(":1.9", 1, "", hint))
    h.capture(replyLine(":1.9", 1, 9))
    h.tick()
    t.eq(#imageFiles(h), 1)
    h.capture(notifyLine(":1.9", 2, "", hint))
    h.capture(replyLine(":1.9", 2, 9))
    h.tick()
    t.eq(#imageFiles(h), 1, "replaced, not added")
    h.capture(notifyLine(":1.9", 3, "", {}))
    h.capture(replyLine(":1.9", 3, 9))
    t.eq(#imageFiles(h), 0)
    -- a call that never got its reply is forgotten
    h.capture(notifyLine(":1.9", 4, "", hint))
    h.tick(capture.PENDING_MS + 1)
    h.capture(replyLine(":1.9", 4, 9))
    t.eq(#imageFiles(h), 0)
  end)

  t.case("dunst-history service: images of an earlier dunst are dropped, stray files removed", function()
    local h = newHost()
    h.snapshot = snapshotWith({})
    h.tick()
    local hint = imageHint(1, 1, 4, { 1, 2, 3, 255 })
    h.capture(notifyLine(":1.9", 1, "", hint))
    h.capture(replyLine(":1.9", 1, 3))
    h.tick()
    t.eq(#imageFiles(h), 1)
    h.files["/data/images/99-1-1.png"] = "stray"
    h.service = h.load("service.luau")
    t.eq(h.files["/data/images/99-1-1.png"], nil, "not in the index")
    t.eq(#imageFiles(h), 1)
    -- dunst restarted: new bus name, ids start over
    h.snapshot = snapshotWith({ rawEntry(3, 30) }, ":1.77")
    h.tick()
    t.eq(#imageFiles(h), 0)
    t.eq(h.state.entries[1].image, nil, "id 3 of the new dunst is another notification")
  end)
  t.case("dunst-history panel: cards show the kept image, else the app icon, else a bell", function()
    local h = newHost({ appIcons = { Slack = "/icons/slack.svg" } })
    h.files["/data/images/3-1-1.png"] = "png"
    h.files["/data/images/index.json"] = json.encode({ ["3"] = { file = "/data/images/3-1-1.png", owner = "b1/:1.50", at = os.time() } })
    h.service = h.load("service.luau")
    local ui, panel = uiMock(h)
    local p = h.load("panel.luau", { ui = ui, panel = panel })
    h.tick()
    p.onOpen({})
    h.drain()
    local cards = find(h.tree, function(n)
      return n.kind == "row" and n.props.onClick ~= nil and n.props.tooltip ~= nil
    end)
    t.eq(#cards, 2)
    local zen, slack = cards[1].children[1], cards[2].children[1]
    t.eq(zen.kind, "image")
    t.eq(zen.props.path, "/data/images/3-1-1.png")
    t.eq(zen.props.fit, "cover")
    t.eq(slack.kind, "image")
    t.eq(slack.props.path, "/icons/slack.svg")
    h.appIcons = {}
    h.service = h.load("service.luau")
    h.files["/data/images/index.json"] = nil
    h.service = h.load("service.luau")
    h.tick()
    local bell = find(h.tree, function(n)
      return n.kind == "row" and n.props.onClick ~= nil and n.props.tooltip ~= nil
    end)[2].children[1]
    t.eq(bell.kind, "column")
    t.eq(bell.children[1].props.name, "bell")
  end)
  t.case("dunst-history service: large images come through a spool file", function()
    local h = newHost()
    h.files["/data/spool/notify-1-1-9.json"] = "left over"
    h.service = h.load("service.luau")
    t.eq(h.files["/data/spool/notify-1-1-9.json"], nil, "the spool is emptied on start")
    t.truthy(h.captureCommand:find("'/data/spool'", 1, true), h.captureCommand)
    h.snapshot = snapshotWith({})
    h.tick()
    local hint = imageHint(1, 1, 4, { 1, 2, 3, 255 })
    h.files["/data/spool/notify-1-1-1.json"] = notifyLine(":1.9", 6, "", hint) .. "\n"
    h.capture('{"type":"capture_file","path":"/data/spool/notify-1-1-1.json"}')
    t.eq(h.files["/data/spool/notify-1-1-1.json"], nil, "read once, then removed")
    h.capture(replyLine(":1.9", 6, 11))
    h.tick()
    t.eq(#imageFiles(h), 1)
    -- paths outside the spool are not read
    h.files["/home/u/.ssh/id"] = notifyLine(":1.9", 7, "", hint)
    h.capture('{"type":"capture_file","path":"/home/u/.ssh/id"}')
    h.capture('{"type":"capture_file","path":"/data/spool/../../home/u/.ssh/id"}')
    h.capture(replyLine(":1.9", 7, 12))
    h.tick()
    t.eq(#imageFiles(h), 1)
    t.truthy(h.files["/home/u/.ssh/id"] ~= nil)
  end)

  t.case("dunst-history capture.sh: long lines go to a file, and awk flushes every line", function()
    local f = assert(io.open(dir .. "/scripts/capture.sh"))
    local src = f:read("a")
    f:close()
    t.truthy(src:find("fflush()", 1, true), "awk flushes")
    t.truthy(src:find("length($0) <= 16384", 1, true))
  end)
  t.case("dunst-history capture: pixel bytes are cut out before decoding", function()
    local line = notifyLine(":1.9", 3, "", '{"icon_data":{"type":"(iiibiiay)","data":[1,1,4,false,8,4,[9,8,7,6]]},'
      .. '"image-data":{"type":"(iiibiiay)","data":[2,1,8,true,8,4,[1,2,3,4,5,6,7,8]]},'
      .. '"x-text":{"type":"s","data":"\\"(iiibiiay)\\",\\"data\\":[1"}}')
    local stripped, texts = capture.stripBytes(line)
    t.eq(#texts, 2)
    t.eq(texts[1], "9,8,7,6")
    t.eq(texts[2], "1,2,3,4,5,6,7,8")
    t.falsy(stripped:find("5,6,7,8", 1, true))
    local rec = capture.parseRecord(json.decode(stripped))
    t.eq(rec.image.kind, "data")
    t.eq(rec.image.data[1], 2, "image-data, not the deprecated icon_data")
    t.eq(capture.bytesRef(rec.image.data[7]), 2)
    local same, none = capture.stripBytes(REPLY_LINE)
    t.eq(same, REPLY_LINE)
    t.eq(#none, 0)
  end)

  t.case("dunst-history png: a job works in slices and decodes the bytes text in pieces", function()
    local saved = png.PARSE_SLICE
    png.PARSE_SLICE = 50 -- many slices
    local w, h = 40, 30
    local bytes = {}
    for i = 1, w * h do
      bytes[#bytes + 1], bytes[#bytes + 2], bytes[#bytes + 3], bytes[#bytes + 4] = i % 256, 7, 200, 255
    end
    local job = assert(png.newJob({ w, h, w * 4, true, 8, 4, "@bytes:1" }, table.concat(bytes, ","), json.decode, 20))
    local steps, result = 0, nil
    repeat
      steps = steps + 1
      result = job:advance()
    until result ~= nil
    png.PARSE_SLICE = saved
    t.truthy(steps > 50, "many small steps: " .. steps)
    local whole = png.fromHint({ w, h, w * 4, true, 8, 4, bytes }, 20)
    t.eq(result, whole, "same file as converting at once")
    t.eq(readPng(result).width, 20)
    t.eq(readPng(result).height, 15)
    local short = assert(png.newJob({ 2, 2, 8, true, 8, 4, "@bytes:1" }, "1,2,3", json.decode))
    t.eq(select(2, short:step()), "image data too short")
  end)

  t.case("dunst-history service: a large image is converted over several updates", function()
    local h = newHost()
    h.snapshot = snapshotWith({})
    h.tick()
    local bytes = {}
    for i = 1, 64 * 64 * 4 do
      bytes[i] = i % 256
    end
    local clock, calls = os.clock, 0
    -- each os.clock() call advances 1 ms: a slice is a handful of steps
    os.clock = function()
      calls = calls + 1
      return calls / 1000
    end
    local ok, err = pcall(function()
      h.capture(notifyLine(":1.9", 8, "", imageHint(64, 64, 256, bytes)))
      h.capture(replyLine(":1.9", 8, 21))
      local ticks = 0
      while #imageFiles(h) == 0 and ticks < 500 do
        h.tick(30)
        ticks = ticks + 1
      end
      t.truthy(ticks > 3, "spread over updates: " .. ticks)
      t.eq(#imageFiles(h), 1)
    end)
    os.clock = clock
    assert(ok, err)
  end)
end
