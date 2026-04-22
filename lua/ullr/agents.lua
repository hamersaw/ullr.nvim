local state    = require('ullr.state')
local diff     = require('ullr.diff')
local comment  = require('ullr.comment')
local registry = require('ullr.agents.registry')
local runner   = require('ullr.agents.runner')
local monitor  = require('ullr.agents.monitor')

local M = {}

-- Severities we recognize. Anything else from an agent is normalized to 'low'.
local VALID_SEVERITY = { critical = true, high = true, medium = true, low = true }

-- ---------------------------------------------------------------------------
-- Legacy markdown-output parser (kept for fixtures + the old /ullr skill path)
-- ---------------------------------------------------------------------------

local function parse_findings_md(output)
  local findings = {}
  local severity = nil
  local lines = vim.split(output, '\n', { plain = true })
  local i = 1
  while i <= #lines do
    local line = lines[i]:gsub('—', '-'):gsub('–', '-')
    local sev = line:match('^##%s+(%w+)%s*$')
    if sev and (sev == 'Critical' or sev == 'High' or sev == 'Medium' or sev == 'Low') then
      severity = sev:lower()
      i = i + 1
    else
      local agents, title, file, start_s, end_s = line:match(
        '^%-%s+%[([^%]]+)%]%s+%*%*(.-)%*%*%s+%-%s+([^:]+):(%d+)%-?(%d*)%s*$'
      )
      if agents and title and file and start_s then
        local desc_parts, fix = {}, nil
        local j = i + 1
        while j <= #lines do
          local l = lines[j]
          if l == '' or not l:match('^%s') then break end
          local fix_match = l:match('^%s*%*%*Fix:%*%*%s*(.*)$')
          if fix_match then
            fix = fix_match
          else
            local stripped = l:gsub('^%s+', '')
            if stripped ~= '' then desc_parts[#desc_parts + 1] = stripped end
          end
          j = j + 1
        end
        local first = agents:match('^(%w+)')
        local ls = tonumber(start_s)
        local le = end_s ~= '' and tonumber(end_s) or ls
        findings[#findings + 1] = {
          source      = first or 'bugs',
          severity    = severity,
          file        = file,
          line_start  = ls,
          line_end    = le,
          title       = title,
          description = table.concat(desc_parts, ' '),
          fix         = fix,
        }
        i = j
      else
        i = i + 1
      end
    end
  end
  return findings
end
M._parse_findings = parse_findings_md

-- ---------------------------------------------------------------------------
-- Shared injection path — turns a list of findings into pending comments.
-- ---------------------------------------------------------------------------

-- Normalize a raw finding (from either JSON runner or markdown parser) into
-- the shape state.add expects. Source is required — the caller supplies it
-- since the finding itself doesn't know which agent emitted it.
local function to_comment(f, source)
  local sev = (f.severity or 'low'):lower()
  if not VALID_SEVERITY[sev] then sev = 'low' end

  local text = f.title or ''
  if f.description and f.description ~= '' then
    text = text ~= '' and (text .. ': ' .. f.description) or f.description
  end

  return {
    file       = f.file,
    line_start = f.line_start,
    line_end   = f.line_end or f.line_start,
    title      = f.title,
    text       = text,
    source     = source,
    severity   = sev,
    fix        = f.fix,
    status     = 'pending',
  }
end

-- Inject a batch of findings into state, deduping against declined items.
-- Returns the count actually added. Renders buffers once at the end.
local function inject(findings, source_for_finding)
  local decl_set = {}
  for _, fp in ipairs(state.declined_fingerprints()) do decl_set[fp] = true end

  local added = 0
  for _, f in ipairs(findings) do
    local c = to_comment(f, source_for_finding(f))
    if c.file and c.line_start and not decl_set[state.fingerprint(c)] then
      state.add(c)
      added = added + 1
    end
  end
  if added > 0 then comment.render_all() end
  return added
end

-- Back-compat: parse skill markdown and inject.
function M.inject_from_text(output)
  local findings = parse_findings_md(output or '')
  if #findings == 0 then
    vim.notify('[ullr] no findings')
    return 0
  end
  local added = inject(findings, function(f) return f.source or 'bugs' end)
  vim.notify(string.format('[ullr] %d findings added', added))
  return added
end

function M.run_from_fixture(path)
  path = vim.fn.expand(path)
  local f, err = io.open(path, 'r')
  if not f then
    vim.notify('[ullr] cannot read fixture: ' .. (err or path), vim.log.levels.ERROR)
    return
  end
  local output = f:read('*a'); f:close()
  M.inject_from_text(output)
end

-- ---------------------------------------------------------------------------
-- New decoupled run path — registry + runner + monitor
-- ---------------------------------------------------------------------------

local function read_optional(path)
  local f = io.open(path, 'r')
  if not f then return nil end
  local content = f:read('*a'); f:close()
  return content
end

local function build_context(root, declined)
  return {
    cwd            = root,
    diff           = diff.annotated_full_diff(),
    changed_files  = diff.changed_files(),
    claude_md      = read_optional(root .. '/CLAUDE.md'),
    agents_md      = read_optional(root .. '/AGENTS.md'),
    declined       = declined,
  }
end

function M.run(action, user_cfg)
  action = action or 'review'

  local root = diff.repo_root()
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR); return
  end

  local cfg = (user_cfg or require('ullr').config.agents) or {}

  local by_name = registry.load(cfg)
  if next(by_name) == nil then
    vim.notify('[ullr] no agents registered — check config.agents', vim.log.levels.ERROR)
    return
  end

  local names, err = registry.resolve_action(action, by_name, cfg.actions)
  if not names then
    vim.notify('[ullr] ' .. err, vim.log.levels.ERROR); return
  end

  local selected = {}
  for _, n in ipairs(names) do selected[#selected + 1] = by_name[n] end

  local ctx = build_context(root, state.declined_fingerprints())

  monitor.open(names)
  local handlers = monitor.handlers()

  -- Wrap the `done` handler so findings are injected as each agent finishes —
  -- incremental UX, not all-or-nothing at the end.
  local orig_done = handlers.done
  handlers.done = function(name, findings, raw)
    orig_done(name, findings, raw)
    vim.schedule(function()
      local added = inject(findings, function() return name end)
      if added > 0 then
        vim.notify(string.format('[ullr] %s: %d findings', name, added))
      end
    end)
  end

  vim.notify(string.format('[ullr] running %d agent%s: %s',
    #selected, #selected == 1 and '' or 's', table.concat(names, ', ')))

  runner.run_all(selected, ctx, handlers)
end

-- Status string for statusline users: `require('ullr.agents').status()`
function M.status() return monitor.status() end

return M
