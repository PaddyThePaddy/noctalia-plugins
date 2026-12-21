return function(t)
  local notification = loadModule("notification")

  -- Shape of a decoded `busctl monitor --json=short` Notify record.
  local function record(data)
    return {
      type = "method_call",
      member = "Notify",
      sender = ":1.42",
      cookie = 9,
      ["timestamp-realtime"] = 1797851693310211,
      payload = { type = "susssasa{sv}i", data = data },
    }
  end

  t.case("notification: parses a Notify record", function()
    local n = notification.fromBusctl(record({
      "Slack", 0, "slack", "New message", "hi <b>there</b> &amp; you<br/>line2",
      { "default", "Open", "reply", "Reply" },
      {
        urgency = { type = "y", data = 2 },
        category = { type = "s", data = "im.received" },
        ["desktop-entry"] = { type = "s", data = "com.slack.Slack" },
        ["x-dunst-stack-tag"] = { type = "s", data = "chan" },
        value = { type = "i", data = 42 },
        ["sender-pid"] = { type = "x", data = 1234 },
        transient = { type = "b", data = true },
      },
      5000,
    }))
    t.eq(n.appName, "Slack")
    t.eq(n.summary, "New message")
    t.eq(n.body, "hi there & you\nline2")
    t.eq(n.urgency, "critical")
    t.eq(n.category, "im.received")
    t.eq(n.desktopEntry, "com.slack.Slack")
    t.eq(n.stackTag, "chan")
    t.eq(n.progress, 42)
    t.eq(n.senderPid, 1234)
    t.eq(n.transient, true)
    t.eq(n.expireTimeout, 5000)
    t.eq(#n.actions, 2)
    t.eq(n.actions[2].key, "reply")
    t.eq(n.actions[2].label, "Reply")
    t.eq(n.icon, "slack")
    t.eq(n.isUpdate, false)
    t.eq(n.sender, ":1.42")
    t.eq(n.cookie, 9)
    t.eq(n.timestamp, 1797851693)
  end)

  t.case("notification: defaults and icon fallback", function()
    local n = notification.fromBusctl(record({
      "", 7, "", "s", "b", {}, { ["image-path"] = { type = "s", data = "/tmp/a.png" } }, -1,
    }))
    t.eq(n.urgency, "normal")
    t.eq(n.isUpdate, true)
    t.eq(n.replacesId, 7)
    t.eq(n.icon, "/tmp/a.png")
    t.eq(n.category, "")
    t.eq(n.stackTag, "")
  end)

  t.case("notification: ignores other messages", function()
    t.eq(notification.fromBusctl({ type = "method_return" }), nil)
    t.eq(notification.fromBusctl({ type = "method_call", member = "CloseNotification" }), nil)
  end)

  t.case("notification: markup sanitizing matches noctalia", function()
    local s = notification.sanitizeMarkup
    t.eq(s("<b>bold</b> <i>it</i> <u>u</u>"), "bold it u")
    t.eq(s('<a href="https://x.y">link</a>'), "link")
    t.eq(s('<img src="a.png" alt="x"/>after'), "after")
    t.eq(s("a<br>b<br/>c<br />d"), "a\nb\nc\nd")
    t.eq(s("1 < 2 and <weird> tag"), "1 < 2 and <weird> tag")
    t.eq(s("&lt;tag&gt; &quot;q&quot; &apos;a&apos; &amp;amp;"), "<tag> \"q\" 'a' &amp;")
    t.eq(s("&unknown;"), "&unknown;")
  end)

  t.case("notification: urls are collected from the raw body", function()
    local n = notification.build({ body = 'see <a href="https://example.com/a?b=1">x</a> and http://foo.bar/' })
    t.eq(#n.urls, 2)
    t.eq(n.urls[1], "https://example.com/a?b=1")
  end)

  t.case("notification: field accessor", function()
    local n = notification.build({
      appName = "A", summary = "S", body = "B",
      hints = { ["x-custom"] = "hello", ["x-num"] = 3, ["x-flag"] = true },
    })
    t.eq(notification.field(n, "appname"), "A")
    t.eq(notification.field(n, "hint:x-custom"), "hello")
    t.eq(notification.field(n, "hint:x-num"), "3")
    t.eq(notification.field(n, "hint:x-flag"), "true")
    t.eq(notification.field(n, "hint:missing"), nil)
  end)
end
