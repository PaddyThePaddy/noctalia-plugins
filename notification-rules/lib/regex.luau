--!nonstrict
-- A small backtracking regular-expression engine for Luau.
--
-- Luau only ships Lua patterns, but Noctalia's native notification filters use
-- ECMAScript regular expressions (std::regex). This engine implements the
-- commonly used ECMAScript subset so the same pattern means the same thing in
-- the plugin's own matcher and in the generated native filters:
--
--   literals, escapes (\n \t \r \f \v \0 \xHH \uHHHH and escaped punctuation)
--   . (any codepoint except line terminators)
--   [...] / [^...] classes with ranges and \d \D \w \W \s \S inside
--   \d \D \w \W \s \S \b \B ^ $
--   (...) (?:...) (?=...) (?!...) and alternation |
--   * + ? {n} {n,} {n,m} and their lazy forms (*? +? ?? {n,m}?)
--
-- Not supported (compile error): backreferences, named groups, lookbehind,
-- inline flags. Matching works on UTF-8 codepoints. Case-insensitive matching
-- folds ASCII, Latin-1, Greek and Cyrillic letters.
--
-- This file deliberately sticks to the syntax shared by Luau and Lua 5.4 so the
-- engine can be unit-tested outside Noctalia.

local M = {}

local MAX_SUBJECT = 4096 -- codepoints; mirrors Noctalia's own regex input cap
-- Backtracking budget per test() call. Plugin callbacks get ~25 ms of CPU and
-- repeated overruns disable the runtime, so one pathological pattern must stay
-- far below that (30k steps is a few ms; ordinary patterns need far fewer).
local MAX_STEPS = 30000

-- ---------------------------------------------------------------------------
-- UTF-8 helpers

local function decode(str)
  local out = {}
  local n = 0
  local ok = pcall(function()
    for _, cp in utf8.codes(str) do
      n = n + 1
      out[n] = cp
    end
  end)
  if not ok then
    -- Invalid UTF-8: fall back to bytes so matching still works.
    out = {}
    n = #str
    for i = 1, n do
      out[i] = string.byte(str, i)
    end
  end
  return out, n
end

local function fold(cp)
  if cp >= 65 and cp <= 90 then
    return cp + 32
  end
  if cp < 0xC0 then
    return cp
  end
  if cp <= 0xDE and cp ~= 0xD7 then
    return cp + 32 -- Latin-1 uppercase
  end
  if cp >= 0x391 and cp <= 0x3A9 and cp ~= 0x3A2 then
    return cp + 32 -- Greek
  end
  if cp >= 0x410 and cp <= 0x42F then
    return cp + 32 -- Cyrillic
  end
  if cp >= 0x400 and cp <= 0x40F then
    return cp + 80 -- Cyrillic Ѐ-Џ
  end
  return cp
end

-- Inverse of fold() for the same scripts: lowercase -> uppercase.
local function unfold(cp)
  if cp >= 97 and cp <= 122 then
    return cp - 32
  end
  if cp < 0xE0 then
    return cp
  end
  if cp <= 0xFE and cp ~= 0xF7 then
    return cp - 32
  end
  if cp >= 0x3B1 and cp <= 0x3C9 and cp ~= 0x3C2 then
    return cp - 32
  end
  if cp >= 0x430 and cp <= 0x44F then
    return cp - 32
  end
  if cp >= 0x450 and cp <= 0x45F then
    return cp - 80
  end
  return cp
end

local function isDigit(cp)
  return cp >= 48 and cp <= 57
end

local function isWord(cp)
  return cp ~= nil
    and ((cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122) or cp == 95)
end

local SPACES = {
  [9] = true, [10] = true, [11] = true, [12] = true, [13] = true, [32] = true,
  [0xA0] = true, [0x1680] = true, [0x2028] = true, [0x2029] = true, [0x202F] = true,
  [0x205F] = true, [0x3000] = true, [0xFEFF] = true,
}

local function isSpace(cp)
  return SPACES[cp] == true or (cp >= 0x2000 and cp <= 0x200A)
end

local function isLineTerminator(cp)
  return cp == 10 or cp == 13 or cp == 0x2028 or cp == 0x2029
end

