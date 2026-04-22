-- Agent discovery + frontmatter parsing.
--
-- An agent is a markdown file with YAML-ish frontmatter:
--   ---
--   name: bugs
--   model: opus
--   ---
--   <prompt body>
--
-- Registry is built from three inputs (applied in order):
--   1. default dir (agents/ in the plugin root)
--   2. config.extra  — extra { name, path, model? } entries
--   3. config.override — replace a built-in's path/model
--   4. config.disable — drop names entirely

local M = {}

-- Plugin root — resolved from this file's own location so the user doesn't
-- have to tell us where the plugin lives.
-- /plugin-root/lua/ullr/agents/registry.lua → /plugin-root
local function plugin_root()
  local src = debug.getinfo(1, 'S').source
  if src:sub(1, 1) == '@' then src = src:sub(2) end
  return vim.fn.fnamemodify(src, ':h:h:h:h')
end
M._plugin_root = plugin_root

local function read_file(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local content = f:read('*a'); f:close()
  return content
end

-- Parse `---\nkey: value\n...\n---\n<body>`. Returns (meta_table, body_string).
-- If there's no frontmatter, meta is {} and body is the full content.
local function parse_frontmatter(content)
  local meta, body_start = {}, 1
  if content:sub(1, 4) == '---\n' then
    local _, fence_end = content:find('\n---\n', 5, true)
    if fence_end then
      local fm = content:sub(5, fence_end - 5)
      for k, v in fm:gmatch('(%w+)%s*:%s*([^\n]+)') do
        meta[k] = v:gsub('^%s+', ''):gsub('%s+$', '')
      end
      body_start = fence_end + 1
    end
  end
  return meta, content:sub(body_start)
end
M._parse_frontmatter = parse_frontmatter

local function load_agent_file(path)
  local content = read_file(path)
  if not content then return nil, 'cannot read ' .. path end

  local meta, body = parse_frontmatter(content)
  local name = meta.name or vim.fn.fnamemodify(path, ':t:r')
  if not name or name == '' then return nil, 'agent at ' .. path .. ' has no name' end

  return {
    name  = name,
    model = meta.model,   -- may be nil; runner applies a default
    path  = path,
    body  = body,
  }
end

-- Scan a directory for `*.md` agent files. Silently skips unreadable ones.
local function scan_dir(dir)
  local found = {}
  if vim.fn.isdirectory(dir) == 0 then return found end
  for _, path in ipairs(vim.fn.glob(dir .. '/*.md', false, true)) do
    local agent, err = load_agent_file(path)
    if agent then
      found[#found + 1] = agent
    else
      vim.notify('[ullr] skipping agent: ' .. (err or 'unknown'), vim.log.levels.WARN)
    end
  end
  return found
end

-- Resolve the final agent set from config.
--
-- cfg shape (all optional):
--   {
--     dir      = '<path>',         -- default agent dir; defaults to <plugin>/agents
--     disable  = { 'compliance' }, -- names to exclude
--     override = { perf = { path = '...', model = '...' } },
--     extra    = { { name = 'security', path = '...', model = 'opus' } },
--   }
function M.load(cfg)
  cfg = cfg or {}
  local dir = cfg.dir or (plugin_root() .. '/agents')

  local by_name = {}
  for _, a in ipairs(scan_dir(dir)) do by_name[a.name] = a end

  for _, extra in ipairs(cfg.extra or {}) do
    local agent, err = load_agent_file(vim.fn.expand(extra.path))
    if agent then
      if extra.name  then agent.name  = extra.name  end
      if extra.model then agent.model = extra.model end
      by_name[agent.name] = agent
    else
      vim.notify('[ullr] extra agent failed: ' .. (err or 'unknown'), vim.log.levels.WARN)
    end
  end

  for name, ov in pairs(cfg.override or {}) do
    local existing = by_name[name]
    if ov.path then
      local agent, err = load_agent_file(vim.fn.expand(ov.path))
      if agent then
        agent.name = name
        if ov.model then agent.model = ov.model end
        by_name[name] = agent
      else
        vim.notify('[ullr] override failed for ' .. name .. ': ' .. (err or ''), vim.log.levels.WARN)
      end
    elseif existing and ov.model then
      existing.model = ov.model
    end
  end

  for _, name in ipairs(cfg.disable or {}) do by_name[name] = nil end

  return by_name
end

-- Resolve an action (e.g. "review", "bugs") into a list of agent names.
-- Built-in rules:
--   "review" → every registered agent
--   "<name>" → just that agent, if registered
--   "<user-defined-action>" → whatever the user mapped in cfg.actions
function M.resolve_action(action, by_name, actions_cfg)
  actions_cfg = actions_cfg or {}
  if actions_cfg[action] then return actions_cfg[action] end

  if action == 'review' then
    local all = {}
    for name, _ in pairs(by_name) do all[#all + 1] = name end
    table.sort(all)  -- stable order for display
    return all
  end

  if by_name[action] then return { action } end
  return nil, 'unknown action: ' .. action
end

return M
