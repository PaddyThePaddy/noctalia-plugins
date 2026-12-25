--!nonstrict
-- Dunst History - turns a notification's raw image (the spec's image-data
-- hint: width, height, rowstride, has_alpha, bits_per_sample, channels, data)
-- into a small PNG file.
--
-- dunst keeps no image in its history, so the service saves each image as
-- the notification arrives. Images are scaled down to at most MAX_SIDE
-- pixels (the panel shows thumbnails) and written uncompressed: a PNG with
-- "stored" deflate blocks needs only CRC-32 and Adler-32, no compressor.
--
-- Noctalia stops a script callback that runs for more than ~20 ms, and a
-- large image (a 512 px avatar is 1 MB of pixels, 4 MB of JSON) takes
-- longer than that. So the work is a job: job:step(seconds) does a slice
-- of it and returns, and the service calls it again on its next update.
--   stream  the pixel bytes (JSON text) decoded natively in slices, each
--           source row added into its output row as soon as it is complete
--   encode  output rows, then the checksums of the file
--
-- Written in the syntax shared by Luau and Lua 5.4 (tests provide bit32).

local M = {}

M.MAX_SIDE = 128
M.PARSE_SLICE = 96 * 1024 -- bytes of JSON text per native decode

local bxor, band, rshift = bit32.bxor, bit32.band, bit32.rshift
local byte, char, sub = string.byte, string.char, string.sub
local floor = math.floor

local CRC_TABLE = {}
for n = 0, 255 do
  local c = n
  for _ = 1, 8 do
    if band(c, 1) == 1 then
      c = bxor(0xEDB88320, rshift(c, 1))
    else
      c = rshift(c, 1)
    end
  end
  CRC_TABLE[n] = c
end

-- CRC-32 state over s[i..j] (state starts at 0xFFFFFFFF; final xor apart).
local function crcUpdate(c, s, i, j)
  for k = i, j do
    c = bxor(CRC_TABLE[band(bxor(c, byte(s, k)), 0xFF)], rshift(c, 8))
  end
  return c
end

