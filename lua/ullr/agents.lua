local state    = require('ullr.state')
local diff     = require('ullr.diff')
local comment  = require('ullr.comment')
local registry = require('ullr.agents.registry')
local runner   = require('ullr.agents.runner')
local monitor  = require('ullr.agents.monitor')

local M = {}

-- Types we recognize in agent output. Unknown values fall back to SUGGESTION,
-- the middle-ground default.
local VALID_TYPE = { ISSUE = true, SUGGESTION = true, NOTE = true }

-- Normalize a raw finding from the runner into the shape state.add expects.
-- Source is the agent name — the finding itself doesn't carry it.
local function to_comment(f, source)
  local t = (f.type or 'SUGGESTION'):upper()
  if not VALID_TYPE[t] then t = 'SUGGESTION' end

  local text = f.title or ''
  if f.description and f.description ~= '' then
    text = text ~= '' and (text .. ': ' .. f.description) or f.description
  end
  -- `fix` is folded into `text` with a `**Fix:**` marker. Kept as a literal
  -- string so it survives edits and exports without special-casing, and so
  -- future parsers can grep for the marker if structured access is needed.
  if f.fix and f.fix ~= '' then
    text = text ~= '' and (text .. '\n\n**Fix:** ' .. f.fix) or ('**Fix:** ' .. f.fix)
  end

  return {
    file       = f.file,
    line_start = f.line_start,
    line_end   = f.line_end or f.line_start,
    title      = f.title,
    text       = text,
    source     = source,
    type       = t,
    status     = 'pending',
  }
end

-- Inject a batch of findings into state, deduping against declined items.
-- Returns the count actually added. Renders buffers once at the end.
local function inject(findings, source)
  local decl_set = {}
  for _, fp in ipairs(state.declined_fingerprints()) do decl_set[fp] = true end

  local added = 0
  for _, f in ipairs(findings) do
    local c = to_comment(f, source)
    if c.file and c.line_start and not decl_set[state.fingerprint(c)] then
      state.add(c)
      added = added + 1
    end
  end
  if added > 0 then comment.render_all() end
  return added
end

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
      local added = inject(findings, name)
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
