-- lib/editor.luau: the rule editor's form <-> rule conversion.
return function(t)
  local editor = loadModule("editor")
  local rules = loadModule("rules")
  local json = dofile((ROOT or ".") .. "/tests/json.lua")

  local function spec(e)
    return editor.toSpec(e)
  end

  t.case("editor: form values become rule pairs in a fixed order", function()
    local e = editor.newEntry("slack")
    e.values = {
      sound = "message-new-instant",
      appname = "Slack",
      summary = "*mention*",
      show_toast = "false",
      stop = "true",
      urgency = "!low",
      timeout = "10s",
    }
    t.eq(spec(e), "appname=Slack; summary=*mention*; urgency=!low; sound=message-new-instant; stop=true; "
      .. "show_toast=false; timeout=10s")
    local r = editor.buildRule(e)
    t.truthy(r.valid, table.concat(r.errors, ";"))
    t.eq(r.origin, "editor")
    t.eq(r.native.show_toast, false)
    t.eq(r.native.override_duration, 10000)
    t.eq(r.stop, true)
  end)

  t.case("editor: empty, off and default values are left out", function()
    local e = editor.newEntry("x")
    e.values = { appname = "  ", stop = "false", show_toast = "", sound = "bell", case_sensitive = "no" }
    t.eq(spec(e), "sound=bell")
  end)

  t.case("editor: extra keys and disabled rules", function()
    local e = editor.newEntry("x")
    e.values = { appname = "Phone" }
    e.extra = 'hint:x-kde-origin-name=*phone*; script="echo a; echo b"'
    e.enabled = false
    local kvs = editor.toPairs(e)
    t.eq(#kvs, 4)
    t.eq(kvs[3][2], "echo a; echo b")
    t.eq(kvs[4][1], "enabled")
    local r = editor.buildRule(e)
    t.truthy(r.valid)
    t.eq(r.enabled, false)
    t.eq(r.scripts[1], "echo a; echo b")
  end)

  t.case("editor: a broken extra spec makes the rule invalid", function()
    local e = editor.newEntry("x")
    e.values = { sound = "bell" }
    e.extra = "justtext"
    local r = editor.buildRule(e)
    t.falsy(r.valid)
    t.truthy(r.errors[1]:find("^more keys:"), r.errors[1])
  end)

  t.case("editor: values needing quotes round-trip through the spec", function()
    local e = editor.newEntry("x")
    e.values = { summary = 'a; "b"', script = "  padded  " }
    local kvs = rules.parseSpec(spec(e))
    t.eq(kvs[1][2], 'a; "b"')
    t.eq(kvs[2][2], "padded") -- form values are trimmed
  end)

  t.case("editor: importing Settings rules keeps every key", function()
    local kvs = rules.parseSpec("app=Slack; summary=*mention*; suppress=true; script=a.sh; script=b.sh; "
      .. "msg_urgency=critical; hint:foo=bar; timeout=5s; final=yes; enabled=false")
    local e = editor.fromPairs("10-slack", kvs)
    t.eq(e.values.appname, "Slack")
    t.eq(e.values.summary, "*mention*")
    t.eq(e.values.show_toast, "false")
    t.eq(e.values.save_history, "false")
    t.eq(e.values.play_sound, "false")
    t.eq(e.values.script, "a.sh")
    t.eq(e.values.urgency, "critical")
    t.eq(e.values.timeout, "5s")
    t.eq(e.values.stop, "true")
    t.eq(e.enabled, false)
    t.eq(e.extra, "script=b.sh; hint:foo=bar")
    -- the imported rule behaves like the original
    local original = rules.build("10-slack", kvs, "settings")
    local imported = editor.buildRule(e)
    t.eq(imported.valid, original.valid)
    t.eq(#imported.scripts, 2)
    t.eq(imported.native.show_toast, original.native.show_toast)
    t.eq(imported.native.override_duration, original.native.override_duration)
    t.eq(#imported.criteria, #original.criteria)
  end)

  t.case("editor: odd values on import stay visible as extra keys", function()
    local e = editor.fromPairs("x", rules.parseSpec("urgency=low,critical; show_toast=maybe; override_duration=250"))
    t.eq(e.values.urgency, nil)
    t.eq(e.values.timeout, "250ms")
    t.eq(e.extra, "urgency=low,critical; show_toast=maybe")
    t.falsy(editor.buildRule(e).valid, "show_toast=maybe is still an error")
  end)

  t.case("editor: unparsable Settings rule is imported as text", function()
    local list = rules.fromSettingsMap({ bad = 'summary="open' })
    local e = editor.fromRule(list[1])
    t.eq(e.extra, 'summary="open')
    t.falsy(editor.buildRule(e).valid)
  end)

  t.case("editor: lists are cleaned on load", function()
    local list, errs = editor.normalizeList({
      version = 1,
      rules = {
        { name = "a", enabled = false, values = { appname = "A", stop = true, bogus = "x", show_toast = "no" } },
        { name = "" },
        { name = "a" },
        "junk",
        { name = " b\n", values = {}, extra = "icon=x" },
      },
    })
    t.eq(#list, 2)
    t.eq(#errs, 3)
    t.eq(list[1].enabled, false)
    t.eq(list[1].values.stop, "true")
    t.eq(list[1].values.show_toast, "false")
    t.eq(list[1].values.bogus, nil)
    t.eq(list[2].name, "b")
    t.eq(list[2].extra, "icon=x")
    local _, bad = editor.normalizeList("nope")
    t.eq(#bad, 1)
  end)

  t.case("editor: encode / decode round trip", function()
    local e = editor.newEntry("a")
    e.values.appname = "A"
    local text = editor.encode({ e }, json.encode)
    local list = editor.normalizeList(json.decode(text))
    t.eq(list[1].name, "a")
    t.eq(list[1].values.appname, "A")
    t.eq(list[1].enabled, true)
  end)

  t.case("editor: names", function()
    local list = { editor.newEntry("rule"), editor.newEntry("rule-2"), editor.newEntry("slack") }
    t.eq(editor.uniqueName(list, "rule"), "rule-3")
    t.eq(editor.uniqueName(list, "mail"), "mail")
    t.eq(editor.uniqueName(list, ""), "rule-3")
    t.truthy(editor.nameError(list, "", nil))
    t.truthy(editor.nameError(list, "slack", nil))
    t.eq(editor.nameError(list, "slack", 3), nil, "its own name is fine")
    t.truthy(editor.nameError(list, "a\nb", nil))
  end)

  t.case("editor: every form field is a key the rules understand", function()
    for _, f in ipairs(editor.FIELDS) do
      local value = f.kind == "text" and "x" or (f.kind == "choice" and "low" or "true")
      if f.key == "timeout" then
        value = "1s"
      end
      local r = rules.build("x", { { f.key, value } }, "t")
      t.eq(#r.errors, 0, f.key .. ": " .. table.concat(r.errors, ";"))
    end
  end)
end
