-- Unit tests for the plugin's pure-logic modules.
--
-- The modules under notification-rules/lib/ are written in the syntax subset
-- shared by Luau and Lua 5.4, so they can be tested with a stock interpreter:
--
--   lua tests/run.lua            (from the repository root)
--
-- Each test file under tests/ returns a function(t) that registers cases.

local root = arg and arg[0] and arg[0]:match("^(.*)/tests/run%.lua$") or "."
package.path = root .. "/?.lua;" .. package.path
_G.ROOT = root

-- Minimal stand-in for Luau's relative require("./x.luau") used by the modules.
local loaded = {}
function _G.loadModule(name)
  if loaded[name] == nil then
    local path = root .. "/notification-rules/lib/" .. name .. ".luau"
    local chunk, err = loadfile(path)
    if not chunk then
      error(err)
    end
    loaded[name] = chunk()
  end
  return loaded[name]
end

-- Luau's relative require("./name.luau") inside the modules.
local plainRequire = require
function _G.require(name)
  local mod = type(name) == "string" and name:match("^%./(.-)%.luau$")
  if mod then
    return loadModule((mod:gsub("^lib/", "")))
  end
  return plainRequire(name)
end

local passed, failed = 0, 0
local current = "?"

local t = {}

function t.case(name, fn)
  current = name
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    print("FAIL  " .. name .. "\n      " .. tostring(err))
  end
end

local function show(v)
  if type(v) == "string" then
    return string.format("%q", v)
  end
  return tostring(v)
end

function t.eq(actual, expected, msg)
  if actual ~= expected then
    error((msg and (msg .. ": ") or "") .. "expected " .. show(expected) .. ", got " .. show(actual), 2)
  end
end

function t.truthy(v, msg)
  if not v then
    error(msg or "expected truthy value", 2)
  end
end

function t.falsy(v, msg)
  if v then
    error(msg or ("expected falsy value, got " .. show(v)), 2)
  end
end

local files = { "test_regex", "test_rules", "test_editor", "test_notification", "test_native", "test_script", "test_service", "test_idle_indicator", "test_dunst_history", "test_due_soon", "test_catalog" }
for _, f in ipairs(files) do
  local path = root .. "/tests/" .. f .. ".lua"
  local chunk, err = loadfile(path)
  if not chunk then
    failed = failed + 1
    print("FAIL  cannot load " .. f .. ": " .. tostring(err))
  else
    chunk()(t)
  end
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
