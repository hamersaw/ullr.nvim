-- Raw stream-json capture for debugging. A bounded in-memory ring that the
-- runner appends to on every parsed line; `:UllrAgentsLog` renders the
-- current contents into a scratch buffer.

local M = {}

local MAX_LINES = 10000

-- Ring of { agent = name, line = raw_json_string, ts = hrtime_ns }.
local ring = {}
local head = 1  -- next slot to write
local len = 0

local log_buf  -- scratch buffer id, nil when closed
local log_win  -- window id when split is open
local log_timer
local filter   -- set of agent names to show; nil = show all

function M.append(agent_name, raw_line)
  ring[head] = { agent = agent_name, line = raw_line, ts = vim.loop.hrtime() }
  head = head + 1
  if head > MAX_LINES then head = 1 end
  if len < MAX_LINES then len = len + 1 end
end

function M.clear()
  ring = {}; head = 1; len = 0
  if log_buf and vim.api.nvim_buf_is_valid(log_buf) then
    vim.bo[log_buf].modifiable = true
    vim.api.nvim_buf_set_lines(log_buf, 0, -1, false, {})
    vim.bo[log_buf].modifiable = false
  end
end

-- Walk the ring in insertion order, oldest → newest.
local function snapshot()
  local out = {}
  if len < MAX_LINES then
    for i = 1, len do out[#out + 1] = ring[i] end
  else
    for i = head, MAX_LINES do out[#out + 1] = ring[i] end
    for i = 1, head - 1 do out[#out + 1] = ring[i] end
  end
  return out
end

local function format_entry(e, t0)
  local dt = (e.ts - t0) / 1e9
  return string.format('[%7.2fs][%-10s] %s', dt, e.agent, e.line)
end

local STATE_ICON = {
  pending = '·',
  running = '⟳',
  done    = '✓',
  error   = '✗',
}

-- Build the header block (progress summary + separator). Returns a list of
-- strings, possibly empty when no session info is available.
local function header_lines()
  local ok, monitor = pcall(require, 'ullr.agents.monitor')
  if not ok then return {} end
  local snap = monitor.snapshot()
  if not snap then
    return { '[ullr] no active run', string.rep('─', 60) }
  end

  local status = snap.active
    and string.format('[ullr] running  %ds', math.floor(snap.elapsed_s))
    or  string.format('[ullr] complete (%.1fs)', snap.elapsed_s)

  local lines = { status }
  for _, name in ipairs(snap.order) do
    if not filter or filter[name] then
      local a = snap.agents[name]
      local icon = STATE_ICON[a.state] or '?'
      local trailer
      if a.state == 'running' then
        trailer = a.tool and ('⟳ ' .. a.tool) or '⟳ working'
      elseif a.state == 'done' then
        trailer = string.format('✓ %d finding%s', a.count or 0, (a.count or 0) == 1 and '' or 's')
      elseif a.state == 'error' then
        trailer = '✗ ' .. (a.err or 'error')
      else
        trailer = '· queued'
      end
      lines[#lines + 1] = string.format('  %-10s %s', name, trailer)
      _ = icon  -- kept for future highlight grouping
    end
  end
  lines[#lines + 1] = string.rep('─', 60)
  return lines
end

local function render()
  if not log_buf or not vim.api.nvim_buf_is_valid(log_buf) then return end
  local entries = snapshot()
  local t0 = #entries > 0 and entries[1].ts or vim.loop.hrtime()

  local lines = header_lines()
  local events_start = #lines

  for _, e in ipairs(entries) do
    if not filter or filter[e.agent] then
      lines[#lines + 1] = format_entry(e, t0)
    end
  end
  if #lines == events_start then
    lines[#lines + 1] = filter
      and ('(no events yet for: ' .. table.concat(vim.tbl_keys(filter), ', ') .. ')')
      or '(no events yet)'
  end
  vim.bo[log_buf].modifiable = true
  vim.api.nvim_buf_set_lines(log_buf, 0, -1, false, lines)
  vim.bo[log_buf].modifiable = false

  -- Keep the view pinned to the bottom while the split is visible.
  if log_win and vim.api.nvim_win_is_valid(log_win) then
    vim.api.nvim_win_set_cursor(log_win, { math.max(1, #lines), 0 })
  end
end

local function start_refresh()
  if log_timer then return end
  log_timer = vim.loop.new_timer()
  log_timer:start(0, 750, vim.schedule_wrap(function()
    if not log_win or not vim.api.nvim_win_is_valid(log_win) then
      if log_timer then log_timer:stop(); log_timer:close(); log_timer = nil end
      return
    end
    render()
  end))
end

-- names: optional list of agent names to restrict output to. nil = show all.
function M.open(names)
  if names and #names > 0 then
    filter = {}
    for _, n in ipairs(names) do filter[n] = true end
  else
    filter = nil
  end

  if log_buf and vim.api.nvim_buf_is_valid(log_buf)
     and log_win and vim.api.nvim_win_is_valid(log_win) then
    vim.api.nvim_set_current_win(log_win)
    render()
    return
  end

  if not log_buf or not vim.api.nvim_buf_is_valid(log_buf) then
    log_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[log_buf].buftype = 'nofile'
    vim.bo[log_buf].bufhidden = 'hide'
    vim.bo[log_buf].swapfile = false
    pcall(vim.api.nvim_buf_set_name, log_buf, 'ullr://agents.log')
    vim.bo[log_buf].filetype = 'json'
  end

  vim.cmd('botright 15split')
  log_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(log_win, log_buf)
  vim.wo[log_win].wrap = false
  vim.wo[log_win].number = false
  vim.wo[log_win].relativenumber = false

  render()
  start_refresh()
end

return M
