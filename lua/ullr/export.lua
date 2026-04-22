local state = require('ullr.state')

local M = {}

-- ---------------------------------------------------------------------------
-- Export format.
--
-- Flat numbered list, alphabetical by file, ascending by line within a file.
-- Each item:
--   N. **[TYPE]** `path:line[-line]` - body
--
-- `type` on each comment is authoritative: agents emit it directly, human
-- comments default to NOTE. No translation layer here.
-- ---------------------------------------------------------------------------

local HEADER = 'I reviewed your code and have the following comments. Please address them.'

local TYPE_DEFS = {
  ISSUE      = 'problems to fix',
  SUGGESTION = 'improvements',
  NOTE       = 'observations',
}

-- Canonical display order for the legend (most-actionable first).
local TYPE_ORDER = { 'ISSUE', 'SUGGESTION', 'NOTE' }

local function is_exportable(c)
  return c.source == 'human' or c.status == 'accepted'
end

local function is_pending_agent(c)
  return c.source ~= 'human' and c.status == 'pending'
end

local function comment_type(c)
  if c.type and TYPE_DEFS[c.type] then return c.type end
  return 'NOTE'  -- human comments, legacy fixtures, anything unset
end

local function locator(c)
  if c.line_start == c.line_end then
    return string.format('%s:%d', c.file, c.line_start)
  end
  return string.format('%s:%d-%d', c.file, c.line_start, c.line_end)
end

-- Build the body string for a single comment: title + optional description +
-- optional fix, collapsed to one line. Avoids duplicating the title when
-- `text` was stored as "<title>: <description>".
local function body(c)
  local title = (c.title or ''):gsub('\n', ' '):gsub('%s+$', '')
  local text  = (c.text  or ''):gsub('\n', ' '):gsub('%s+$', '')

  local description
  if text ~= '' and text ~= title then
    local prefix = title .. ':'
    if text:sub(1, #prefix) == prefix then
      description = text:sub(#prefix + 1):gsub('^%s+', '')
    else
      description = text
    end
  end

  local parts = {}
  if title ~= ''       then parts[#parts + 1] = title end
  if description and description ~= '' then parts[#parts + 1] = description end
  if c.fix and c.fix ~= '' then
    parts[#parts + 1] = '**Fix:** ' .. c.fix:gsub('\n', ' ')
  end

  return table.concat(parts, ' — ')
end

local function used_types(comments)
  local seen = {}
  for _, c in ipairs(comments) do seen[comment_type(c)] = true end

  local out = {}
  for _, t in ipairs(TYPE_ORDER) do
    if seen[t] then out[#out + 1] = t end
  end
  return out
end

local function legend(types)
  if #types == 0 then return nil end
  local parts = {}
  for _, t in ipairs(types) do
    parts[#parts + 1] = string.format('%s (%s)', t, TYPE_DEFS[t])
  end
  return 'Comment types: ' .. table.concat(parts, ', ')
end

local function sorted(comments)
  local out = vim.deepcopy(comments)
  table.sort(out, function(a, b)
    if a.file ~= b.file then return a.file < b.file end
    if a.line_start ~= b.line_start then return a.line_start < b.line_start end
    return a.line_end < b.line_end
  end)
  return out
end

local function render(comments)
  local ordered = sorted(comments)

  local out = { HEADER, '' }
  local leg = legend(used_types(ordered))
  if leg then
    out[#out + 1] = leg
    out[#out + 1] = ''
  end

  for i, c in ipairs(ordered) do
    out[#out + 1] = string.format('%d. **[%s]** `%s` - %s',
      i, comment_type(c), locator(c), body(c))
  end
  return out
end

-- Returns (lines, count, err). `lines` is the rendered markdown; `count` is
-- the number of source comments. Blocks export when any agent comment is
-- still pending triage.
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
M._build_exportable = build_exportable   -- exposed for tests

-- Rendered markdown without the pending-triage gate (preview use).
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
