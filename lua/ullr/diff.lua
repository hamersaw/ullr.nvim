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

-- Ask gh what the current branch's PR actually targets, and translate that
-- into a local git ref. Falls back to `fallback` when gh is missing, no PR
-- exists, or the base can't be located locally.
--
-- Why this matters for forks: `origin/main` on a fork can drift behind
-- `upstream/main`. If the branch has pulled upstream in to stay current,
-- merge-base against a stale origin/main includes those upstream commits as
-- "your changes" — the PR diff balloons. Resolving via gh pins the base to
-- whatever GitHub actually compares against.
function M.resolve_base_ref(fallback, cwd)
  if vim.fn.executable('gh') == 0 then return fallback end

  local pr = vim.system(
    { 'gh', 'pr', 'view', '--json', 'baseRefName,baseRefOid' },
    { text = true, cwd = cwd }
  ):wait()
  if pr.code ~= 0 then return fallback end

  local ok, data = pcall(vim.json.decode, pr.stdout or '')
  if not ok or not data.baseRefName then return fallback end

  -- Prefer the exact base commit if we already have it — no remote-naming
  -- assumptions, no staleness.
  if data.baseRefOid and data.baseRefOid ~= '' then
    local have = vim.system(
      { 'git', 'cat-file', '-e', data.baseRefOid },
      { cwd = cwd }
    ):wait()
    if have.code == 0 then return data.baseRefOid end
  end

  -- Otherwise try upstream before origin so fork workflows find the live
  -- base branch, not the stale fork copy.
  for _, remote in ipairs({ 'upstream', 'origin' }) do
    local ref = remote .. '/' .. data.baseRefName
    local rev = vim.system(
      { 'git', 'rev-parse', '--verify', '--quiet', ref },
      { text = true, cwd = cwd }
    ):wait()
    if rev.code == 0 then return ref end
  end

  return fallback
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

