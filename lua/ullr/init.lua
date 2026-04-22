local M = {}

local defaults = {
  base_ref = 'origin/main',       -- fallback when gh can't resolve a PR base
  hover_on_cursorhold = true,     -- auto-open hover after `updatetime` ms on a comment line
  keymaps = {
    enable = true,
    prefix = '<leader>r',
  },
  -- Agent registry. All keys optional.
  --   dir      — override the default agents/ directory (defaults to <plugin>/agents)
  --   disable  — list of agent names to drop (e.g. { 'compliance' })
  --   override — per-name { path?, model? } — replace a built-in's prompt or model
  --   extra    — list of { name, path, model? } to add user-defined agents
  --   actions  — map of action-name → list of agent-names (e.g. quick = { 'bugs' })
  agents = {
    disable  = {},
    override = {},
    extra    = {},
    actions  = {},
  },
}

M.config = defaults

-- Shared tab-completion for commands that take an action/agent-name arg.
-- Returns { 'review', <registered agent names>, <user-defined action names> }
-- filtered by `arglead`.
local function complete_action(arglead)
  local cfg = M.config.agents or {}
  local by_name = require('ullr.agents.registry').load(cfg)
  local candidates = { 'review' }
  for name, _ in pairs(by_name) do candidates[#candidates + 1] = name end
  for name, _ in pairs(cfg.actions or {}) do candidates[#candidates + 1] = name end
  return vim.tbl_filter(function(c) return c:find(arglead, 1, true) == 1 end, candidates)
end

local function setup_commands()
  local cmd = vim.api.nvim_create_user_command

  cmd('UllrOpen', function()
    require('ullr.diff').open_review(M.config.base_ref)
  end, { desc = 'Ullr: start review — quickfix of files changed vs PR base' })

  cmd('UllrDiffToggle', function()
    require('ullr.diff').diff_toggle(M.config.base_ref)
  end, { desc = 'Ullr: toggle side-by-side diff split vs PR base for current file' })

  cmd('UllrComment', function(opts)
    -- `range = true` + visual-mode keymap auto-inserts `'<,'>` so opts.range
    -- is 2 when called from visual. Normal-mode invocations report 0.
    local has_range = opts.range and opts.range > 0
    local comment = require('ullr.comment')
    local ui = require('ullr.ui')

    -- A visual range expresses "pin to this span" — always add new.
    -- Without a range, edit an existing comment under the cursor if present.
    if not has_range then
      local existing = comment.at_cursor()
      if existing then
        ui.prompt('Edit comment', function(text)
          comment.edit_at_cursor(text)
        end, { initial = existing.text })
        return
      end
    end

    local l1, l2 = has_range and opts.line1 or nil, has_range and opts.line2 or nil
    ui.prompt('Comment', function(text)
      comment.add_on_current(text, l1, l2)
    end)
  end, { desc = 'Ullr: add comment, or edit existing comment on cursor line', range = true })

  cmd('UllrAccept',  function() require('ullr.comment').accept_at_cursor()  end, { desc = 'Ullr: accept comment under cursor' })
  cmd('UllrDecline', function() require('ullr.comment').decline_at_cursor() end, { desc = 'Ullr: decline comment under cursor' })
  cmd('UllrDelete',  function() require('ullr.comment').delete_at_cursor()  end, { desc = 'Ullr: delete comment under cursor' })

  cmd('UllrAgents', function(opts)
    local action = opts.args ~= '' and opts.args or 'review'
    require('ullr.agents').run(action)
  end, {
    nargs = '?',
    complete = complete_action,
    desc = 'Ullr: run ullr agents (review | <agent> | <action>)',
  })

  cmd('UllrAgentsStatusClose', function()
    require('ullr.agents.monitor').close()
  end, { desc = 'Ullr: close the agent status float (if stuck open on an error)' })

  cmd('UllrAgentsLog', function(opts)
    local arg = opts.args ~= '' and opts.args or nil
    local names
    if arg then
      local cfg = M.config.agents or {}
      local by_name = require('ullr.agents.registry').load(cfg)
      local resolved, err = require('ullr.agents.registry').resolve_action(
        arg, by_name, cfg.actions)
      if not resolved then
        vim.notify('[ullr] ' .. err, vim.log.levels.ERROR); return
      end
      names = resolved
    end
    require('ullr.agents.log').open(names)
  end, {
    nargs = '?',
    complete = complete_action,
    desc = 'Ullr: open raw stream-json log (optionally filtered by agent/action)',
  })

  cmd('UllrAgentsLogClear', function()
    require('ullr.agents.log').clear()
  end, { desc = 'Ullr: clear the agent stream-json log ring buffer' })

  cmd('UllrExportClip', function()
    require('ullr.export').to_clipboard()
  end, { desc = 'Ullr: copy comments to clipboard, formatted for an agent to apply' })

  cmd('UllrExportGH', function(opts)
    require('ullr.gh').export(opts.args ~= '' and opts.args or nil)
  end, {
    nargs = '?',
    desc  = 'Ullr: post comments as a PR review (auto-detect or <owner>/<repo>#<number>)',
  })

  cmd('UllrHover', function() require('ullr.comment').hover() end, { desc = 'Ullr: show full comment in a float' })
  cmd('UllrList',  function() require('ullr.ui').quickfix_all() end, { desc = 'Ullr: list all comments in quickfix' })
  cmd('UllrReset', function()
    require('ullr.state').reset()
    require('ullr.comment').render_all()
  end, { desc = 'Ullr: clear all comments' })

  cmd('UllrReload', function()
    -- Dev convenience: drop cached modules so the next require() re-reads from disk.
    -- State is wiped since it lives inside the old module.
    for name, _ in pairs(package.loaded) do
      if name:match('^ullr') then package.loaded[name] = nil end
    end
    _G.__ullr_setup_done = nil
    require('ullr').setup(M.config)
    vim.notify('[ullr] reloaded')
  end, { desc = 'Ullr: reload plugin modules (dev)' })
end

local function setup_keymaps()
  if not M.config.keymaps.enable then return end
  local p = M.config.keymaps.prefix
  local map = function(lhs, rhs, desc)
    vim.keymap.set('n', p .. lhs, rhs, { silent = true, desc = desc })
  end
  map('o', '<cmd>UllrOpen<cr>',    'Ullr: open changed-files quickfix')
  map('t', '<cmd>UllrDiffToggle<cr>', 'Ullr: toggle diff split for current file')
  map('c', '<cmd>UllrComment<cr>', 'Ullr: add comment')
  map('a', '<cmd>UllrAccept<cr>',  'Ullr: accept comment')
  map('d', '<cmd>UllrDecline<cr>', 'Ullr: decline comment')
  map('D', '<cmd>UllrDelete<cr>',  'Ullr: delete comment')
  map('g', '<cmd>UllrAgents<cr>',  'Ullr: run agents')
  map('y', '<cmd>UllrExportClip<cr>', 'Ullr: yank comments to clipboard for an agent to apply')
  map('G', '<cmd>UllrExportGH<cr>',   'Ullr: post comments as a PR review on GitHub')
  map('l', '<cmd>UllrList<cr>',    'Ullr: list comments')
  map('h', '<cmd>UllrHover<cr>',   'Ullr: hover comment')

  -- Visual-mode mapping for range comments.
  vim.keymap.set('x', p .. 'c', ':UllrComment<cr>', { silent = true, desc = 'Ullr: comment selection' })
end

local function setup_autocmds()
  local group = vim.api.nvim_create_augroup('Ullr', { clear = true })

  vim.api.nvim_create_autocmd({ 'BufEnter', 'BufReadPost' }, {
    group = group,
    callback = function(ev)
      vim.schedule(function()
        pcall(require('ullr.comment').render_buffer, ev.buf)
      end)
    end,
  })

  if M.config.hover_on_cursorhold then
    vim.api.nvim_create_autocmd('CursorHold', {
      group = group,
      callback = function()
        -- Guard: don't fire the hover inside floating windows themselves.
        if vim.api.nvim_win_get_config(0).relative ~= '' then return end
        pcall(require('ullr.comment').hover)
      end,
    })
  end

  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function() require('ullr.state').reset() end,
  })
end

function M.setup(user)
  M.config = vim.tbl_deep_extend('force', defaults, user or {})
  setup_commands()
  setup_keymaps()
  setup_autocmds()
end

return M
