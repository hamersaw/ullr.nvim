local M = {}

local function have_nui()
  local ok = pcall(require, 'nui.input')
  return ok
end

function M.prompt(title, on_submit)
  if have_nui() then
    local Input = require('nui.input')
    local event = require('nui.utils.autocmd').event

    local input = Input({
      position = '50%',
      size = { width = 60 },
      border = {
        style = 'rounded',
        text = { top = ' ' .. title .. ' ', top_align = 'center' },
      },
      win_options = { winhighlight = 'Normal:Normal,FloatBorder:FloatBorder' },
    }, {
      prompt = '> ',
      on_submit = function(value)
        if value and value ~= '' then on_submit(value) end
      end,
    })

    input:mount()
    input:on(event.BufLeave, function() input:unmount() end)
    input:map('i', '<Esc>', function() input:unmount() end, { noremap = true })
    return
  end

  -- Fallback to builtin input.
  vim.ui.input({ prompt = title .. ': ' }, function(value)
    if value and value ~= '' then on_submit(value) end
  end)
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