-- Annotate a unified diff with absolute new-file line numbers on every line
-- the agent might cite. LLMs are terrible at counting across `@@` headers —
-- if we pre-compute the numbers, they just copy instead of miscounting.
--
-- Output per line:
--   `@@ ... @@`             hunk header, unchanged
--   `+ NNNNN | <text>`      added line at new-file line NNNNN
--   `  NNNNN | <text>`      context line at new-file line NNNNN
--   `-       | <text>`      removed line (no new-file line, agents must not cite)
--   headers (diff --git, index, ---, +++, \)  pass through unchanged
function M.annotate_diff(diff)
  if not diff or diff == '' then return '' end

  local out = {}
  local new_line = nil

  for _, line in ipairs(vim.split(diff, '\n', { plain = true })) do
    local hunk_new = line:match('^@@ %-[%d,]+ %+(%d+)')
    if hunk_new then
      new_line = tonumber(hunk_new)
      out[#out + 1] = line
    elseif line:sub(1, 3) == '+++' or line:sub(1, 3) == '---' then
      out[#out + 1] = line
    elseif line:sub(1, 1) == '\\' then
      out[#out + 1] = line  -- `\ No newline at end of file`
    elseif new_line == nil then
      out[#out + 1] = line  -- preamble before first @@
    elseif line:sub(1, 1) == '+' then
      out[#out + 1] = string.format('+ %5d | %s', new_line, line:sub(2))
      new_line = new_line + 1
    elseif line:sub(1, 1) == '-' then
      out[#out + 1] = string.format('-       | %s', line:sub(2))
    elseif line:sub(1, 1) == ' ' then
      out[#out + 1] = string.format('  %5d | %s', new_line, line:sub(2))
      new_line = new_line + 1
    else
      out[#out + 1] = line
    end
  end
  return table.concat(out, '\n')
end

-- Annotated variant of full_diff for agent consumption.
function M.annotated_full_diff(base_ref)
  return M.annotate_diff(M.full_diff(base_ref))
end

-- Populate the quickfix with files changed on this branch (resolves the base
-- via gh pr view, falling back to the configured ref).
function M.open_review(base_ref)
  base_ref = base_ref or 'origin/main'

  local root = M.repo_root()
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR)
    return false
  end

  local resolved = M.resolve_base_ref(base_ref, root)
  if resolved ~= base_ref then
    vim.notify('[ullr] base: ' .. resolved .. ' (from gh pr view)')
  end
  base_ref = resolved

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

  return true
end

-- Read a file's contents at a given commit. Returns a list of lines, or an
-- empty list when the file didn't exist at that commit (newly added on the
-- branch) — treating every current line as an addition in diff mode.
local function file_lines_at(commit, rel, root)
  local obj = vim.system(
    { 'git', 'show', commit .. ':' .. rel },
    { text = true, cwd = root }
  ):wait()
  if obj.code ~= 0 then return {} end
  local lines = vim.split(obj.stdout or '', '\n', { plain = true })
  -- Strip git show's trailing newline so the last real line isn't duplicated.
  if #lines > 0 and lines[#lines] == '' then lines[#lines] = nil end
  return lines
end

-- Toggle a side-by-side diff split (base on the right) for the current file
-- against the PR base. Running it again in any diff window of the pair tears
-- the split down.
function M.diff_toggle(base_ref)
  base_ref = base_ref or 'origin/main'

  local cur_win = vim.api.nvim_get_current_win()
  local cur_buf = vim.api.nvim_win_get_buf(cur_win)

  -- Toggle off: close every scratch window we opened, then clear diff mode on
  -- the rest. `ullr_diff_scratch` tags our buffers so we don't nuke unrelated
  -- diff windows the user set up themselves.
  if vim.wo[cur_win].diff then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local b = vim.api.nvim_win_get_buf(w)
      if vim.b[b].ullr_diff_scratch then
        pcall(vim.api.nvim_win_close, w, true)
      end
    end
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.wo[w].diff then
        pcall(vim.api.nvim_win_call, w, function() vim.cmd('diffoff') end)
      end
    end
    return
  end

  local path = vim.api.nvim_buf_get_name(cur_buf)
  if path == '' then
    vim.notify('[ullr] buffer has no file', vim.log.levels.WARN)
    return
  end

  local dir = vim.fn.fnamemodify(path, ':h')
  local root = M.repo_root(dir)
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR)
    return
  end
  if path:sub(1, #root + 1) ~= root .. '/' then
    vim.notify('[ullr] file is outside repo root', vim.log.levels.ERROR)
    return
  end
  local rel = path:sub(#root + 2)

  local resolved = M.resolve_base_ref(base_ref, root)
  local mb, mberr = M.merge_base(resolved, root)
  if not mb then
    vim.notify('[ullr] merge-base failed: ' .. (mberr or ''), vim.log.levels.ERROR)
    return
  end

  local content = file_lines_at(mb, rel, root)
  local ft = vim.bo[cur_buf].filetype

  vim.cmd('belowright vsplit')
  vim.cmd('enew')
  local scratch = vim.api.nvim_get_current_buf()
  vim.bo[scratch].buftype  = 'nofile'
  vim.bo[scratch].bufhidden = 'wipe'
  vim.bo[scratch].swapfile = false
  vim.api.nvim_buf_set_lines(scratch, 0, -1, false, content)
  vim.bo[scratch].modifiable = false
  vim.bo[scratch].filetype = ft
  vim.b[scratch].ullr_diff_scratch = true
  pcall(vim.api.nvim_buf_set_name, scratch,
        string.format('ullr://%s:%s', mb:sub(1, 8), rel))

  vim.cmd('diffthis')
  local scratch_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(cur_win)
  vim.cmd('diffthis')

  -- Diff mode defaults to foldmethod=diff (collapses unchanged regions) and
  -- foldcolumn=2 (a gutter for fold markers). Turn both off so we see the
  -- full file on both sides with no extra chrome.
  for _, w in ipairs({ cur_win, scratch_win }) do
    vim.wo[w].foldenable = false
    vim.wo[w].foldcolumn = '0'
  end
end

return M
