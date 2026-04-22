-- Live agent-status UI. A compact floating window in the top-right corner
-- with one line per agent. Auto-closes shortly after all agents finish.
--
-- Public API:
--   M.open(names)                 — start a monitor session for these agents
--   M.handlers()                  — returns a callback table compatible with
--                                   runner.run_all/run_one's `on` parameter
--   M.close()                     — tear down early
--   M.status()                    — returns a flat string for statusline use

local M = {}

local STATE_ICON = {
  pending = '·',
  running = '⟳',
  done    = '✓',
  error   = '✗',
}

local session = nil

local function new_session(names)
  local agents = {}
  for _, n in ipairs(names) do
    agents[n] = { state = 'pending', tool = nil, count = 0, err = nil }
  end
  return {
    agents = agents,
    order  = vim.deepcopy(names),
    win    = nil,
    buf    = nil,
    started_at = vim.loop.hrtime(),
  }
end

local function ensure_window(s)
  if s.win and vim.api.nvim_win_is_valid(s.win) then return end
  s.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[s.buf].bufhidden = 'wipe'
  vim.bo[s.buf].buftype = 'nofile'

  local width = 40
  local height = #s.order + 2

  local ok, win = pcall(vim.api.nvim_open_win, s.buf, false, {
    relative  = 'editor',
    anchor    = 'NE',
    row       = 0,
    col       = vim.o.columns,
    width     = width,
    height    = height,
    style     = 'minimal',
    border    = 'rounded',
    title     = ' ullr ',
    title_pos = 'left',
    focusable = false,
    noautocmd = true,
  })
  if not ok then
    vim.notify('[ullr] monitor window failed: ' .. tostring(win), vim.log.levels.ERROR)
    return
  end
  s.win = win
  vim.wo[s.win].wrap = false
  vim.wo[s.win].winhl = 'Normal:NormalFloat,FloatBorder:FloatBorder'
end

local function render(s)
  if not s.buf or not vim.api.nvim_buf_is_valid(s.buf) then return end

  local elapsed = math.floor((vim.loop.hrtime() - s.started_at) / 1e9)
  local lines = { string.format('  running   %ds', elapsed), string.rep('─', 34) }

  for _, name in ipairs(s.order) do
    local a = s.agents[name]
    local icon = STATE_ICON[a.state] or '?'
    local trailer
    if a.state == 'running' then
      trailer = a.tool and ('⟳ ' .. a.tool) or '⟳ working'
    elseif a.state == 'done' then
      trailer = string.format('✓ %d finding%s', a.count, a.count == 1 and '' or 's')
    elseif a.state == 'error' then
      trailer = '✗ ' .. (a.err or 'error')
    else
      trailer = '· queued'
    end
    lines[#lines + 1] = string.format(' %-10s %s', name, trailer)
    _ = icon  -- reserved for future highlight grouping
  end

  vim.bo[s.buf].modifiable = true
  vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, lines)
  vim.bo[s.buf].modifiable = false
end

local function terminal_status(s)
  local all_done, any_error = true, false
  for _, a in pairs(s.agents) do
    if a.state == 'error' then any_error = true end
    if a.state ~= 'done' and a.state ~= 'error' then all_done = false end
  end
  return all_done, any_error
end

local tick_timer

local function start_ticker(s)
  if tick_timer then tick_timer:stop(); tick_timer:close(); tick_timer = nil end
  tick_timer = vim.loop.new_timer()
  tick_timer:start(0, 500, vim.schedule_wrap(function()
    if not session or session ~= s then return end
    render(s)
    local all_done, any_error = terminal_status(s)
    if all_done then
      if tick_timer then tick_timer:stop(); tick_timer:close(); tick_timer = nil end
      if any_error then
        -- Leave window up so the user can actually read the error. Close via
        -- :UllrAgentsStatusClose (or re-run — open() calls close() first).
        return
      end
      vim.defer_fn(function()
        if session == s then M.close() end
      end, 3000)
    end
  end))
end

function M.open(names)
  M.close()
  session = new_session(names)
  ensure_window(session)
  render(session)
  start_ticker(session)
  return session
end

function M.close()
  if tick_timer then tick_timer:stop(); tick_timer:close(); tick_timer = nil end
  if session and session.win and vim.api.nvim_win_is_valid(session.win) then
    pcall(vim.api.nvim_win_close, session.win, true)
  end
  session = nil
end

-- Returns a handler table suitable for runner.run_all's `on` argument. The
-- handlers mutate the current session in place and trigger a redraw.
function M.handlers()
  local function touch(name, patch)
    if not session or not session.agents[name] then return end
    for k, v in pairs(patch) do session.agents[name][k] = v end
    render(session)
  end

  return {
    start = function(name)           touch(name, { state = 'running' }) end,
    tool  = function(name, tool)     touch(name, { state = 'running', tool = tool }) end,
    text  = function(_name, _chunk)  -- no-op for now; token-level ticker is overkill
    end,
    done  = function(name, findings) touch(name, { state = 'done', count = #findings, tool = nil }) end,
    error = function(name, msg)      touch(name, { state = 'error', err = msg }) end,
  }
end

function M.status()
  if not session then return '' end
  local parts = {}
  for _, name in ipairs(session.order) do
    local a = session.agents[name]
    parts[#parts + 1] = name .. ' ' .. (STATE_ICON[a.state] or '?')
  end
  return '[ullr] ' .. table.concat(parts, '  ')
end

-- Read-only view of the current session for other modules (e.g. the log
-- buffer's progress header). Returns nil when no run is active.
function M.snapshot()
  if not session then return nil end
  local elapsed_s = (vim.loop.hrtime() - session.started_at) / 1e9
  local agents = {}
  for name, a in pairs(session.agents) do
    agents[name] = { state = a.state, tool = a.tool, count = a.count, err = a.err }
  end
  local all_done = true
  for _, a in pairs(session.agents) do
    if a.state ~= 'done' and a.state ~= 'error' then all_done = false; break end
  end
  return {
    order     = vim.deepcopy(session.order),
    agents    = agents,
    elapsed_s = elapsed_s,
    active    = not all_done,
  }
end

return M
