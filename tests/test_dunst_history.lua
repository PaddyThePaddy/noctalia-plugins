-- Dunst History: lib/history.luau, and the service, panel and widget run
-- against a mocked host. The snapshot fixture is real scripts/snapshot.sh
-- output from dunst 1.13.2.
return function(t)
  local root = ROOT or "."
  local dir = root .. "/dunst-history"
  local json = dofile(root .. "/tests/json.lua")
  local history = assert(loadfile(dir .. "/lib/history.luau"))()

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

  local function newHost()
    local h = {
      state = {},
      watchers = {},
      runs = {},
      files = {},
      logs = {},
      clock = 1000,
      snapshot = FIXTURE,
      config = {},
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
        h.streamCommand = cmd
        h.stream = onLine
        return true
      end,
      runAsync = function(argv, cb)
        table.insert(h.runs, argv)
        local res = { exitCode = 0, stdout = "", stderr = "", timedOut = false }
        if argv[2] == dir .. "/scripts/snapshot.sh" then
          res.stdout = h.snapshot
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
          t.eq(name, "./lib/history.luau")
          return history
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
      return n.kind == "column" and n.props.onClick ~= nil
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
        return n.kind == "column" and n.props.onClick ~= nil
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
        return n.kind == "column" and n.props.onClick ~= nil
      end)) do
        local name = c.children[1].children[1].props.text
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
end
