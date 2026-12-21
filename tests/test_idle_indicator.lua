-- Idle Indicator: swayidle timeout discovery (lib/swayidle.luau) and the bar
-- widget run against a mocked host.
return function(t)
  local root = ROOT or "."
  local dir = root .. "/idle-indicator"
  local swayidle = assert(loadfile(dir .. "/lib/swayidle.luau"))()

  local function list(l)
    return table.concat(l, ",")
  end

  -- -------------------------------------------------------------------------
  -- lib/swayidle.luau

  t.case("swayidle: splitArgs handles quotes and escapes", function()
    local w = swayidle.splitArgs([[timeout 300 'niri msg action power-off-monitors' resume "echo \"hi\"" a\ b]])
    t.eq(#w, 6)
    t.eq(w[3], "niri msg action power-off-monitors")
    t.eq(w[5], 'echo "hi"')
    t.eq(w[6], "a b")
    t.eq(list(swayidle.splitArgs("  '' x ")), ",x", "empty quoted word kept")
  end)

  t.case("swayidle: config timeouts", function()
    local text = table.concat({
      "# comment",
      "timeout 300 'niri msg action power-off-monitors'",
      "timeout 300 'openrgb -m off;' resume 'openrgb -m Breathing -c random -s 1;'",
      "",
      "  timeout 30 'touch /tmp/idle-hint' resume 'rm /tmp/idle-hint'",
      "timeout 120 'notify-send -u low -e \"System Idle for over 2m\"'",
      "before-sleep 'swaylock -f'",
      "idlehint 600",
      "timeout 0 'ignored'",
      "timeout abc 'ignored'",
    }, "\n")
    local got = swayidle.configTimeouts(text)
    t.eq(list(got), "300,300,30,120")
    t.eq(swayidle.shortest(got), 30)
    t.eq(swayidle.shortest({}), nil)
  end)

  t.case("swayidle: argv options and events", function()
    local p = swayidle.parseArgv({ "/usr/bin/swayidle", "-w", "-C", "/etc/si.conf", "timeout", "600", "swaylock -f",
      "resume", "x", "before-sleep", "swaylock", "timeout", "90", "y" })
    t.eq(p.configPath, "/etc/si.conf")
    t.eq(list(swayidle.eventTimeouts(p.events)), "600,90")

    local q = swayidle.parseArgv({ "swayidle", "-dwC~/x", "-S", "seat0", "timeout", "5", "z" })
    t.eq(q.configPath, "~/x", "-C glued to other flags")
    t.eq(list(swayidle.eventTimeouts(q.events)), "5")
  end)

  t.case("swayidle: decodeProcs unescapes arguments", function()
    local procs = swayidle.decodeProcs(table.concat({
      "pid 42",
      "cwd /home/u",
      "env HOME=/home/u",
      "env XDG_CONFIG_HOME=/cfg",
      "arg swayidle",
      "arg timeout",
      "arg 60",
      "arg echo a\\nb \\\\n",
      "pid 43",
      "arg swayidle",
      "",
    }, "\n"))
    t.eq(#procs, 2)
    t.eq(procs[1].cwd, "/home/u")
    t.eq(procs[1].env.XDG_CONFIG_HOME, "/cfg")
    t.eq(procs[1].argv[4], "echo a\nb \\n")
    t.eq(#procs[2].argv, 1)
  end)

  t.case("swayidle: config lookup order", function()
    t.eq(list(swayidle.configCandidates(nil, { HOME = "/h" }, nil)), "/h/.config/swayidle/config,/h/.swayidle/config")
    t.eq(list(swayidle.configCandidates(nil, { HOME = "/h", XDG_CONFIG_HOME = "/x" }, nil)), "/x/swayidle/config,/h/.swayidle/config")
    t.eq(list(swayidle.configCandidates("rel.conf", { HOME = "/h" }, "/w")), "/w/rel.conf")
  end)

  t.case("swayidle: collect merges arguments and config", function()
    local files = {
      ["/h/.config/swayidle/config"] = "timeout 300 'a'\ntimeout 120 'b'\n",
      ["/h/.swayidle/config"] = "timeout 5 'never read: first candidate wins'\n",
      ["/etc/other"] = "timeout 45 'c'\n",
    }
    local function readFile(p)
      return files[p]
    end
    local env = { HOME = "/h" }

    local r = swayidle.collect({ { pid = "1", env = { HOME = "/h" }, argv = { "swayidle", "timeout", "600", "x" } } }, env, readFile)
    t.eq(list(r.timeouts), "600,300,120")
    t.truthy(r.running)

    r = swayidle.collect({ { pid = "2", env = {}, argv = { "swayidle", "-C", "/etc/other" } } }, env, readFile)
    t.eq(list(r.timeouts), "45")

    r = swayidle.collect({}, env, readFile)
    t.eq(list(r.timeouts), "300,120", "not running: default config")
    t.falsy(r.running)

    r = swayidle.collect({}, { HOME = "/nowhere" }, readFile)
    t.eq(#r.timeouts, 0)
  end)

  -- -------------------------------------------------------------------------
  -- widget.luau against a mocked host

  local function newWidget(config, procsOutput)
    local h = {
      config = config or {},
      clock = 1000,
      visible = nil,
      text = nil,
      glyph = nil,
      tooltip = nil,
      watches = {},
      nextId = 0,
      runs = 0,
      procs = procsOutput or "",
      files = { ["/home/u/.config/swayidle/config"] = "timeout 300 'a'\ntimeout 30 'b'\n" },
      logs = {},
    }
    local noctalia = {
      idle = {},
      getConfig = function(k)
        return h.config[k]
      end,
      getenv = function(k)
        if k == "HOME" then
          return "/home/u"
        end
        return nil
      end,
      fileInfo = function(p)
        if h.files[p] then
          return { isDir = false }
        end
        return nil
      end,
      readFile = function(p)
        return h.files[p]
      end,
      nowMs = function()
        return h.clock
      end,
      pluginDir = function()
        return dir
      end,
      log = function(s)
        table.insert(h.logs, s)
      end,
      setUpdateInterval = function() end,
      runAsync = function(argv, cb)
        h.runs = h.runs + 1
        t.eq(argv[2], dir .. "/scripts/swayidle-procs.sh")
        cb({ exitCode = 0, stdout = h.procs, stderr = "", timedOut = false })
        return true
      end,
    }
    function noctalia.idle.watch(seconds, cb, opts)
      h.nextId = h.nextId + 1
      h.watches[h.nextId] = { seconds = seconds, cb = cb, ignore = opts and opts.ignoreInhibitors }
      return h.nextId
    end
    function noctalia.idle.unwatch(id)
      local had = h.watches[id] ~= nil
      h.watches[id] = nil
      return had
    end
    local barWidget = {
      setVisible = function(v)
        h.visible = v
      end,
      setText = function(s)
        h.text = s
      end,
      setGlyph = function(g)
        h.glyph = g
      end,
      setTooltip = function(s)
        h.tooltip = s
      end,
    }
    function h.active()
      local id, w = next(h.watches)
      t.truthy(id, "an idle watch exists")
      t.falsy(next(h.watches, id), "only one idle watch")
      return w
    end

    local env = setmetatable({
      noctalia = noctalia,
      barWidget = barWidget,
      require = function(name)
        t.eq(name, "./lib/swayidle.luau")
        return swayidle
      end,
    }, { __index = _G })
    local chunk = assert(loadfile(dir .. "/widget.luau", "t", env))
    chunk()
    h.env = env
    return h
  end

  t.case("widget: hidden until idle, follows swayidle's shortest timeout", function()
    local h = newWidget({ text = "🌙", timeout = 0 })
    t.eq(h.visible, false, "hidden at start")
    t.eq(h.runs, 1)
    local w = h.active()
    t.eq(w.seconds, 30, "shortest timeout in the swayidle config")
    t.falsy(w.ignore, "idle inhibitors honored like swayidle")

    w.cb(true)
    t.eq(h.visible, true)
    t.eq(h.text, "🌙")
    t.eq(h.glyph, nil, "no glyph unless show_glyph")
    t.truthy(h.tooltip:find("30 s", 1, true), h.tooltip)

    w.cb(false)
    t.eq(h.visible, false, "hidden again on input")
  end)

  t.case("widget: swayidle arguments are honored and re-read every minute", function()
    local h = newWidget({}, "pid 7\nenv HOME=/home/u\narg swayidle\narg timeout\narg 10\narg x\n")
    t.eq(h.active().seconds, 10)
    local first = next(h.watches)

    h.clock = h.clock + 30 * 1000
    h.env.update()
    t.eq(h.runs, 1, "not re-read before a minute")

    h.procs = "" -- swayidle stopped: default config remains
    h.clock = h.clock + 31 * 1000
    h.env.update()
    t.eq(h.runs, 2)
    t.eq(h.active().seconds, 30)
    t.eq(h.watches[first], nil, "old watch removed")
  end)

  t.case("widget: fixed timeout, custom text and glyph", function()
    local h = newWidget({ timeout = 90, text = "zz", show_glyph = true, glyph = "moon-stars" })
    t.eq(h.runs, 0, "swayidle not consulted")
    local w = h.active()
    t.eq(w.seconds, 90)
    w.cb(true)
    t.eq(h.text, "zz")
    t.eq(h.glyph, "moon-stars")

    h.config.show_glyph = false
    h.config.text = ""
    h.env.onConfigChanged()
    t.eq(h.active(), w, "same timeout: watch kept")
    t.eq(h.visible, true)
    t.eq(h.text, "🌙", "empty text and no glyph fall back to the moon")
    t.eq(h.glyph, "")

    h.config.ignore_inhibitors = true
    h.env.onConfigChanged()
    t.truthy(h.active().ignore, "ignore_inhibitors re-creates the watch")
    t.eq(h.visible, false)
  end)

  t.case("widget: falls back to 5 minutes without swayidle", function()
    local h = newWidget({})
    h.files = {}
    h.clock = h.clock + 61 * 1000
    h.env.update()
    t.eq(h.active().seconds, 300)
  end)
end
