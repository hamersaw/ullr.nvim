local M = {}

local PROMPT_WIDTH = 80
local PROMPT_HEIGHT = 6

local function have_nui()
  local ok = pcall(require, 'nui.popup')
  return ok
end

-- Read buffer contents, trim trailing blank lines, and join with newlines.
local function collect(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  while #lines > 0 and lines[#lines] == '' do table.remove(lines) end
  return table.concat(lines, '\n')
end

-- Multi-line comment prompt. Submit with <CR> in normal mode or <C-s> in
-- insert mode; cancel with <Esc> in normal mode or q.
-- opts.initial — string to pre-fill the buffer with (for edit mode).
function M.prompt(title, on_submit, opts)
  opts = opts or {}
  local footer = ' <CR>/<C-s> submit · <Esc>/q cancel '

  local function prefill(bufnr)
    if not opts.initial or opts.initial == '' then return end
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false,
      vim.split(opts.initial, '\n', { plain = true }))
  end

  if have_nui() then
    local Popup = require('nui.popup')
    local event = require('nui.utils.autocmd').event

    local popup = Popup({
      enter = true,
      focusable = true,
      position = '50%',
      size = { width = PROMPT_WIDTH, height = PROMPT_HEIGHT },
      border = {
        style = 'rounded',
        text = {
          top = ' ' .. title .. ' ',
          top_align = 'center',
          bottom = footer,
          bottom_align = 'right',
        },
      },
      buf_options = { buftype = 'nofile', modifiable = true },
      win_options = { winhighlight = 'Normal:Normal,FloatBorder:FloatBorder', wrap = true },
    })

    popup:mount()
    prefill(popup.bufnr)
    if opts.initial and opts.initial ~= '' then
      vim.cmd('normal! G$')
    else
      vim.cmd('startinsert')
    end

    local closed = false
    local function close()
      if closed then return end
      closed = true
      popup:unmount()
    end
    local function submit()
      local text = collect(popup.bufnr)
      close()
      if text ~= '' then on_submit(text) end
    end

    popup:map('n', '<CR>',  submit, { noremap = true })
    popup:map('i', '<C-s>', submit, { noremap = true })
    popup:map('n', '<Esc>', close,  { noremap = true })
    popup:map('n', 'q',     close,  { noremap = true })
    popup:on(event.BufLeave, close)
    return
  end

  -- Vanilla fallback: floating scratch buffer, same keybindings.
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.bo[bufnr].buftype = 'nofile'
  vim.bo[bufnr].bufhidden = 'wipe'

  local ui = vim.api.nvim_list_uis()[1] or { width = 120, height = 40 }
  local win = vim.api.nvim_open_win(bufnr, true, {
    relative = 'editor',
    width = PROMPT_WIDTH,
    height = PROMPT_HEIGHT,
    row = math.floor((ui.height - PROMPT_HEIGHT) / 2),
    col = math.floor((ui.width - PROMPT_WIDTH) / 2),
    style = 'minimal',
    border = 'rounded',
    title = ' ' .. title .. ' ',
    title_pos = 'center',
    footer = footer,
    footer_pos = 'right',
  })
  vim.wo[win].wrap = true
  prefill(bufnr)
  if opts.initial and opts.initial ~= '' then
    vim.cmd('normal! G$')
  else
    vim.cmd('startinsert')
  end

  local closed = false
  local function close()
    if closed then return end
    closed = true
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  local function submit()
    local text = collect(bufnr)
    close()
    if text ~= '' then on_submit(text) end
  end

  local kmap = { buffer = bufnr, nowait = true, silent = true }
  vim.keymap.set('n', '<CR>',  submit, kmap)
  vim.keymap.set('i', '<C-s>', submit, kmap)
  vim.keymap.set('n', '<Esc>', close,  kmap)
  vim.keymap.set('n', 'q',     close,  kmap)
end

function M.quickfix_all()
  local state = require('ullr.state')
  local root = require('ullr.diff').repo_root() or ''
  local items = {}
  for _, c in ipairs(state.all()) do
    local status_marker = ({ pending = '?', accepted = '+', declined = '-' })[c.status]
    local headline = c.title or c.text or ''
    items[#items + 1] = {
      filename = root ~= '' and (root .. '/' .. c.file) or c.file,
      lnum = c.line_start,
      text = string.format('[%s][%s] %s', c.source, status_marker, headline),
    }
  end
  vim.fn.setqflist({}, ' ', { title = 'Ullr comments', items = items })
  vim.cmd('copen')
end

return M
