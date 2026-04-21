local state = require('ullr.state')

local M = {}

-- A comment is exportable when it's a human comment (always kept) or an agent
-- comment that was explicitly accepted. Pending agent comments block export
-- outright — the user must triage before we feed anything to claude.
local function is_exportable(c)
  return c.source == 'human' or c.status == 'accepted'
end

local function is_pending_agent(c)
  return c.source ~= 'human' and c.status == 'pending'
end

local PREAMBLE = '# Review follow-ups — apply each bullet as a change; bullets are grouped by file.\n'

local function range_marker(c)
  if c.line_start == c.line_end then
    return 'L' .. c.line_start
  end
  return 'L' .. c.line_start .. '-' .. c.line_end
end

-- Group comments by file so Claude can load each file's context once.
local function group_by_file(comments)
  local groups, order = {}, {}
  for _, c in ipairs(comments) do
    if not groups[c.file] then
      groups[c.file] = {}
      order[#order + 1] = c.file
    end
    table.insert(groups[c.file], c)
  end
  -- Keep bullets within a file sorted by line.
  for _, bucket in pairs(groups) do
    table.sort(bucket, function(a, b)
      if a.line_start ~= b.line_start then return a.line_start < b.line_start end
      return a.line_end < b.line_end
    end)
  end
  return groups, order
end

local function format_bullet(c)
  local out = {}
  local title = (c.title or c.text or ''):gsub('\n', ' ')
  out[#out + 1] = string.format('- **%s** — %s.', range_marker(c), title)
  out[#out + 1] = ''

  -- Include description only when it adds beyond the title.
  local text = (c.text or ''):gsub('\n', ' ')
  if text ~= title and text ~= '' then
    out[#out + 1] = '  **Context:** ' .. text
    out[#out + 1] = ''
  end

  if c.fix and c.fix ~= '' then
    out[#out + 1] = '  **Fix:** ' .. c.fix:gsub('\n', ' ')
    out[#out + 1] = ''
  end
  return out
end

local function render(comments)
  local out = {}
  for line in PREAMBLE:gmatch('[^\n]+') do out[#out + 1] = line end
  out[#out + 1] = ''

  local groups, order = group_by_file(comments)
  for _, file in ipairs(order) do
    out[#out + 1] = '## ' .. file
    out[#out + 1] = ''
    for _, c in ipairs(groups[file]) do
      for _, l in ipairs(format_bullet(c)) do out[#out + 1] = l end
    end
  end
  return out
end

-- Shared precheck used by every export path. Returns (lines, nil) on success
-- or (nil, error_message) when there are still-pending agent comments or
-- nothing exportable. Callers just surface the error to the user.
-- Returns (lines, count, err). `lines` is the rendered markdown; `count` is
-- the number of source comments those lines represent (for user-facing notify).
local function build_exportable()
  local pending, exportable = 0, {}
  for _, c in ipairs(state.all()) do
    if is_pending_agent(c) then pending = pending + 1 end
    if is_exportable(c) then exportable[#exportable + 1] = c end
  end
  if pending > 0 then
    return nil, 0, string.format(
      '%d pending agent comment%s — accept or decline before exporting',
      pending, pending == 1 and '' or 's')
  end
  if #exportable == 0 then return nil, 0, 'nothing to export' end
  return render(exportable), #exportable, nil
end
M._build_exportable = build_exportable                     -- exposed for tests

-- Kept for callers that only want the formatted strings without the gate
-- (e.g. UI previews). Returns the rendered markdown lines.
function M.lines()
  local exportable = {}
  for _, c in ipairs(state.all()) do
    if is_exportable(c) then exportable[#exportable + 1] = c end
  end
  if #exportable == 0 then return {} end
  return render(exportable)
end

function M.to_clipboard()
  if vim.fn.has('clipboard') == 0 then
    vim.notify('[ullr] no clipboard provider available (:checkhealth clipboard)',
               vim.log.levels.ERROR)
    return false
  end
  local lines, count, err = build_exportable()
  if err then
    vim.notify('[ullr] ' .. err, vim.log.levels.ERROR)
    return false
  end
  local text = table.concat(lines, '\n') .. '\n'
  vim.fn.setreg('+', text)
  vim.fn.setreg('"', text)
  vim.notify(string.format('[ullr] copied %d comments to clipboard', count))
  return true
end

return M
