return function(t)
  local rules = loadModule("rules")
  local native = loadModule("native")

  local function rule(spec, name)
    local kvs = assert(rules.parseSpec(spec))
    return rules.build(name or "r", kvs, "test")
  end

  t.case("native: classification", function()
    t.eq(native.mapRule(rule("appname=Slack; show_toast=false")).status, "exact")
    t.eq(native.mapRule(rule("appname=*slack*; show_toast=false")).match, "slack")
    t.eq(native.mapRule(rule("text=*otp*; save_history=false")).status, "exact")
    t.eq(native.mapRule(rule("summary=*otp*; save_history=false")).status, "approximate")
    t.eq(native.mapRule(rule("summary=a; body=b; save_history=false")).status, "approximate")
    t.eq(native.mapRule(rule("appname=Slack; urgency=low; show_toast=false")).status, "unsupported")
    t.eq(native.mapRule(rule("appname=!Slack; show_toast=false")).status, "unsupported")
    t.eq(native.mapRule(rule("appname=Sl*ck; show_toast=false")).status, "unsupported")
    t.eq(native.mapRule(rule("appname=re:^Slack$; show_toast=false")).status, "unsupported")
    t.eq(native.mapRule(rule("hint:x=y; show_toast=false")).status, "unsupported")
    t.eq(native.mapRule(rule("appname=Slack; case_sensitive=true; show_toast=false")).status, "approximate")
  end)

  t.case("native: a rule sound mutes Noctalia's own sound", function()
    local m = native.mapRule(rule("appname=Slack; sound=~/a.ogg"))
    t.eq(m.props.play_sound, false)
    local m2 = native.mapRule(rule("appname=Slack; sound=~/a.ogg; play_sound=true"))
    t.eq(m2.props.play_sound, true)
    local m3 = native.mapRule(rule("appname=Slack; sound=none"))
    t.eq(m3.props.play_sound, nil)
  end)

  t.case("native: catch-all rule", function()
    local m = native.mapRule(rule("save_history=false"))
    t.eq(m.catchAll, true)
    t.eq(m.matchContent, ".*")
  end)

  t.case("native: plan inherits from broader later rules", function()
    local list = {
      rule("appname=Slack; sound=~/slack.ogg", "a-slack"),
      rule("appname=Slack; summary=*x*; show_toast=false", "b-slack-x"),
      rule("appname=Mail; script=~/m.sh", "c-mail-script-only"),
      rule("appname=Slack; bypass_dnd=true", "d-slack-dnd"),
      rule("save_history=false", "z-default"),
    }
    local p = native.plan(list)
    t.eq(#p.filters, 4, "script-only rule needs no filter")
    local a = p.filters[1]
    t.eq(a.name, "nrules-01-a-slack")
    t.eq(a.props.play_sound, false)
    t.eq(a.props.bypass_dnd, true, "inherited from same-app rule")
    t.eq(a.props.save_history, false, "inherited from catch-all")
    t.eq(a.props.show_toast, nil, "not inherited from a narrower rule")
    local b = p.filters[2]
    t.eq(b.props.bypass_dnd, true)
    t.eq(p.filters[4].name, "nrules-04-z-default")
  end)

  t.case("native: stop limits inheritance and can shield", function()
    local list = {
      rule("appname=Slack; stop=true", "a-slack-stop"),
      rule("save_history=false", "z-default"),
    }
    local p = native.plan(list)
    t.eq(#p.filters, 2, "stop rule shields its notifications from later filters")
    t.eq(next(p.filters[1].props), nil)
    local q = native.plan({ rule("appname=Slack; stop=true", "only") })
    t.eq(#q.filters, 0, "nothing to shield from")
  end)

  t.case("native: render", function()
    local p = native.plan({
      rule('appname=Slack; summary="say \\"hi\\""; show_toast=false; timeout=5s', "Slack: quotes!"),
    })
    local text = native.render(p, { "contact-sounds", "nrules-99-stale" }, "paddy/notification-rules")
    t.truthy(text:find('filter_order = ["nrules-01-slack-quotes", "contact-sounds"]', 1, true), text)
    t.truthy(text:find("[notification.filter.nrules-01-slack-quotes]", 1, true))
    t.truthy(text:find('match = "slack"', 1, true))
    t.truthy(text:find('match_content = "^(?:say \\"hi\\")$"', 1, true), text)
    t.truthy(text:find("show_toast = false", 1, true))
    t.truthy(text:find("override_duration = 5000", 1, true))
    t.eq(native.render(native.plan({}), {}), nil)
  end)

  t.case("native: toml string escaping", function()
    t.eq(native.tomlString('a"b\\c\nd\1'), '"a\\"b\\\\c\\nd\\u0001"')
  end)

  t.case("native: parse config-get output", function()
    t.eq(table.concat(native.parseStringArray("[ 'contact-sounds', 'contact-sounds-name-0' ]"), "|"),
      "contact-sounds|contact-sounds-name-0")
    t.eq(table.concat(native.parseStringArray('[ "a\\"b", \'c\' ]'), "|"), 'a"b|c')
    t.eq(#native.parseStringArray("[]"), 0)
    local tables = "[contact-sounds]\nallow_permanent = true\nmatch_content = '[x]'\n\n[\"odd.name\"]\nenabled = true\n"
    local names = native.parseTableNames(tables)
    t.eq(table.concat(names, "|"), "contact-sounds|odd.name")
    local order = native.otherFilterOrder("[ 'b', 'nrules-01-x' ]", "[a]\n[b]\n[nrules-01-x]\n")
    t.eq(table.concat(order, "|"), "b|a")
  end)

  t.case("native: user filters ordered ahead of ours", function()
    t.eq(table.concat(native.userFiltersAhead("[ 'filter', 'nrules-02-vesktop', 'nrules-01-zen' ]"), "|"), "filter")
    t.eq(#native.userFiltersAhead("[ 'nrules-01-zen', 'filter' ]"), 0)
    t.eq(table.concat(native.userFiltersAhead("[ 'a', 'nrules-01-x', 'b', 'nrules-02-y', 'c' ]"), "|"), "a|b")
    t.eq(#native.userFiltersAhead("[ 'a', 'b' ]"), 0, "none of ours yet")
  end)
end