local function crc32(s)
  return bxor(crcUpdate(0xFFFFFFFF, s, 1, #s), 0xFFFFFFFF)
end

M.crc32 = crc32

local function adlerUpdate(a, b, s)
  for k = 1, #s do
    a = (a + byte(s, k)) % 65521
    b = (b + a) % 65521
  end
  return a, b
end

function M.adler32(s)
  local a, b = adlerUpdate(1, 0, s)
  return b * 65536 + a
end

local function u32(n)
  return char(floor(n / 16777216) % 256, floor(n / 65536) % 256, floor(n / 256) % 256, n % 256)
end

local function chunk(kind, data)
  return u32(#data) .. kind .. data .. u32(crc32(kind .. data))
end

-- The size an image is scaled to: at most MAX_SIDE on its longer side.
function M.fitSize(width, height, maxSide)
  maxSide = maxSide or M.MAX_SIDE
  local scale = math.min(1, maxSide / math.max(width, height))
  return math.max(1, floor(width * scale + 0.5)), math.max(1, floor(height * scale + 0.5))
end

-- Clock for the slices: os.clock (CPU seconds) where there is one.
local function clock()
  return os.clock()
end

-- ---------------------------------------------------------------------------
-- Job

local Job = {}
Job.__index = Job

-- Which source pixels each output pixel averages: up to 4 per axis, evenly
-- spread over the source span it covers. -> first, last, step per output
-- index (0-based).
local function spans(src, out)
  local first, last, step = {}, {}, {}
  for o = 0, out - 1 do
    local a = floor(o * src / out)
    local b = math.max(a + 1, floor((o + 1) * src / out))
    local st = math.max(1, floor((b - a) / 4))
    first[o], step[o] = a, st
    last[o] = a + floor((b - 1 - a) / st) * st
  end
  return first, last, step
end

-- tuple: the image-data hint { width, height, rowstride, has_alpha,
-- bits_per_sample, channels, bytes }. bytes is a table of numbers, or nil
-- with text (the JSON array's inside: "1,2,3") and decode (a JSON decoder).
-- -> job, or nil and a reason.
--
-- The source is never held whole: text is decoded a slice at a time, each
-- complete source row is added into the output row it belongs to (only the
-- sampled rows and columns), and the rows before it are dropped. Memory
-- stays near one slice plus the 128 px output, whatever the source size.
function M.newJob(tuple, text, decode, maxSide)
  if type(tuple) ~= "table" then
    return nil, "not an image"
  end
  local w, h, stride = tonumber(tuple[1]), tonumber(tuple[2]), tonumber(tuple[3])
  local bits, channels = tonumber(tuple[5]), tonumber(tuple[6])
  local bytes = type(tuple[7]) == "table" and tuple[7] or nil
  if w == nil or h == nil or stride == nil or w < 1 or h < 1 or (bytes == nil and type(text) ~= "string") then
    return nil, "malformed image"
  end
  if bits ~= 8 or (channels ~= 3 and channels ~= 4) or stride < w * channels then
    return nil, "unsupported image format"
  end
  if w > 8192 or h > 8192 then
    return nil, "image too large"
  end
  local ow, oh = M.fitSize(w, h, maxSide)
  local rowFirst, rowLast, rowStep = spans(h, oh)
  local colFirst, colLast, colStep = spans(w, ow)
  -- source row -> output row it is sampled for
  local rowTarget = {}
  for oy = 0, oh - 1 do
    local y = rowFirst[oy]
    while y <= rowLast[oy] do
      rowTarget[y] = oy
      y = y + rowStep[oy]
    end
  end
  return setmetatable({
    w = w, h = h, stride = stride, channels = channels,
    alpha = channels == 4 and tuple[4] ~= false,
    ow = ow, oh = oh,
    rowFirst = rowFirst, rowLast = rowLast, rowTarget = rowTarget,
    colFirst = colFirst, colLast = colLast, colStep = colStep,
    -- decoded bytes: buf[i] is source byte base + i (1-based)
    buf = bytes or {}, base = 0,
    count = bytes and #bytes or 0,
    text = bytes == nil and text or nil,
    pos = 1,
    decode = decode,
    y = 0, -- next source row
    accR = {}, accG = {}, accB = {}, accA = {}, accN = {},
    out = {},
    phase = "stream",
    rows = {}, ey = 0, a = 1, b = 0,
  }, Job), nil
end

-- One slice of JSON text -> numbers appended to buf. Rows already used
-- are dropped first.
function Job:decodeSlice()
  local text = self.text
  local len = #text
  local keepFrom = self.y * self.stride -- bytes before row y are done
  if keepFrom > self.base then
    local from = keepFrom - self.base + 1
    local n = self.count - keepFrom
    self.buf = n > 0 and table.move(self.buf, from, from + n - 1, 1, {}) or {}
    self.base = keepFrom
  end
  local last = math.min(len, self.pos + M.PARSE_SLICE)
  if last < len then
    last = (string.find(text, ",", last, true) or (len + 1)) - 1
  end
  local list = self.decode("[" .. sub(text, self.pos, last) .. "]")
  if type(list) ~= "table" then
    self.failed = "unreadable image data"
    return
  end
  table.move(list, 1, #list, self.count - self.base + 1, self.buf)
  self.count = self.count + #list
  self.pos = last + 2
  if self.pos > len then
    self.text = nil
  end
end

-- Adds source row y into its output row (alpha-weighted: transparent pixels
-- add no color); writes the output row after its last sampled source row.
function Job:addRow(y)
  local oy = self.rowTarget[y]
  if oy == nil then
    return
  end
  local accR, accG, accB, accA, accN = self.accR, self.accG, self.accB, self.accA, self.accN
  local ow = self.ow
  if y == self.rowFirst[oy] then
    for ox = 0, ow - 1 do
      accR[ox], accG[ox], accB[ox], accA[ox], accN[ox] = 0, 0, 0, 0, 0
    end
  end
  local buf, channels, alpha = self.buf, self.channels, self.alpha
  local colFirst, colLast, colStep = self.colFirst, self.colLast, self.colStep
  local rowBase = y * self.stride - self.base + 1
  for ox = 0, ow - 1 do
    local r, g, b, a, n = accR[ox], accG[ox], accB[ox], accA[ox], accN[ox]
    local x, xl, st = colFirst[ox], colLast[ox], colStep[ox]
    while x <= xl do
      local i = rowBase + x * channels
      local pa = alpha and buf[i + 3] or 255
      r = r + buf[i] * pa
      g = g + buf[i + 1] * pa
      b = b + buf[i + 2] * pa
      a = a + pa
      n = n + 1
      x = x + st
    end
    accR[ox], accG[ox], accB[ox], accA[ox], accN[ox] = r, g, b, a, n
  end
  if y == self.rowLast[oy] then
    local out = self.out
    local k = oy * ow * 4
    for ox = 0, ow - 1 do
      local a = accA[ox]
      if a > 0 then
        out[k + 1] = floor(accR[ox] / a + 0.5)
        out[k + 2] = floor(accG[ox] / a + 0.5)
        out[k + 3] = floor(accB[ox] / a + 0.5)
      else
        out[k + 1], out[k + 2], out[k + 3] = 0, 0, 0
      end
      out[k + 4] = floor(a / accN[ox] + 0.5)
      k = k + 4
    end
  end
end

-- One unit of streaming: a complete source row, else one decoded slice.
function Job:stream()
  local y = self.y
  if y >= self.h then
    self.buf, self.text = nil, nil
    self.accR, self.accG, self.accB, self.accA, self.accN = nil, nil, nil, nil, nil
    self.phase = "encode"
    return
  end
  if self.count >= y * self.stride + self.w * self.channels then
    self:addRow(y)
    self.y = y + 1
  elseif self.text ~= nil then
    self:decodeSlice()
  else
    self.failed = "image data too short"
  end
end

-- One PNG row (filter byte 0, then RGBA), and its share of the Adler-32.
function Job:encodeRow()
  local n = self.ow * 4
  local base = self.ey * n
  local out = self.out
  local pieces = {}
  local i = 1
  while i <= n do
    local j = math.min(n, i + 3999) -- string.char takes a limited number of arguments
    table.insert(pieces, char(table.unpack(out, base + i, base + j)))
    i = j + 1
  end
  local row = "\0" .. table.concat(pieces)
  self.rows[self.ey + 1] = row
  self.a, self.b = adlerUpdate(self.a, self.b, row)
  self.ey = self.ey + 1
  if self.ey >= self.oh then
    self.out = nil
    self:assemble()
  end
end

-- zlib stream of stored blocks; then the IDAT CRC runs in slices.
function Job:assemble()
  local raw = table.concat(self.rows)
  self.rows = nil
  local parts = { "\120\1" }
  local len = #raw
  local pos = 1
  repeat
    local n = math.min(65535, len - pos + 1)
    local final = (pos + n > len) and 1 or 0
    table.insert(parts, char(final, n % 256, floor(n / 256), 255 - n % 256, 255 - floor(n / 256)))
    table.insert(parts, sub(raw, pos, pos + n - 1))
    pos = pos + n
  until pos > len
  table.insert(parts, u32(self.b * 65536 + self.a))
  self.idat = "IDAT" .. table.concat(parts)
  self.crc = 0xFFFFFFFF
  self.cpos = 1
  self.phase = "crc"
end

function Job:crcSlice()
  local s = self.idat
  local j = math.min(#s, self.cpos + 8191)
  self.crc = crcUpdate(self.crc, s, self.cpos, j)
  self.cpos = j + 1
  if self.cpos > #s then
    local ihdr = u32(self.ow) .. u32(self.oh) .. char(8, 6, 0, 0, 0)
    local crc = bxor(self.crc, 0xFFFFFFFF)
    self.result = "\137PNG\r\n\26\n" .. chunk("IHDR", ihdr)
      .. u32(#s - 4) .. s .. u32(crc)
      .. chunk("IEND", "")
    -- names the file: identical images get the same name and share it
    self.contentId = string.format("%08x-%dx%d-%d", crc, self.ow, self.oh, #self.result)
    self.idat = nil
    self.phase = "done"
  end
end

-- One unit of work. -> png bytes when done, false and a reason on
-- failure, nil otherwise.
function Job:advance()
  if self.failed then
    return false, self.failed
  end
  local phase = self.phase
  if phase == "stream" then
    self:stream()
  elseif phase == "encode" then
    self:encodeRow()
  elseif phase == "crc" then
    self:crcSlice()
  else
    return self.result
  end
  return nil
end

-- Works for about `seconds` (nil: until done).
-- -> png bytes when done, false and a reason on failure, nil for "call again".
function Job:step(seconds)
  local stop = seconds and (clock() + seconds) or nil
  while true do
    local result, why = self:advance()
    if result ~= nil then
      return result, why
    end
    if stop ~= nil and clock() >= stop then
      return nil
    end
  end
end

-- ---------------------------------------------------------------------------
-- All at once (tests, and small images)

-- PNG (8-bit RGBA) from a flat array of width * height * 4 bytes.
function M.encode(width, height, rgba)
  local job = setmetatable({ ow = width, oh = height, out = rgba, rows = {}, ey = 0, a = 1, b = 0, phase = "encode" }, Job)
  return job:step()
end

-- Decoded image-data hint -> width, height, flat RGBA bytes scaled to fit,
-- or nil and a reason.
function M.fromImageData(tuple, maxSide)
  local job, err = M.newJob(tuple, nil, nil, maxSide)
  if job == nil then
    return nil, err
  end
  while job.phase ~= "encode" do
    local result, why = job:advance()
    if result == false then
      return nil, why
    end
  end
  return job.ow, job.oh, job.out
end

-- image-data hint -> PNG bytes, or nil and a reason.
function M.fromHint(tuple, maxSide, text, decode)
  local job, err = M.newJob(tuple, text, decode, maxSide)
  if job == nil then
    return nil, err
  end
  local result, why = job:step()
  if result == false then
    return nil, why
  end
  return result
end

return M
