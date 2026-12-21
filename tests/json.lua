-- Minimal JSON codec for the test harness (stands in for noctalia.json).
local M = {}

local function skip(s, i)
  return (string.find(s, "[^ \t\r\n]", i)) or (#s + 1)
end

local decodeValue

local function decodeString(s, i)
  -- s:sub(i,i) == '"'
  local out = {}
  i = i + 1
  while true do
    local c = s:sub(i, i)
    if c == "" then
      error("unterminated string")
    elseif c == '"' then
      return table.concat(out), i + 1
    elseif c == "\\" then
      local e = s:sub(i + 1, i + 1)
      local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
      if map[e] then
        table.insert(out, map[e])
        i = i + 2
      elseif e == "u" then
        local cp = tonumber(s:sub(i + 2, i + 5), 16)
        i = i + 6
        if cp >= 0xD800 and cp <= 0xDBFF and s:sub(i, i + 1) == "\\u" then
          local lo = tonumber(s:sub(i + 2, i + 5), 16)
          cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
          i = i + 6
        end
        table.insert(out, utf8.char(cp))
      else
        error("bad escape")
      end
    else
      table.insert(out, c)
      i = i + 1
    end
  end
end

decodeValue = function(s, i)
  i = skip(s, i)
  local c = s:sub(i, i)
  if c == "{" then
    local obj = {}
    i = skip(s, i + 1)
    if s:sub(i, i) == "}" then
      return obj, i + 1
    end
    while true do
      local key
      key, i = decodeString(s, skip(s, i))
      i = skip(s, i)
      assert(s:sub(i, i) == ":", "expected :")
      obj[key], i = decodeValue(s, i + 1)
      i = skip(s, i)
      local d = s:sub(i, i)
      if d == "}" then
        return obj, i + 1
      end
      assert(d == ",", "expected , in object")
      i = i + 1
    end
  elseif c == "[" then
    local arr = {}
    i = skip(s, i + 1)
    if s:sub(i, i) == "]" then
      return arr, i + 1
    end
    while true do
      local v
      v, i = decodeValue(s, i)
      table.insert(arr, v)
      i = skip(s, i)
      local d = s:sub(i, i)
      if d == "]" then
        return arr, i + 1
      end
      assert(d == ",", "expected , in array")
      i = i + 1
    end
  elseif c == '"' then
    return decodeString(s, i)
  elseif s:sub(i, i + 3) == "true" then
    return true, i + 4
  elseif s:sub(i, i + 4) == "false" then
    return false, i + 5
  elseif s:sub(i, i + 3) == "null" then
    return nil, i + 4
  else
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    assert(num and num ~= "", "unexpected character at " .. i)
    return tonumber(num), i + #num
  end
end

function M.decode(s)
  local ok, v = pcall(function()
    local value = decodeValue(s, 1)
    return value
  end)
  if ok then
    return v
  end
  return nil, tostring(v)
end

local function encodeString(s)
  return '"' .. s:gsub('[%c"\\]', function(c)
    local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\t"] = "\\t", ["\r"] = "\\r" }
    return map[c] or string.format("\\u%04x", c:byte())
  end) .. '"'
end

function M.encode(v)
  local t = type(v)
  if t == "nil" then
    return "null"
  elseif t == "boolean" then
    return v and "true" or "false"
  elseif t == "number" then
    if v == math.floor(v) then
      return string.format("%d", v)
    end
    return tostring(v)
  elseif t == "string" then
    return encodeString(v)
  elseif t == "table" then
    if #v > 0 or next(v) == nil then
      local parts = {}
      for _, x in ipairs(v) do
        table.insert(parts, M.encode(x))
      end
      return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do
      table.insert(keys, tostring(k))
    end
    table.sort(keys)
    local parts = {}
    for _, k in ipairs(keys) do
      table.insert(parts, encodeString(k) .. ":" .. M.encode(v[k]))
    end
    return "{" .. table.concat(parts, ",") .. "}"
  end
  error("cannot encode " .. t)
end

return M