-- ---------------------------------------------------------------------------
-- Parser: pattern string -> AST
--
-- Node shapes:
--   { t = "char", cp }            { t = "any" }
--   { t = "class", items, neg }   items: { {lo, hi} | {pred = fn, neg = bool} }
--   { t = "seq", list }           { t = "alt", list }
--   { t = "rep", node, min, max (nil = inf), greedy }
--   { t = "bol" } { t = "eol" } { t = "wordb", neg }
--   { t = "look", node, neg }

local Parser = {}
Parser.__index = Parser

local function perr(p, msg)
  error({ regexError = msg .. " at position " .. tostring(p.pos) }, 0)
end

function Parser:peek(offset)
  return self.cps[self.pos + (offset or 0)]
end

function Parser:eof()
  return self.pos > self.n
end

function Parser:next()
  local cp = self.cps[self.pos]
  self.pos = self.pos + 1
  return cp
end

local function hexValue(cp)
  if cp == nil then
    return nil
  end
  if cp >= 48 and cp <= 57 then
    return cp - 48
  end
  if cp >= 97 and cp <= 102 then
    return cp - 87
  end
  if cp >= 65 and cp <= 70 then
    return cp - 55
  end
  return nil
end

function Parser:readHex(count)
  local v = 0
  for _ = 1, count do
    local h = hexValue(self:peek())
    if h == nil then
      perr(self, "invalid hex escape")
    end
    v = v * 16 + h
    self.pos = self.pos + 1
  end
  return v
end

local PRED_DIGIT = { pred = isDigit }
local PRED_NOT_DIGIT = { pred = isDigit, neg = true }
local PRED_WORD = { pred = isWord }
local PRED_NOT_WORD = { pred = isWord, neg = true }
local PRED_SPACE = { pred = isSpace }
local PRED_NOT_SPACE = { pred = isSpace, neg = true }

-- Parses the character after a backslash. Returns either a codepoint (number)
-- or a class item table (for \d etc.). `inClass` changes \b to backspace.
function Parser:parseEscape(inClass)
  if self:eof() then
    perr(self, "trailing backslash")
  end
  local c = self:next()
  local ch = utf8.char(c)
  if ch == "d" then return PRED_DIGIT end
  if ch == "D" then return PRED_NOT_DIGIT end
  if ch == "w" then return PRED_WORD end
  if ch == "W" then return PRED_NOT_WORD end
  if ch == "s" then return PRED_SPACE end
  if ch == "S" then return PRED_NOT_SPACE end
  if ch == "n" then return 10 end
  if ch == "r" then return 13 end
  if ch == "t" then return 9 end
  if ch == "f" then return 12 end
  if ch == "v" then return 11 end
  if ch == "0" then return 0 end
  if ch == "x" then return self:readHex(2) end
  if ch == "u" then return self:readHex(4) end
  if inClass and ch == "b" then return 8 end
  if isDigit(c) then
    perr(self, "backreferences are not supported")
  end
  if isWord(c) then
    perr(self, "unknown escape \\" .. ch)
  end
  return c -- escaped punctuation or other literal
end

function Parser:parseClass()
  -- the opening '[' is already consumed
  local node = { t = "class", items = {}, neg = false }
  if self:peek() == 94 then -- ^
    node.neg = true
    self.pos = self.pos + 1
  end
  while true do
    if self:eof() then
      perr(self, "unterminated character class")
    end
    local c = self:next()
    if c == 93 then -- ]
      break
    end
    local lo
    if c == 92 then -- backslash
      lo = self:parseEscape(true)
    else
      lo = c
    end
    if type(lo) == "table" then
      if self:peek() == 45 and self:peek(1) ~= nil and self:peek(1) ~= 93 then
        perr(self, "a class escape cannot start a range")
      end
      table.insert(node.items, lo)
    elseif self:peek() == 45 and self:peek(1) ~= nil and self:peek(1) ~= 93 then -- a-z
      self.pos = self.pos + 1
      local hc = self:next()
      local hi = hc
      if hc == 92 then
        hi = self:parseEscape(true)
        if type(hi) == "table" then
          perr(self, "invalid class range")
        end
      end
      if hi < lo then
        perr(self, "class range out of order")
      end
      table.insert(node.items, { lo, hi })
    else
      table.insert(node.items, { lo, lo })
    end
  end
  return node
end

