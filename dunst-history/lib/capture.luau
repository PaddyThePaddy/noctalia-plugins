--!nonstrict
-- Dunst History - pure helpers for keeping notification images.
--
-- dunst's history has no image data: an image sent as pixels (the
-- image-data hint; Zen, Telegram, vesktop ...) is gone, and an image file
-- is often a temporary one (Chromium deletes it when the notification
-- closes). scripts/capture.sh copies every Notify call to the daemon, and
-- the daemon's reply with the id it gave it, from the session bus; the
-- service saves the image under that id. These helpers decode those lines,
-- pick the image the way dunst does, and decide which saved images to drop.
--
-- Written in the syntax shared by Luau and Lua 5.4 so tests/run.lua can test
-- it with a stock interpreter.

local M = {}

-- How long a Notify call waits for its reply before it is forgotten.
M.PENDING_MS = 10 * 1000
-- A saved image whose id is not in the history is kept this long: the
-- notification may still be on screen (or waiting), not in the history yet.
M.KEEP_UNLISTED_S = 24 * 3600
-- Most images kept, oldest dropped first.
M.MAX_IMAGES = 200

local function plain(v)
  if type(v) == "table" and v.data ~= nil then
    return v.data
  end
  return v
end

local function percentDecode(s)
  return (string.gsub(s, "%%(%x%x)", function(h)
    return string.char(tonumber(h, 16))
  end))
end

-- "file:///a%20b.png" or "/a b.png" -> "/a b.png"; icon names and other
-- URIs -> nil (dunst resolves icon names itself; its history keeps those).
function M.localPath(s)
  if type(s) ~= "string" or s == "" then
    return nil
  end
  local rest = string.match(s, "^file://(.*)$")
  if rest ~= nil then
    -- file://host/path: only the local host
    local host, path = string.match(rest, "^([^/]*)(/.*)$")
    if path == nil or (host ~= "" and host ~= "localhost") then
      return nil
    end
    return percentDecode(path)
  end
  if string.sub(s, 1, 1) == "/" then
    return s
  end
  return nil
end

-- The image of a Notify call, in the order the spec (and dunst) uses:
-- image-data, image-path, app_icon, then the deprecated icon_data.
-- -> { kind = "data", data = tuple } | { kind = "path", path = path } | nil
function M.pickImage(appIcon, hints)
  hints = type(hints) == "table" and hints or {}
  local data = plain(hints["image-data"]) or plain(hints["image_data"])
  if type(data) == "table" then
    return { kind = "data", data = data }
  end
  local path = M.localPath(plain(hints["image-path"]) or plain(hints["image_path"]))
  if path ~= nil then
    return { kind = "path", path = path }
  end
  -- an image-path that is an icon name still wins over app_icon in dunst
  if plain(hints["image-path"]) ~= nil or plain(hints["image_path"]) ~= nil then
    return nil
  end
  path = M.localPath(appIcon)
  if path ~= nil then
    return { kind = "path", path = path }
  end
  data = plain(hints["icon_data"])
  if type(data) == "table" then
    return { kind = "data", data = data }
  end
  return nil
end

-- Whether a capture.sh line needs decoding at all. The monitor also copies
-- the daemon's replies to every other call (the history list is large), so
-- only Notify calls and short replies (a Notify reply is one number) are.
M.MAX_REPLY_LINE = 1024

function M.wanted(line)
  if string.find(line, '"member":"Notify"', 1, true) ~= nil then
    return true
  end
  return #line <= M.MAX_REPLY_LINE and string.find(line, '"type":"method_return"', 1, true) ~= nil
end

-- Cuts the pixel bytes out of a Notify line before it is decoded: an image
-- is a JSON array of up to millions of numbers, too slow to decode in one
-- script callback. Each "(iiibiiay)" tuple's byte array is replaced by the
-- string "@bytes:<n>"; texts[n] is the array's inside ("1,2,3"), which
-- lib/png.luau decodes in slices. -> line, texts
local TUPLE = '"(iiibiiay)","data":['

