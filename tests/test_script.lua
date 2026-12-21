return function(t)
  local notification = loadModule("notification")
  local script = loadModule("script")

  local n = notification.build({
    appName = "Slack",
    summary = "Hi",
    body = "<b>x</b> https://a.b/c",
    appIcon = "slack",
    hints = { urgency = 2, category = "im", value = 10 },
    expireTimeout = 5000,
    actions = { "default", "Open" },
  })

  local function find(env, name)
    for _, kv in ipairs(env) do
      if kv[1] == name then
        return kv[2]
      end
    end
    return nil
  end

  t.case("script: dunst-compatible environment", function()
    local env = script.environment(n, { id = 17, rule = "r1", matched = { "r1", "r2" } })
    t.eq(find(env, "DUNST_APP_NAME"), "Slack")
    t.eq(find(env, "DUNST_BODY"), "x https://a.b/c")
    t.eq(find(env, "DUNST_URGENCY"), "CRITICAL")
    t.eq(find(env, "DUNST_ID"), "17")
    t.eq(find(env, "DUNST_PROGRESS"), "10")
    t.eq(find(env, "DUNST_URLS"), "https://a.b/c")
    t.eq(find(env, "DUNST_TIMEOUT"), "5000")
    t.eq(find(env, "NOCTALIA_NOTIFICATION_URGENCY"), "critical")
    t.eq(find(env, "NOCTALIA_NOTIFICATION_ACTIONS"), "default\tOpen")
    t.eq(find(env, "NOCTALIA_NOTIFICATION_MATCHED_RULES"), "r1,r2")
    t.eq(find(env, "NOCTALIA_NOTIFICATION_BODY_RAW"), "<b>x</b> https://a.b/c")
  end)

  t.case("script: progress defaults like dunst", function()
    local plain = notification.build({ appName = "a" })
    t.eq(find(script.environment(plain, {}), "DUNST_PROGRESS"), "-1")
  end)

  t.case("script: file vs shell command", function()
    local opts = {
      isFile = function(p)
        return p == "/home/me/bin/hook.sh"
      end,
      expandPath = function(p)
        return (p:gsub("^~", "/home/me"))
      end,
    }
    local argv, direct = script.argv("~/bin/hook.sh", n, {}, opts)
    t.eq(direct, true)
    t.eq(argv[1], "env")
    local i = #argv - 9
    t.eq(argv[i + 1], "/bin/sh")
    t.eq(argv[i + 3], 'exec "$0" "$@"')
    t.eq(argv[i + 4], "/home/me/bin/hook.sh")
    t.eq(argv[i + 5], "Slack")
    t.eq(argv[#argv], "CRITICAL")

    local argv2, direct2 = script.argv('notify-send "copy: $2"', n, {}, opts)
    t.eq(direct2, false)
    t.eq(argv2[#argv2 - 6], 'notify-send "copy: $2"')
    t.eq(argv2[#argv2 - 5], "notification-rules")
  end)
end
