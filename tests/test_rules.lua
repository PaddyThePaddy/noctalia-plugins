return function(t)
  local rules = loadModule("rules")
  local notification = loadModule("notification")

  local function n(fields)
    return notification.build(fields)
  end

  local function rule(spec, name)
    local kvs, err = rules.parseSpec(spec)
    if not kvs then
      error("parse failed: " .. tostring(err), 2)
    end
    return rules.build(name or "r", kvs, "test")
  end

  t.case("spec: basic pairs", function()
    local kvs = rules.parseSpec("appname=Slack; summary = *hi* ;sound=~/a.ogg")
    t.eq(#kvs, 3)
    t.eq(kvs[1][1], "appname")
    t.eq(kvs[1][2], "Slack")
    t.eq(kvs[2][1], "summary")
    t.eq(kvs[2][2], "*hi*")
    t.eq(kvs[3][2], "~/a.ogg")
  end)

  t.case("spec: quoting and escapes", function()
    local kvs = rules.parseSpec('summary="a; b \\"c\\""; body=x\\;y; text="re:\\d+"')
    t.eq(kvs[1][2], 'a; b "c"')
    t.eq(kvs[2][2], "x;y")
    t.eq(kvs[3][2], "re:\\d+")
  end)

  t.case("spec: newlines separate pairs and values keep '='", function()
    local kvs = rules.parseSpec("appname=a\nscript=FOO=1 ~/bin/x.sh")
    t.eq(#kvs, 2)
    t.eq(kvs[2][2], "FOO=1 ~/bin/x.sh")
  end)

  t.case("spec: errors", function()
    t.falsy(rules.parseSpec("appname"))
    t.falsy(rules.parseSpec('summary="unterminated'))
    t.falsy(rules.parseSpec('summary="x" junk'))
  end)

  t.case("build: unknown keys are errors, dunst display keys are warnings", function()
    local r = rule("appname=x; colour=red")
    t.eq(r.valid, false)
    local r2 = rule("appname=x; format=%s; sound=a.ogg")
    t.eq(r2.valid, true)
    t.eq(#r2.warnings, 1)
  end)

  t.case("build: aliases and native options", function()
    local r = rule("msg_urgency=critical; skip_display=true; history_ignore=yes; timeout=10s; final=true")
    t.eq(r.valid, true)
    t.eq(r.native.show_toast, false)
    t.eq(r.native.save_history, false)
    t.eq(r.native.override_duration, 10000)
    t.eq(r.stop, true)
    t.eq(r.criteria[1].field, "urgency")
  end)

  t.case("build: suppress", function()
    local r = rule("appname=spam; suppress=true")
    t.eq(r.native.show_toast, false)
    t.eq(r.native.save_history, false)
    t.eq(r.native.play_sound, false)
  end)

  t.case("build: durations", function()
    t.eq(rules.parseDuration("500ms"), 500)
    t.eq(rules.parseDuration("2m"), 120000)
    t.eq(rules.parseDuration("3"), 3000)
    t.eq(rules.parseDuration("1.5s"), 1500)
    t.eq(rules.parseDuration("soon"), nil)
  end)

  t.case("build: invalid values", function()
    t.eq(rule("appname=re:(x").valid, false)
    t.eq(rule("urgency=urgent").valid, false)
    t.eq(rule("transient=maybe").valid, false)
    t.eq(rule("override_duration=-5").valid, false)
    t.eq(rule("appname=").valid, false)
  end)

  t.case("match: glob is a case-insensitive full match", function()
    local r = rule("appname=slack; sound=a.ogg")
    t.truthy(rules.matches(r, n({ appName = "Slack" })))
    t.falsy(rules.matches(r, n({ appName = "Slack Helper" })))
    local r2 = rule("appname=*slack*; sound=a.ogg")
    t.truthy(rules.matches(r2, n({ appName = "Slack Helper" })))
  end)

  t.case("match: case_sensitive", function()
    local r = rule("appname=Slack; case_sensitive=true; sound=a.ogg")
    t.truthy(rules.matches(r, n({ appName = "Slack" })))
    t.falsy(rules.matches(r, n({ appName = "slack" })))
  end)

  t.case("match: regex uses search semantics", function()
    local r = rule("summary=re:urgent|asap; sound=a.ogg")
    t.truthy(rules.matches(r, n({ summary = "This is URGENT!" })))
    t.falsy(rules.matches(r, n({ summary = "later" })))
  end)

  t.case("match: all criteria must match", function()
    local r = rule("appname=Mail; summary=*invoice*; urgency=normal,critical; sound=a.ogg")
    t.truthy(rules.matches(r, n({ appName = "Mail", summary = "Your invoice", hints = { urgency = 2 } })))
    t.falsy(rules.matches(r, n({ appName = "Mail", summary = "Your invoice", hints = { urgency = 0 } })))
    t.falsy(rules.matches(r, n({ appName = "Chat", summary = "Your invoice" })))
  end)

  t.case("match: negation", function()
    local r = rule("appname=!firefox; urgency=!low; sound=a.ogg")
    t.truthy(rules.matches(r, n({ appName = "chrome" })))
    t.falsy(rules.matches(r, n({ appName = "Firefox" })))
    t.falsy(rules.matches(r, n({ appName = "chrome", hints = { urgency = 0 } })))
  end)

  t.case("match: text matches summary or body", function()
    local r = rule("text=*otp*; sound=a.ogg")
    t.truthy(rules.matches(r, n({ summary = "Your OTP" })))
    t.truthy(rules.matches(r, n({ body = "code: otp 1234" })))
    t.falsy(rules.matches(r, n({ summary = "hello" })))
  end)

  t.case("match: body is matched after markup sanitizing", function()
    local r = rule("body=hello world; sound=a.ogg")
    t.truthy(rules.matches(r, n({ body = "<b>hello</b> world" })))
  end)

  t.case("match: hints, transient, is_update", function()
    local r = rule("hint:x-kde-origin-name=*phone*; transient=false; is_update=false; sound=a.ogg")
    t.truthy(rules.matches(r, n({ hints = { ["x-kde-origin-name"] = "My Phone" } })))
    t.falsy(rules.matches(r, n({ hints = {} })))
    t.falsy(rules.matches(r, n({ replacesId = 3, hints = { ["x-kde-origin-name"] = "My Phone" } })))
    local neg = rule("hint:x-kde-origin-name=!*; sound=a.ogg")
    t.truthy(rules.matches(neg, n({ hints = {} })), "negated absent hint matches")
  end)

  t.case("match: empty rule matches everything", function()
    local r = rule("sound=a.ogg")
    t.truthy(rules.matches(r, n({ appName = "anything" })))
  end)

  t.case("match: disabled and invalid rules never match", function()
    t.falsy(rules.matches(rule("enabled=false; sound=a.ogg"), n({})))
    t.falsy(rules.matches(rule("bogus=1"), n({})))
  end)

  t.case("evaluate: first matching rule decides each property", function()
    local list = {
      rule("appname=Slack; urgency=critical; bypass_dnd=true; sound=alarm.ogg; stop=true", "10-critical"),
      rule("summary=*quiet*; sound=none", "20-quiet"),
      rule("appname=Slack; sound=slack.ogg; script=~/slack.sh", "30-slack"),
      rule("sound=default.ogg; script=~/all.sh", "zz-default"),
    }
    local p = rules.evaluate(list, n({ appName = "Slack", summary = "hey" }))
    t.eq(p.sound, "slack.ogg")
    t.eq(p.soundRule, "30-slack")
    t.eq(#p.scripts, 2, "scripts of all matching rules run")
    t.eq(p.bypassDnd, false)

    local q = rules.evaluate(list, n({ appName = "Slack", summary = "be quiet" }))
    t.eq(q.sound, nil, "sound=none shields later sounds")
    t.eq(#q.scripts, 2)

    local r = rules.evaluate(list, n({ appName = "Slack", summary = "be quiet", hints = { urgency = 2 } }))
    t.eq(r.sound, "alarm.ogg")
    t.eq(r.bypassDnd, true)
    t.eq(#r.scripts, 0, "stop prevents later rules")
    t.eq(table.concat(r.matched, ","), "10-critical")

    local d = rules.evaluate(list, n({ appName = "Mail" }))
    t.eq(d.sound, "default.ogg")
    t.eq(d.soundRule, "zz-default")
  end)

  t.case("evaluate: slow patterns never match, even negated", function()
    local slowRule = rule("body=re:^(a+)+$; sound=a.ogg", "slow")
    local negated = rule("body=!re:^(a+)+$; sound=b.ogg", "negated")
    local note = n({ body = string.rep("a", 40) .. "b" })
    local p = rules.evaluate({ slowRule, negated }, note)
    t.eq(#p.matched, 0)
    t.eq(table.concat(p.slow, ","), "slow,negated")
  end)

  t.case("evaluate: stops at the time budget", function()
    local saved = rules.EVAL_BUDGET
    rules.EVAL_BUDGET = -1
    local p = rules.evaluate({ rule("sound=a.ogg") }, n({}))
    rules.EVAL_BUDGET = saved
    t.eq(p.truncated, true)
    t.eq(#p.matched, 0)
  end)

  t.case("settings map: ordered by name, errors kept per rule", function()
    local list = rules.fromSettingsMap({
      ["b-second"] = "appname=b; sound=b.ogg",
      ["a-first"] = "appname=a; sound=a.ogg",
      ["c-broken"] = 'summary="oops',
    })
    t.eq(list[1].name, "a-first")
    t.eq(list[2].name, "b-second")
    t.eq(list[3].valid, false)
    t.eq(list[3].spec, 'summary="oops')
  end)

  t.case("ini: dunstrc-style file", function()
    local text = [[
# comment
[global]
    font = Monospace 8

[slack]
    appname = Slack
    summary = "*mention*"
    sound = ~/sounds/ping.ogg
    script = "~/bin/hook.sh"

; another comment
[urgency_low]
    timeout = 3

[spotify]
appname = Spotify
history_ignore = yes
format = "%s"

broken line
]]
    local list, errors = rules.fromIni(text, "rules.conf")
    t.eq(#list, 2)
    t.eq(list[1].name, "slack")
    t.eq(list[1].valid, true)
    t.eq(list[1].sound, "~/sounds/ping.ogg")
    t.eq(list[1].scripts[1], "~/bin/hook.sh")
    t.eq(list[1].origin, "rules.conf:5")
    t.eq(list[2].native.save_history, false)
    t.eq(#list[2].warnings, 1)
    t.eq(#errors, 1)
  end)
end
