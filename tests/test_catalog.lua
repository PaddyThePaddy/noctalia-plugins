-- catalog.toml must agree with each plugin.toml, or Noctalia lists one
-- version and installs another.
return function(t)
  local root = ROOT or "."
  local function read(p)
    local f = assert(io.open(root .. "/" .. p))
    local s = f:read("a")
    f:close()
    return s
  end
  -- top-level keys only: the part before the first [table]
  local function field(text, key)
    local head = "\n" .. (text:match("^(.-)\n%[") or text)
    return head:match("\n" .. key .. "%s*=%s*([^\n]+)")
  end

  -- split catalog.toml into its [[plugin]] rows
  local rows = {}
  local text = read("catalog.toml")
  local starts = {}
  for pos in text:gmatch("()%[%[plugin%]%]\n") do
    table.insert(starts, pos)
  end
  for i, s in ipairs(starts) do
    local e = (starts[i + 1] or (#text + 1)) - 1
    table.insert(rows, "\n" .. text:sub(s, e):gsub("^%[%[plugin%]%]\n", ""))
  end

  t.case("catalog: one row per plugin", function()
    local dirs = 0
    local ls = assert(io.popen("ls -d " .. root .. "/*/plugin.toml 2>/dev/null"))
    for _ in ls:lines() do
      dirs = dirs + 1
    end
    ls:close()
    t.truthy(dirs > 0, "plugin folders found")
    t.eq(#rows, dirs, "every folder with a plugin.toml has a catalog row")
  end)

  for _, row in ipairs(rows) do
    local id = field(row, "id")
    local dir = id and id:match('^"[^/]+/([^"]+)"$')
    t.case("catalog: " .. tostring(dir) .. " matches plugin.toml", function()
      t.truthy(dir, "catalog row has an id")
      local manifest = read(dir .. "/plugin.toml")
      for _, key in ipairs({ "id", "name", "version", "plugin_api", "author", "license", "icon", "description", "tags", "dependencies" }) do
        t.eq(field(row, key), field(manifest, key), key)
      end
    end)
  end
end
