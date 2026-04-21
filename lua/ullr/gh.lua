-- GitHub PR export. Posts accepted/human comments as a single PR review with
-- inline comments, via `gh api`.
--
-- Sharp edge to be aware of: the GitHub review API rejects inline comments
-- anchored to lines that aren't part of the PR's diff. If any comment targets
-- an unchanged line, the whole review POST fails with a 422. In that case we
-- surface the error; the user can decline or re-anchor the offending comment
-- and retry.

local state = require('ullr.state')
local diff = require('ullr.diff')

local M = {}

local function is_exportable(c)
  return c.source == 'human' or c.status == 'accepted'
end

local function is_pending_agent(c)
  return c.source ~= 'human' and c.status == 'pending'
end

-- Returns { number, head_sha, nwo, url } for the PR associated with the
-- current branch, or (nil, err) if gh can't resolve one.
local function detect_pr(cwd)
  local pr = vim.system(
    { 'gh', 'pr', 'view', '--json', 'number,headRefOid,url' },
    { text = true, cwd = cwd }
  ):wait()
  if pr.code ~= 0 then
    return nil, 'no PR found for this branch (gh pr view: ' .. (pr.stderr or ''):gsub('\n', ' ') .. ')'
  end
  local ok, pr_data = pcall(vim.json.decode, pr.stdout or '')
  if not ok or not pr_data.number then
    return nil, 'could not parse gh pr view output'
  end

  local repo = vim.system(
    { 'gh', 'repo', 'view', '--json', 'nameWithOwner' },
    { text = true, cwd = cwd }
  ):wait()
  if repo.code ~= 0 then
    return nil, 'gh repo view failed: ' .. (repo.stderr or ''):gsub('\n', ' ')
  end
  local ok2, repo_data = pcall(vim.json.decode, repo.stdout or '')
  if not ok2 or not repo_data.nameWithOwner then
    return nil, 'could not parse gh repo view output'
  end

  return {
    number   = pr_data.number,
    head_sha = pr_data.headRefOid,
    url      = pr_data.url,
    nwo      = repo_data.nameWithOwner,
  }
end

local function build_inline(c)
  local body = (c.text or c.title or ''):gsub('\r\n', '\n')
  if c.fix and c.fix ~= '' then
    body = body .. '\n\n**Fix:** ' .. c.fix
  end

  local comment = { path = c.file, body = body, side = 'RIGHT' }
  if c.line_start == c.line_end then
    comment.line = c.line_end
  else
    comment.start_line = c.line_start
    comment.start_side = 'RIGHT'
    comment.line       = c.line_end
  end
  return comment
end

function M.export()
  if vim.fn.executable('gh') == 0 then
    vim.notify('[ullr] gh CLI not found on PATH', vim.log.levels.ERROR)
    return false
  end

  local pending, exportable = 0, {}
  for _, c in ipairs(state.all()) do
    if is_pending_agent(c) then pending = pending + 1 end
    if is_exportable(c) then exportable[#exportable + 1] = c end
  end
  if pending > 0 then
    vim.notify(string.format(
      '[ullr] %d pending agent comment%s — accept or decline before exporting',
      pending, pending == 1 and '' or 's'), vim.log.levels.ERROR)
    return false
  end
  if #exportable == 0 then
    vim.notify('[ullr] nothing to export')
    return false
  end

  local root = diff.repo_root()
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR)
    return false
  end

  local pr, err = detect_pr(root)
  if not pr then
    vim.notify('[ullr] ' .. err, vim.log.levels.ERROR)
    return false
  end

  local comments = {}
  for _, c in ipairs(exportable) do
    comments[#comments + 1] = build_inline(c)
  end

  local payload = {
    commit_id = pr.head_sha,
    event     = 'COMMENT',
    body      = string.format('Review posted by ullr.nvim (%d comments).', #comments),
    comments  = comments,
  }
  local json = vim.json.encode(payload)
  local endpoint = string.format('repos/%s/pulls/%d/reviews', pr.nwo, pr.number)

  vim.notify(string.format('[ullr] posting %d comments to %s#%d …',
                           #comments, pr.nwo, pr.number))

  vim.system(
    { 'gh', 'api', '--method', 'POST', endpoint, '--input', '-' },
    { text = true, cwd = root, stdin = json },
    function(obj)
      vim.schedule(function()
        if obj.code ~= 0 then
          vim.notify('[ullr] gh api failed: ' ..
                       ((obj.stderr or obj.stdout or ''):gsub('\n', ' ')),
                     vim.log.levels.ERROR)
          return
        end
        vim.notify('[ullr] review posted → ' .. (pr.url or (pr.nwo .. '#' .. pr.number)))
      end)
    end
  )

  return true
end

return M
