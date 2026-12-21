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
  t.case("catalog: matches plugin.toml", function()
    local manifest = read("notification-rules/plugin.toml")
    local catalog = read("catalog.toml"):gsub("^.-\n%[%[plugin%]%]\n", "\n")
    for _, key in ipairs({ "id", "name", "version", "plugin_api", "author", "license", "icon", "description", "tags", "dependencies" }) do
      t.eq(field(catalog, key), field(manifest, key), key)
    end
  end)
end