-- Tries to parse {n}, {n,}, {n,m}. Returns min, max, consumedOk.
function Parser:tryBraces()
  local save = self.pos
  self.pos = self.pos + 1 -- '{'
  local function readInt()
    local v
    while not self:eof() and isDigit(self:peek()) do
      v = (v or 0) * 10 + (self:next() - 48)
    end
    return v
  end
  local min = readInt()
  if min == nil then
    self.pos = save
    return nil
  end
  local max = min
  if self:peek() == 44 then -- ,
    self.pos = self.pos + 1
    max = readInt() -- nil = unbounded
  end
  if self:peek() ~= 125 then -- }
    self.pos = save
    return nil
  end
  self.pos = self.pos + 1
  if max ~= nil and max < min then
    perr(self, "quantifier range out of order")
  end
  return min, max, true
end

function Parser:parseAtom()
  local c = self:next()
  if c == 40 then -- (
    local kind = "group"
    if self:peek() == 63 then -- ?
      local k = self:peek(1)
      if k == 58 then
        kind = "group"
      elseif k == 61 then
        kind = "lookahead"
      elseif k == 33 then
        kind = "neglookahead"
      else
        perr(self, "unsupported group syntax")
      end
      self.pos = self.pos + 2
    end
    local inner = self:parseAlt()
    if self:next() ~= 41 then
      perr(self, "missing )")
    end
    if kind == "lookahead" then
      return { t = "look", node = inner, neg = false }, false
    elseif kind == "neglookahead" then
      return { t = "look", node = inner, neg = true }, false
    end
    return inner, true
  elseif c == 91 then -- [
    return self:parseClass(), true
  elseif c == 46 then -- .
    return { t = "any" }, true
  elseif c == 94 then -- ^
    return { t = "bol" }, false
  elseif c == 36 then -- $
    return { t = "eol" }, false
  elseif c == 92 then -- backslash
    local nxt = self:peek()
    if nxt == 98 then -- \b
      self.pos = self.pos + 1
      return { t = "wordb", neg = false }, false
    elseif nxt == 66 then -- \B
      self.pos = self.pos + 1
      return { t = "wordb", neg = true }, false
    end
    local e = self:parseEscape(false)
    if type(e) == "table" then
      return { t = "class", items = { e }, neg = false }, true
    end
    return { t = "char", cp = e }, true
  elseif c == 42 or c == 43 or c == 63 then
    perr(self, "nothing to repeat")
  elseif c == 123 then
    perr(self, "unexpected { (write \\{ for a literal brace)")
  elseif c == 41 then
    perr(self, "unmatched )")
  end
  return { t = "char", cp = c }, true
end

function Parser:parseQuantified()
  local atom, quantifiable = self:parseAtom()
  local c = self:peek()
  local min, max
  if c == 42 then
    min, max = 0, nil
    self.pos = self.pos + 1
  elseif c == 43 then
    min, max = 1, nil
    self.pos = self.pos + 1
  elseif c == 63 then
    min, max = 0, 1
    self.pos = self.pos + 1
  elseif c == 123 then
    local lo, hi, ok = self:tryBraces()
    if not ok then
      -- std::regex (Noctalia's native filters) rejects a stray brace
      perr(self, "invalid {n,m} quantifier (write \\{ for a literal brace)")
    end
    min, max = lo, hi
  end
  if min == nil then
    return atom
  end
  if not quantifiable then
    perr(self, "nothing to repeat")
  end
  local greedy = true
  if self:peek() == 63 then
    greedy = false
    self.pos = self.pos + 1
  end
  return { t = "rep", node = atom, min = min, max = max, greedy = greedy }
end

function Parser:parseSeq()
  local list = {}
  while not self:eof() do
    local c = self:peek()
    if c == 124 or c == 41 then -- | or )
      break
    end
    table.insert(list, self:parseQuantified())
  end
  if #list == 1 then
    return list[1]
  end
  return { t = "seq", list = list }
end

function Parser:parseAlt()
  local alts = { self:parseSeq() }
  while self:peek() == 124 do
    self.pos = self.pos + 1
    table.insert(alts, self:parseSeq())
  end
  if #alts == 1 then
    return alts[1]
  end
  return { t = "alt", list = alts }
end

-- ---------------------------------------------------------------------------
-- Compiler: AST -> matcher closures.
--
-- Every compiled node is `fn(i, k) -> bool`: try to match at subject index i and
-- call continuation k(j) with the index after the match. Single-codepoint nodes
-- also expose a `test(cp)` predicate so repetitions of them run iteratively
-- (no recursion per repeated character).

local function compile(ast, icase)
  local st = { s = nil, n = 0, steps = 0 }

  local function tick()
    local steps = st.steps + 1
    st.steps = steps
    if steps > MAX_STEPS then
      error({ regexBudget = true }, 0)
    end
  end

  local function classTest(node)
    local items = node.items
    local neg = node.neg
    return function(cp)
      local hit = false
      for idx = 1, #items do
        local it = items[idx]
        if it.pred then
          local r = it.pred(cp)
          if it.neg then
            r = not r
          end
          if r then
            hit = true
            break
          end
        else
          local lo, hi = it[1], it[2]
          if cp >= lo and cp <= hi then
            hit = true
            break
          end
          if icase then
            -- "[a-z]" against "Q" and "[A-Z]" against "q"
            local lower = fold(cp)
            local upper = unfold(cp)
            if (lower >= lo and lower <= hi) or (upper >= lo and upper <= hi) then
              hit = true
              break
            end
          end
        end
      end
      if neg then
        return not hit
      end
      return hit
    end
  end

  local build

  local function single(test)
    local fn = function(i, k)
      tick()
      local cp = st.s[i]
      if cp ~= nil and test(cp) then
        return k(i + 1)
      end
      return false
    end
    return fn, test
  end

  build = function(node)
    local t = node.t
    if t == "char" then
      local want = node.cp
      if icase then
        want = fold(want)
        return single(function(cp)
          return fold(cp) == want
        end)
      end
      return single(function(cp)
        return cp == want
      end)
    elseif t == "any" then
      return single(function(cp)
        return not isLineTerminator(cp)
      end)
    elseif t == "class" then
      return single(classTest(node))
    elseif t == "bol" then
      return function(i, k)
        if i == 1 then
          return k(i)
        end
        return false
      end
    elseif t == "eol" then
      return function(i, k)
        if i == st.n + 1 then
          return k(i)
        end
        return false
      end
    elseif t == "wordb" then
      local neg = node.neg
      return function(i, k)
        local a = isWord(st.s[i - 1])
        local b = isWord(st.s[i])
        local at = a ~= b
        if neg then
          at = not at
        end
        if at then
          return k(i)
        end
        return false
      end
    elseif t == "look" then
      local inner = build(node.node)
      local neg = node.neg
      local accept = function()
        return true
      end
      return function(i, k)
        local hit = inner(i, accept)
        if neg then
          hit = not hit
        end
        if hit then
          return k(i)
        end
        return false
      end
    elseif t == "seq" then
      local parts = {}
      for idx = 1, #node.list do
        parts[idx] = build(node.list[idx])
      end
      local count = #parts
      local function step(idx, i, k)
        if idx > count then
          return k(i)
        end
        local part = parts[idx]
        return part(i, function(j)
          return step(idx + 1, j, k)
        end)
      end
      return function(i, k)
        return step(1, i, k)
      end
    elseif t == "alt" then
      local alts = {}
      for idx = 1, #node.list do
        alts[idx] = build(node.list[idx])
      end
      return function(i, k)
        for idx = 1, #alts do
          if alts[idx](i, k) then
            return true
          end
        end
        return false
      end
    elseif t == "rep" then
      local inner, test = build(node.node)
      local min, max, greedy = node.min, node.max, node.greedy
      if test then
        -- Fast path: repetition of a single-codepoint node.
        return function(i, k)
          local s = st.s
          local limit = st.n + 1 - i
          if max ~= nil and max < limit then
            limit = max
          end
          local count = 0
          while count < limit do
            tick()
            if not test(s[i + count]) then
              break
            end
            count = count + 1
          end
          if count < min then
            return false
          end
          if greedy then
            for c = count, min, -1 do
              if k(i + c) then
                return true
              end
            end
          else
            for c = min, count do
              if k(i + c) then
                return true
              end
            end
          end
          return false
        end
      end
      -- General path: recursive backtracking with an empty-iteration guard.
      local function try(count, pos, k)
        tick()
        if count < min then
          return inner(pos, function(j)
            return try(count + 1, j, k)
          end)
        end
        local canMore = max == nil or count < max
        local more = function(j)
          if j == pos then
            return false -- zero-length iteration: stop looping
          end
          return try(count + 1, j, k)
        end
        if greedy then
          if canMore and inner(pos, more) then
            return true
          end
          return k(pos)
        end
        if k(pos) then
          return true
        end
        if canMore then
          return inner(pos, more)
        end
        return false
      end
      return function(i, k)
        return try(0, i, k)
      end
    end
    error("regex: unknown node " .. tostring(t))
  end

  local root = build(ast)
  local anchored = ast.t == "bol" or (ast.t == "seq" and ast.list[1] ~= nil and ast.list[1].t == "bol")
  local accept = function()
    return true
  end

  return function(subject)
    local s, n = decode(subject)
    if n > MAX_SUBJECT then
      n = MAX_SUBJECT
      for idx = MAX_SUBJECT + 1, #s do
        s[idx] = nil
      end
    end
    st.s = s
    st.n = n
    st.steps = 0
    local ok, res = pcall(function()
      local last = anchored and 1 or n + 1
      for start = 1, last do
        if root(start, accept) then
          return true
        end
      end
      return false
    end)
    st.s = nil
    if ok then
      return res
    end
    if type(res) == "table" and res.regexBudget then
      return false, "backtracking budget exceeded"
    end
    error(res, 0)
  end
end

-- ---------------------------------------------------------------------------
-- Public API

-- Compiles `pattern`. Options: { icase = bool }.
-- Returns a matcher object with :test(subject) -> bool, or nil and an error.
function M.compile(pattern, opts)
  if type(pattern) ~= "string" then
    return nil, "pattern must be a string"
  end
  local cps, n = decode(pattern)
  local p = setmetatable({ cps = cps, n = n, pos = 1 }, Parser)
  local ok, ast = pcall(function()
    local tree = p:parseAlt()
    if not p:eof() then
      perr(p, "unmatched )")
    end
    return tree
  end)
  if not ok then
    if type(ast) == "table" and ast.regexError then
      return nil, ast.regexError
    end
    return nil, tostring(ast)
  end
  local fn = compile(ast, opts ~= nil and opts.icase == true)
  return {
    source = pattern,
    test = function(_self, subject)
      return fn(subject or "")
    end,
  }
end

local META = {}
for ch in string.gmatch("\\^$.|?*+()[]{}/", ".") do
  META[ch] = true
end

-- Escapes a literal string for use inside a pattern.
function M.escape(str)
  return (string.gsub(str, ".", function(ch)
    if META[ch] then
      return "\\" .. ch
    end
    return ch
  end))
end

-- Converts a shell-style glob (fnmatch: * ? [abc] [!abc] [a-z] and \ escapes)
-- into an anchored ECMAScript pattern. `*` and `?` also match newlines, since
-- notification bodies are often multi-line.
function M.fromGlob(glob)
  local out = { "^(?:" }
  local chars = {}
  for _, cp in utf8.codes(glob) do
    table.insert(chars, utf8.char(cp))
  end
  local i = 1
  local n = #chars
  while i <= n do
    local ch = chars[i]
    if ch == "*" then
      table.insert(out, "[\\s\\S]*")
    elseif ch == "?" then
      table.insert(out, "[\\s\\S]")
    elseif ch == "\\" and i < n then
      i = i + 1
      table.insert(out, M.escape(chars[i]))
    elseif ch == "[" then
      -- find the closing bracket; ']' right after '[' or '[!' is literal
      local j = i + 1
      if chars[j] == "!" or chars[j] == "^" then
        j = j + 1
      end
      if chars[j] == "]" then
        j = j + 1
      end
      while j <= n and chars[j] ~= "]" do
        j = j + 1
      end
      if j > n then
        table.insert(out, "\\[")
      else
        local body = { "[" }
        local k = i + 1
        if chars[k] == "!" or chars[k] == "^" then
          table.insert(body, "^")
          k = k + 1
        end
        while k < j do
          local c = chars[k]
          if c == "\\" or c == "]" or c == "[" or c == "^" then
            table.insert(body, "\\" .. c)
          else
            table.insert(body, c)
          end
          k = k + 1
        end
        table.insert(body, "]")
        table.insert(out, table.concat(body))
        i = j
      end
    else
      table.insert(out, M.escape(ch))
    end
    i = i + 1
  end
  table.insert(out, ")$")
  return table.concat(out)
end

-- True when the glob has no wildcard characters at all.
function M.globIsLiteral(glob)
  return string.find(glob, "[%*%?%[\\]") == nil
end

return M
