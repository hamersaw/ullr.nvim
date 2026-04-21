-- In-memory comment store. Session-scoped — cleared on :UllrReset or VimLeave.
--
-- A comment is:
--   {
--     id          = <number>,             -- monotonic
--     file        = <string>,              -- repo-relative path
--     line_start  = <number>,              -- 1-indexed
--     line_end    = <number>,
--     title       = <string>,              -- short headline, used in lists
--     text        = <string>,              -- full content (may include the title)
--     source      = 'human' | 'bugs' | 'perf' | 'tests' | 'compliance',
--     severity    = 'critical' | 'high' | 'medium' | 'low' | nil,
--     status      = 'pending' | 'accepted' | 'declined',
--     fix         = <string> | nil,
--     extmark     = { buf = <number>, ns = <number>, id = <number> } | nil,
--   }

local M = {}

local next_id = 1
local comments = {}                    -- id -> comment
local by_file = {}                     -- file -> { id, id, ... }

function M.reset()
  next_id = 1
  comments = {}
  by_file = {}
end

function M.add(c)
  c.id = next_id
  next_id = next_id + 1
  c.status = c.status or 'pending'
  comments[c.id] = c
  by_file[c.file] = by_file[c.file] or {}
  table.insert(by_file[c.file], c.id)
  return c
end

function M.get(id)
  return comments[id]
end

function M.update(id, patch)
  local c = comments[id]
  if not c then return nil end
  for k, v in pairs(patch) do c[k] = v end
  return c
end

function M.remove(id)
  local c = comments[id]
  if not c then return end
  comments[id] = nil
  local bucket = by_file[c.file] or {}
  for i, cid in ipairs(bucket) do
    if cid == id then table.remove(bucket, i); break end
  end
end

function M.for_file(file)
  local out = {}
  for _, id in ipairs(by_file[file] or {}) do
    out[#out + 1] = comments[id]
  end
  return out
end

function M.all()
  local out = {}
  for _, c in pairs(comments) do out[#out + 1] = c end
  table.sort(out, function(a, b)
    if a.file ~= b.file then return a.file < b.file end
    return a.line_start < b.line_start
  end)
  return out
end

-- Fingerprint used to dedupe agent runs. A declined comment with the same
-- (file, line_start, source, text-prefix) should not be re-suggested.
function M.fingerprint(c)
  return string.format('%s:%d:%s:%s', c.file, c.line_start, c.source, (c.text or ''):sub(1, 80))
end

function M.declined_fingerprints()
  local out = {}
  for _, c in pairs(comments) do
    if c.status == 'declined' then out[#out + 1] = M.fingerprint(c) end
  end
  return out
end

return M
