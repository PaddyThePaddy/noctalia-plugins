--!nonstrict
-- Builds the argv used to run a rule's script.
--
-- Like dunst, a script receives the notification in environment variables and
-- as positional arguments:
--
--   script <appname> <summary> <body> <icon> <urgency>
--
-- dunst's variables are provided unchanged so existing dunst scripts work:
--   DUNST_APP_NAME DUNST_SUMMARY DUNST_BODY DUNST_ICON_PATH DUNST_URGENCY
--   DUNST_ID DUNST_PROGRESS DUNST_CATEGORY DUNST_STACK_TAG DUNST_URLS
--   DUNST_TIMEOUT DUNST_TIMESTAMP DUNST_DESKTOP_ENTRY
-- plus richer NOCTALIA_NOTIFICATION_* variables (see README).
--
-- A script value that names an existing file is executed directly; anything
-- else is run as a /bin/sh command line, where "$1".."$5" are the positional
-- arguments above.

local notification = require("./notification.luau")

local M = {}

local MAX_VALUE = 65536

local function clip(s)
  s = tostring(s or "")
  if #s > MAX_VALUE then
    return string.sub(s, 1, MAX_VALUE)
  end
  return s
end

local function num(v)
  if v == nil then
    return ""
  end
  return notification.hintString(v)
end

-- Returns an ordered list of {name, value} pairs.
-- ctx: { id = number|nil, rule = string, matched = {names}, sound = path|nil,
--        hintsJson = string|nil, test = bool }
function M.environment(n, ctx)
  ctx = ctx or {}
  local id = ctx.id ~= nil and tostring(ctx.id) or ""
  local urgencyUpper = string.upper(n.urgency or "normal")
  local progress = n.progress ~= nil and num(n.progress) or "-1"
  local timeout = num(n.expireTimeout)
  local timestamp = num(n.timestamp)
  local urls = table.concat(n.urls or {}, "\n")

  local actions = {}
  for _, a in ipairs(n.actions or {}) do
    table.insert(actions, a.key .. "\t" .. a.label)
  end

  local env = {
    { "DUNST_APP_NAME", n.appName },
    { "DUNST_SUMMARY", n.summary },
    { "DUNST_BODY", n.body },
    { "DUNST_ICON_PATH", n.icon },
    { "DUNST_URGENCY", urgencyUpper },
    { "DUNST_ID", id },
    { "DUNST_PROGRESS", progress },
    { "DUNST_CATEGORY", n.category },
    { "DUNST_STACK_TAG", n.stackTag },
    { "DUNST_URLS", urls },
    { "DUNST_TIMEOUT", timeout },
    { "DUNST_TIMESTAMP", timestamp },
    { "DUNST_DESKTOP_ENTRY", n.desktopEntry },

    { "NOCTALIA_NOTIFICATION_APP_NAME", n.appName },
    { "NOCTALIA_NOTIFICATION_SUMMARY", n.summary },
    { "NOCTALIA_NOTIFICATION_BODY", n.body },
    { "NOCTALIA_NOTIFICATION_BODY_RAW", n.bodyRaw },
    { "NOCTALIA_NOTIFICATION_APP_ICON", n.appIcon },
    { "NOCTALIA_NOTIFICATION_IMAGE_PATH", n.imagePath },
    { "NOCTALIA_NOTIFICATION_ICON", n.icon },
    { "NOCTALIA_NOTIFICATION_URGENCY", n.urgency },
    { "NOCTALIA_NOTIFICATION_ID", id },
    { "NOCTALIA_NOTIFICATION_REPLACES_ID", num(n.replacesId) },
    { "NOCTALIA_NOTIFICATION_IS_UPDATE", n.isUpdate and "true" or "false" },
    { "NOCTALIA_NOTIFICATION_CATEGORY", n.category },
    { "NOCTALIA_NOTIFICATION_DESKTOP_ENTRY", n.desktopEntry },
    { "NOCTALIA_NOTIFICATION_STACK_TAG", n.stackTag },
    { "NOCTALIA_NOTIFICATION_PROGRESS", n.progress ~= nil and num(n.progress) or "" },
    { "NOCTALIA_NOTIFICATION_TIMEOUT", timeout },
    { "NOCTALIA_NOTIFICATION_TIMESTAMP", timestamp },
    { "NOCTALIA_NOTIFICATION_TRANSIENT", n.transient and "true" or "false" },
    { "NOCTALIA_NOTIFICATION_RESIDENT", n.resident and "true" or "false" },
    { "NOCTALIA_NOTIFICATION_SENDER_PID", n.senderPid ~= nil and num(n.senderPid) or "" },
    { "NOCTALIA_NOTIFICATION_URLS", urls },
    { "NOCTALIA_NOTIFICATION_ACTIONS", table.concat(actions, "\n") },
    { "NOCTALIA_NOTIFICATION_HINTS", ctx.hintsJson or "{}" },
    { "NOCTALIA_NOTIFICATION_RULE", ctx.rule or "" },
    { "NOCTALIA_NOTIFICATION_MATCHED_RULES", table.concat(ctx.matched or {}, ",") },
    { "NOCTALIA_NOTIFICATION_SOUND", ctx.sound or "" },
    { "NOCTALIA_NOTIFICATION_TEST", ctx.test and "true" or "false" },
  }
  for _, kv in ipairs(env) do
    kv[2] = clip(kv[2])
  end
  return env
end

-- Builds the full argv. `opts.isFile(path) -> bool` and
-- `opts.expandPath(path) -> string` come from the host (noctalia.*).
function M.argv(command, n, ctx, opts)
  local argv = { "env" }
  for _, kv in ipairs(M.environment(n, ctx)) do
    table.insert(argv, kv[1] .. "=" .. kv[2])
  end
  local positional = {
    clip(n.appName), clip(n.summary), clip(n.body), clip(n.icon), string.upper(n.urgency or "normal"),
  }

  local path = command
  if string.sub(path, 1, 1) == "~" and opts and opts.expandPath then
    path = opts.expandPath(path)
  end
  local direct = opts ~= nil and opts.isFile ~= nil and opts.isFile(path)

  table.insert(argv, "/bin/sh")
  table.insert(argv, "-c")
  if direct then
    -- exec the file itself; "$0" is the path, so names containing '=' or
    -- spaces are passed through untouched.
    table.insert(argv, 'exec "$0" "$@"')
    table.insert(argv, path)
  else
    table.insert(argv, command)
    table.insert(argv, "notification-rules")
  end
  for _, v in ipairs(positional) do
    table.insert(argv, v)
  end
  return argv, direct
end

return M
