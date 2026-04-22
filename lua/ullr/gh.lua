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

-- Derive the base-repo `owner/name` from a PR url. The base is wherever the
-- PR lives (`github.com/<base-nwo>/pull/<n>`), not the local `origin`, which
-- for fork PRs is the fork — posting reviews there 404s.
local function nwo_from_url(url)
  return url and url:match('https?://[^/]+/([^/]+/[^/]+)/pull/%d+')
end

-- Parse an explicit PR reference: `<owner>/<repo>#<number>`.
local function parse_ref(ref)
  local owner, repo, num = ref:match('^([%w%-_%.]+)/([%w%-_%.]+)#(%d+)$')
  if not owner then
    return nil, string.format("expected '<owner>/<repo>#<number>', got '%s'", ref)
  end
  return { nwo = owner .. '/' .. repo, number = tonumber(num) }
end

-- Shell out to `gh pr view` (optionally targeting a specific PR) and return
-- the decoded JSON, or (nil, err).
local function pr_view(args, cwd)
  local obj = vim.system(args, { text = true, cwd = cwd }):wait()
  if obj.code ~= 0 then
    return nil, (obj.stderr or ''):gsub('\n', ' ')
  end
  local ok, data = pcall(vim.json.decode, obj.stdout or '')
  if not ok or not data.number then
    return nil, 'could not parse gh pr view output'
  end
  return data
end

-- Returns { number, head_sha, nwo, url } for the PR associated with the
-- current branch, or (nil, err).
local function detect_pr(cwd)
  local data, err = pr_view(
    { 'gh', 'pr', 'view', '--json', 'number,headRefOid,url' }, cwd)
  if not data then
    return nil, 'no PR found for this branch (gh pr view: ' .. err ..
      ") — retry with ':UllrExportGH <owner>/<repo>#<number>'"
  end
  local nwo = nwo_from_url(data.url)
  if not nwo then
    return nil, 'could not parse base repo from PR url: ' .. tostring(data.url)
  end
  return { number = data.number, head_sha = data.headRefOid, url = data.url, nwo = nwo }
end

-- Resolve an explicit `<owner>/<repo>#<number>` reference to the same shape.
local function resolve_ref(ref, cwd)
  local parsed, perr = parse_ref(ref)
  if not parsed then return nil, perr end
  local data, err = pr_view(
    { 'gh', 'pr', 'view', tostring(parsed.number), '-R', parsed.nwo,
      '--json', 'number,headRefOid,url' }, cwd)
  if not data then
    return nil, string.format('gh pr view %s#%d failed: %s',
      parsed.nwo, parsed.number, err)
  end
  return { number = data.number, head_sha = data.headRefOid, url = data.url, nwo = parsed.nwo }
end

local function build_inline(c)
  local body = (c.text or c.title or ''):gsub('\r\n', '\n')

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

-- ref: optional '<owner>/<repo>#<number>' override when gh pr view can't
-- auto-resolve (fork PRs without gh-resolved set, wrong worktree, etc.).
function M.export(ref)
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

  local pr, err
  if ref and ref ~= '' then
    pr, err = resolve_ref(ref, root)
  else
    pr, err = detect_pr(root)
  end
  if not pr then
    vim.notify('[ullr] ' .. err, vim.log.levels.ERROR)
    return false
  end

  local comments = {}
  for _, c in ipairs(exportable) do
    comments[#comments + 1] = build_inline(c)
  end

  -- Prompt for the review body. Cancel (Esc/q) aborts the whole export;
  -- empty submit does the same — ui.prompt treats '' as cancel. The default
  -- mirrors the old hardcoded body so a bare <CR> preserves prior behavior.
  local default = string.format('Review posted by ullr.nvim (%d comment%s).',
    #comments, #comments == 1 and '' or 's')
  local title = string.format('Review body · %s#%d · %d comment%s',
    pr.nwo, pr.number, #comments, #comments == 1 and '' or 's')

  require('ullr.ui').prompt(title, function(body)
    local payload = {
      commit_id = pr.head_sha,
      event     = 'COMMENT',
      body      = body,
      comments  = comments,
    }
    local json = vim.json.encode(payload)
    local endpoint = string.format('repos/%s/pulls/%d/reviews', pr.nwo, pr.number)

    vim.notify(string.format('[ullr] posting %d comment%s to %s#%d …',
      #comments, #comments == 1 and '' or 's', pr.nwo, pr.number))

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
  end, { initial = default })

  return true
end

return M
