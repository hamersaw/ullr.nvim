local state = require('ullr.state')
local diff = require('ullr.diff')

local M = {}

local ns = vim.api.nvim_create_namespace('ullr')

local sign_group = 'ullr'
local signs_defined = false

local SIGN = {
  human    = { name = 'UllrHuman',    text = '■', hl = 'DiagnosticInfo'  },
  pending  = { name = 'UllrPending',  text = '!', hl = 'DiagnosticWarn'  },
  accepted = { name = 'UllrAccepted', text = '✓', hl = 'DiagnosticOk'    },
  declined = { name = 'UllrDeclined', text = '✗', hl = 'DiagnosticHint'  },
}

local function ensure_signs()
  if signs_defined then return end
  for _, s in pairs(SIGN) do
    vim.fn.sign_define(s.name, { text = s.text, texthl = s.hl })
  end
  signs_defined = true
end

local function sign_for(c)
  if c.status == 'accepted' then return SIGN.accepted end
  if c.status == 'declined' then return SIGN.declined end
  if c.source == 'human'    then return SIGN.human    end
  return SIGN.pending
end

local function repo_relative(bufnr)
  local abs = vim.api.nvim_buf_get_name(bufnr)
  if abs == '' then
    return nil, 'buffer has no file name'
  end

  -- Diffview's left-pane shows historical content via a synthetic buffer like
  -- `diffview:///.../hash/path/to/file`. We can't pin a comment to it — the
  -- user needs to be in the right-pane (working-tree) buffer.
  if abs:match('^%w+://') then
    return nil, 'synthetic buffer (' .. abs:match('^(%w+)://') ..
                '://…) — switch to the working-tree pane'
  end

  -- Resolve the repo from the file's directory, not nvim's cwd, so this works
  -- even when nvim was launched outside the repo.
  local dir = vim.fn.fnamemodify(abs, ':h')
  local root = diff.repo_root(dir)
  if not root then
    return nil, 'no git repo found for ' .. abs
  end

  if abs:sub(1, #root + 1) == root .. '/' then
    return abs:sub(#root + 2)
  end
  if abs == root then
    return ''
  end
  return nil, string.format('%s is outside repo root %s', abs, root)
end

local function short(text)
  text = text:gsub('\n', ' ')
  if #text > 60 then text = text:sub(1, 57) .. '...' end
  return text
end

local function render_one(bufnr, c)
  ensure_signs()
  local s = sign_for(c)
  for lnum = c.line_start, c.line_end do
    vim.fn.sign_place(0, sign_group, s.name, bufnr, { lnum = lnum, priority = 20 })
  end

  local label = c.source == 'human' and '[you]' or ('[' .. c.source .. ']')
  local hl = c.status == 'declined' and 'Comment' or 'DiagnosticVirtualTextInfo'
  local id = vim.api.nvim_buf_set_extmark(bufnr, ns, c.line_start - 1, 0, {
    virt_text = { { ' ' .. label .. ' ' .. short(c.text), hl } },
    virt_text_pos = 'eol',
  })
  c.extmark = { buf = bufnr, ns = ns, id = id }
end

function M.render_buffer(bufnr)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local file = repo_relative(bufnr)
  if not file then return end

  vim.fn.sign_unplace(sign_group, { buffer = bufnr })
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)

  for _, c in ipairs(state.for_file(file)) do
    render_one(bufnr, c)
  end
end

local function render_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then M.render_buffer(buf) end
  end
end
M.render_all = render_all

-- Add a human comment on the current line or visual selection.
-- line1/line2 are optional. When provided, the comment spans that line range
-- (inclusive); otherwise it pins to the current cursor line. The caller is
-- responsible for plumbing the visual-mode range in — we don't sniff mode
-- because `:UllrComment` fires *after* visual mode has already been exited.
function M.add_on_current(text, line1, line2)
  local bufnr = vim.api.nvim_get_current_buf()
  local file, reason = repo_relative(bufnr)
  if not file then
    vim.notify('[ullr] cannot comment: ' .. (reason or 'unknown'), vim.log.levels.WARN)
    return nil
  end

  local ls, le
  if line1 and line2 then
    ls, le = line1, line2
    if ls > le then ls, le = le, ls end
  else
    ls = vim.api.nvim_win_get_cursor(0)[1]
    le = ls
  end

  local c = state.add({
    file = file, line_start = ls, line_end = le,
    title = text:match('^[^\n]*'), text = text,
    source = 'human', status = 'pending',
  })
  render_one(bufnr, c)
  return c
end

-- Find comment(s) touching the current cursor line.
local function at_cursor()
  local bufnr = vim.api.nvim_get_current_buf()
  local file = repo_relative(bufnr)
  if not file then return nil end
  local lnum = vim.api.nvim_win_get_cursor(0)[1]
  for _, c in ipairs(state.for_file(file)) do
    if lnum >= c.line_start and lnum <= c.line_end then return c, bufnr end
  end
  return nil
end
M.at_cursor = at_cursor

-- Hover: open a floating preview of the full comment at the cursor. Reuses
-- vim.lsp.util.open_floating_preview for the auto-close behavior (closes on
-- cursor move, buffer leave, etc.) and markdown rendering.
function M.hover()
  local c = at_cursor()
  if not c then return end

  local header = c.source == 'human' and '[you]' or ('[' .. c.source .. ']')
  if c.type then header = header .. '  _' .. c.type .. '_' end
  header = header .. '  `' .. c.status .. '`'

  local range = c.line_start == c.line_end
      and ('line ' .. c.line_start)
      or ('lines ' .. c.line_start .. '-' .. c.line_end)

  local lines = { '**' .. header .. '**', '', '_' .. c.file .. '  ·  ' .. range .. '_', '' }
  for _, l in ipairs(vim.split(c.text or '', '\n', { plain = true })) do
    lines[#lines + 1] = l
  end

  vim.lsp.util.open_floating_preview(lines, 'markdown', {
    border = 'rounded',
    focus = false,                -- never auto-jump into the float on re-invocation
    focus_id = 'ullr_hover',
    close_events = { 'CursorMoved', 'CursorMovedI', 'BufHidden', 'InsertCharPre' },
  })
end

-- Replace the text of the comment under the cursor. Source is preserved
-- (an edited agent finding is still the agent's finding, just with your
-- wording). Status is preserved too — editing isn't a re-review.
function M.edit_at_cursor(text)
  local c, bufnr = at_cursor()
  if not c then return vim.notify('[ullr] no comment on this line') end
  state.update(c.id, { title = text:match('^[^\n]*'), text = text })
  M.render_buffer(bufnr)
  return c
end

function M.accept_at_cursor()
  local c, bufnr = at_cursor()
  if not c then return vim.notify('[ullr] no comment on this line') end
  state.update(c.id, { status = 'accepted' })
  M.render_buffer(bufnr)
end

function M.decline_at_cursor()
  local c, bufnr = at_cursor()
  if not c then return vim.notify('[ullr] no comment on this line') end
  state.update(c.id, { status = 'declined' })
  M.render_buffer(bufnr)
end

function M.delete_at_cursor()
  local c, bufnr = at_cursor()
  if not c then return vim.notify('[ullr] no comment on this line') end
  state.remove(c.id)
  M.render_buffer(bufnr)
end

return M
