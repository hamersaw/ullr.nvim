local state = require('ullr.state')
local diff = require('ullr.diff')
local comment = require('ullr.comment')

local M = {}

local VALID_AGENTS = { bugs = true, perf = true, tests = true, compliance = true }

local function build_prompt(action, declined)
  local parts = { '/ullr ' .. action }
  if declined and #declined > 0 then
    parts[#parts + 1] = ''
    parts[#parts + 1] = 'The following findings were previously declined by the reviewer.'
    parts[#parts + 1] = 'Do NOT re-suggest them:'
    for _, d in ipairs(declined) do parts[#parts + 1] = '- ' .. d end
  end
  return table.concat(parts, '\n')
end

-- Parse the /ullr skill's markdown output into structured findings.
-- Expected format:
--   ## Critical
--   - [bugs] **Title** — file.lua:42
--     Description line(s).
--     **Fix:** optional fix.
local function parse_findings(output)
  local findings = {}
  local severity = nil
  local lines = vim.split(output, '\n', { plain = true })
  local i = 1
  while i <= #lines do
    -- Lua patterns are byte-oriented; em-dash (—) and en-dash (–) are 3-byte
    -- UTF-8 sequences that can't live inside a character class. Normalize
    -- them to ASCII hyphen before matching.
    local line = lines[i]:gsub('—', '-'):gsub('–', '-')
    local sev = line:match('^##%s+(%w+)%s*$')
    if sev and (sev == 'Critical' or sev == 'High' or sev == 'Medium' or sev == 'Low') then
      severity = sev:lower()
      i = i + 1
    else
      -- Line anchor may be a single line (`file:42`) or a range (`file:42-50`).
      -- The range form is ullr-specific — the upstream skill only emits single
      -- lines today, but we accept the extension so fixtures and future skill
      -- tweaks can flow through without a parser change.
      local agents, title, file, start_s, end_s = line:match(
        '^%-%s+%[([^%]]+)%]%s+%*%*(.-)%*%*%s+%-%s+([^:]+):(%d+)%-?(%d*)%s*$'
      )
      if agents and title and file and start_s then
        local desc_parts, fix = {}, nil
        local j = i + 1
        while j <= #lines do
          local l = lines[j]
          if l == '' or not l:match('^%s') then break end
          local fix_match = l:match('^%s*%*%*Fix:%*%*%s*(.*)$')
          if fix_match then
            fix = fix_match
          else
            local stripped = l:gsub('^%s+', '')
            if stripped ~= '' then desc_parts[#desc_parts + 1] = stripped end
          end
          j = j + 1
        end
        local first = agents:match('^(%w+)')
        local ls = tonumber(start_s)
        local le = end_s ~= '' and tonumber(end_s) or ls
        findings[#findings + 1] = {
          source = VALID_AGENTS[first] and first or 'bugs',
          severity = severity,
          file = file,
          line_start = ls,
          line_end = le,
          title = title,
          description = table.concat(desc_parts, ' '),
          fix = fix,
        }
        i = j
      else
        i = i + 1
      end
    end
  end
  return findings
end
M._parse_findings = parse_findings                         -- exposed for tests

-- Shared tail: parse an ullr skill markdown output, dedupe against declined
-- fingerprints, push pending comments into state, re-render all buffers.
-- Returns the number of findings added.
function M.inject_from_text(output)
  local findings = parse_findings(output or '')
  if #findings == 0 then
    vim.notify('[ullr] no findings')
    return 0
  end

  local decl_set = {}
  for _, fp in ipairs(state.declined_fingerprints()) do decl_set[fp] = true end

  local added = 0
  for _, f in ipairs(findings) do
    local text = f.title
    if f.description and f.description ~= '' then
      text = text .. ': ' .. f.description
    end
    local c = {
      file = f.file,
      line_start = f.line_start,
      line_end = f.line_end,
      title = f.title,
      text = text,
      source = f.source,
      severity = f.severity,
      fix = f.fix,
      status = 'pending',
    }
    if not decl_set[state.fingerprint(c)] then
      state.add(c)
      added = added + 1
    end
  end
  comment.render_all()
  vim.notify(string.format('[ullr] %d findings added', added))
  return added
end

-- Dev helper: read a pre-baked skill-output markdown file and feed it through
-- the same parse/inject path as a real agent run. Lets you iterate on the
-- parser and UI without invoking claude.
function M.run_from_fixture(path)
  path = vim.fn.expand(path)
  local f, err = io.open(path, 'r')
  if not f then
    vim.notify('[ullr] cannot read fixture: ' .. (err or path), vim.log.levels.ERROR)
    return
  end
  local output = f:read('*a'); f:close()
  M.inject_from_text(output)
end

function M.run(action)
  action = action or 'review'
  local root = diff.repo_root()
  if not root then
    vim.notify('[ullr] not in a git repo', vim.log.levels.ERROR); return
  end

  local prompt = build_prompt(action, state.declined_fingerprints())
  vim.notify('[ullr] running /ullr ' .. action .. ' …')

  vim.system(
    { 'claude', '-p', prompt },
    { text = true, cwd = root, timeout = 600000 },
    function(obj)
      vim.schedule(function()
        if obj.code ~= 0 then
          vim.notify('[ullr] claude failed: ' .. (obj.stderr or ''), vim.log.levels.ERROR)
          return
        end
        M.inject_from_text(obj.stdout or '')
      end)
    end
  )
end

return M