function M.stripBytes(line)
  local texts = {}
  local parts = {}
  local pos = 1
  while true do
    local s, e = string.find(line, TUPLE, pos, true)
    if s == nil then
      break
    end
    -- width,height,rowstride,has_alpha,bits,channels,[bytes]
    local _, headEnd = string.find(line, "^%-?%d+,%-?%d+,%-?%d+,%a+,%-?%d+,%-?%d+,%[", e + 1)
    local close = headEnd and string.find(line, "]", headEnd + 1, true) or nil
    if close == nil then
      pos = e + 1
    else
      table.insert(texts, string.sub(line, headEnd + 1, close - 1))
      table.insert(parts, string.sub(line, pos, headEnd - 1))
      table.insert(parts, '"@bytes:' .. tostring(#texts) .. '"')
      pos = close + 1
    end
  end
  if #texts == 0 then
    return line, texts
  end
  table.insert(parts, string.sub(line, pos))
  return table.concat(parts), texts
end

-- "@bytes:2" -> 2
function M.bytesRef(v)
  return type(v) == "string" and tonumber(string.match(v, "^@bytes:(%d+)$")) or nil
end

-- One decoded busctl --json=short monitor record ->
--   { kind = "call", key, image }   a Notify call (image may be nil)
--   { kind = "reply", key, id, owner }   a reply that may answer one
--   nil
-- key pairs them: the caller's bus name and the call's serial.
function M.parseRecord(r)
  if type(r) ~= "table" then
    return nil
  end
  if r.type == "method_call" and r.member == "Notify" and r.sender ~= nil and r.cookie ~= nil then
    local args = type(r.payload) == "table" and r.payload.data or nil
    if type(args) ~= "table" then
      return nil
    end
    -- susssasa{sv}i: app_name, replaces_id, app_icon, summary, body, actions, hints, timeout
    return { kind = "call", key = tostring(r.sender) .. "#" .. tostring(r.cookie), image = M.pickImage(args[3], args[7]) }
  end
  if r.type == "method_return" and r.destination ~= nil and r.reply_cookie ~= nil then
    local data = type(r.payload) == "table" and r.payload.data or nil
    local id = type(data) == "table" and tonumber(data[1]) or nil
    if id == nil then
      return nil
    end
    return { kind = "reply", key = tostring(r.destination) .. "#" .. tostring(r.reply_cookie), id = id, owner = r.sender }
  end
  return nil
end

-- Extension a copied image file keeps ("png" when there is none).
function M.extension(path)
  local ext = string.match(path or "", "%.([%w]+)$")
  if ext == nil or #ext > 5 then
    return "png"
  end
  return string.lower(ext)
end

-- Saved images to delete, given the index ({ [id] = { file, owner, at } },
-- keys as strings), the daemon's current owner (boot + bus name), the ids in
-- its history and the time (os.time()). Returns the list of ids.
-- - another owner: dunst (or the session) restarted, ids started over
-- - not in the history for KEEP_UNLISTED_S: removed, or long gone
-- - beyond MAX_IMAGES: oldest first
function M.stale(index, owner, historyIds, nowSec)
  local drop = {}
  local keep = {}
  for key, rec in pairs(index or {}) do
    local listed = historyIds[tonumber(key)] == true
    if owner ~= nil and rec.owner ~= owner then
      table.insert(drop, key)
    elseif not listed and (nowSec - (tonumber(rec.at) or 0)) > M.KEEP_UNLISTED_S then
      table.insert(drop, key)
    else
      table.insert(keep, key)
    end
  end
  if #keep > M.MAX_IMAGES then
    table.sort(keep, function(a, b)
      return (tonumber(index[a].at) or 0) > (tonumber(index[b].at) or 0)
    end)
    for i = M.MAX_IMAGES + 1, #keep do
      table.insert(drop, keep[i])
    end
  end
  table.sort(drop)
  return drop
end

return M
