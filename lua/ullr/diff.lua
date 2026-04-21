local M = {}

local function run(cmd, cwd)
  local obj = vim.system(cmd, { text = true, cwd = cwd }):wait()
  if obj.code ~= 0 then return nil, obj.stderr or '' end
  return (obj.stdout or ''):gsub('\n$', ''), nil
end

-- cwd is optional. When provided, git resolves relative to that directory
-- instead of nvim's cwd — lets a buffer outside nvim's working dir still
-- find its repo.
function M.repo_root(cwd)
  local out, err = run({ 'git', 'rev-parse', '--show-toplevel' }, cwd)
  if not out or out == '' then return nil, err end
  return out
end

function M.merge_base(base_ref, cwd)
  base_ref = base_ref or 'origin/main'
  return run({ 'git', 'merge-base', 'HEAD', base_ref }, cwd)
end

function M.changed_files(base_ref)
  local root = M.repo_root()
  if not root then return {} end
  local mb = M.merge_base(base_ref, root)
  if not mb then return {} end

  local seen, files = {}, {}
  local function add(path)
    if path == '' or seen[path] then return end
    seen[path] = true
    files[#files + 1] = path
  end

  for _, args in ipairs({
    { 'git', 'diff', '--name-only', mb },
    { 'git', 'diff', '--name-only' },
    { 'git', 'diff', '--cached', '--name-only' },
  }) do
    local out = run(args, root) or ''
    for line in out:gmatch('[^\n]+') do add(line) end
  end
  return files
end

-- Full unified diff for the branch (vs merge-base) + uncommitted. Fed to agents.
function M.full_diff(base_ref)
  local root = M.repo_root()
  if not root then return '' end
  local mb = M.merge_base(base_ref, root)
  if not mb then return '' end

  local parts = {}
  for _, args in ipairs({
    { 'git', 'diff', mb },
    { 'git', 'diff' },
    { 'git', 'diff', '--cached' },
  }) do
    local out = run(args, root) or ''
    if out ~= '' then parts[#parts + 1] = out end
  end
  return table.concat(parts, '\n')
end

-- mini.diff source: reference text = file content at merge-base. Falls back
-- to empty ref (treating every line as added) for files that didn't exist at
-- the base — e.g. newly added files on this branch.
local function make_source(base_ref)
  return {
    name = 'ullr:' .. base_ref,
    attach = function(buf_id)
      local path = vim.api.nvim_buf_get_name(buf_id)
      if path == '' then return false end

      local dir = vim.fn.fnamemodify(path, ':h')
      local root = M.repo_root(dir)
      if not root then return false end
      if path:sub(1, #root + 1) ~= root .. '/' then return false end
      local rel = path:sub(#root + 2)

      local mb = M.merge_base(base_ref, root)
      if not mb then return false end

      vim.schedule(function()
        local obj = vim.system(
          { 'git', 'show', mb .. ':' .. rel },
          { text = true, cwd = root }
        ):wait()
        local ref_lines = obj.code == 0
            and vim.split(obj.stdout or '', '\n', { plain = true })
            or {}
        -- Strip trailing empty line from git show's newline-terminated output.
        if #ref_lines > 0 and ref_lines[#ref_lines] == '' then
          ref_lines[#ref_lines] = nil
        end

        local ok, mini_diff = pcall(require, 'mini.diff')
        if ok and mini_diff.set_ref_text then
          mini_diff.set_ref_text(buf_id, ref_lines)
        end
      end)
    end,
  }
end

-- Enable review mode: point mini.diff's source at the merge-base, optionally
-- turn on its overlay view, and open changed files in quickfix.
function M.open_review(base_ref, opts)
  opts = opts or {}
  base_ref = base_ref or 'origin/main'

  local ok, mini_diff = pcall(require, 'mini.diff')
  if not ok then
    vim.notify('[ullr] mini.diff is required. :Plug install nvim-mini/mini.diff',
               vim.log.levels.ERROR)
    return false
  end

  local root = M.repo_root()
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR)
    return false
  end

  mini_diff.setup({ source = make_source(base_ref) })

  -- Re-attach already-loaded buffers so their ref text updates for the new source.
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) then
      pcall(mini_diff.disable, buf)
      pcall(mini_diff.enable,  buf)
    end
  end

  local files = M.changed_files(base_ref)
  if #files == 0 then
    vim.notify('[ullr] no changed files on this branch')
    return true
  end

  local items = {}
  for _, rel in ipairs(files) do
    items[#items + 1] = { filename = root .. '/' .. rel, lnum = 1, text = rel }
  end
  vim.fn.setqflist({}, ' ', { title = 'Ullr: changed files', items = items })
  vim.cmd('copen')

  if opts.overlay then
    vim.schedule(function()
      pcall(mini_diff.toggle_overlay, 0)
    end)
  end

  return true
end

return M
