-- Per-agent runner. Spawns `claude -p --output-format stream-json`, parses
-- events, fires callbacks, extracts the final JSON findings block.
--
-- Callbacks (`opts.on`):
--   on.start(name)                   — agent process kicked off
--   on.tool(name, tool, input)       — agent invoked a tool (Read, Grep, Bash…)
--   on.text(name, chunk)             — assistant text streamed (not per-token;
--                                      per content block, close enough for UI)
--   on.done(name, findings, raw)     — agent finished cleanly. `findings` is
--                                      a list of parsed findings (may be {}).
--   on.error(name, msg)              — spawn failure, parse failure, non-zero exit

local log = require('ullr.agents.log')

local M = {}

local DEFAULT_MODEL = 'sonnet'

-- Extract the LAST fenced ```json ... ``` block from `text` and decode it.
-- Returns (findings_list, err). Agents are instructed to emit one at the end.
local function extract_findings(text)
  if not text or text == '' then return {}, nil end

  -- Scan for all ```json fences; keep the last one to ignore any earlier
  -- example blocks the agent may have quoted.
  local last_payload
  local pos = 1
  while true do
    local s, e = text:find('```json%s*\n', pos)
    if not s then break end
    local close_s = text:find('\n```', e, true)
    if not close_s then break end
    last_payload = text:sub(e + 1, close_s - 1)
    pos = close_s + 1
  end

  if not last_payload then return {}, nil end

  local ok, decoded = pcall(vim.json.decode, last_payload)
  if not ok then return nil, 'json decode failed: ' .. tostring(decoded) end
  if type(decoded) ~= 'table' or not decoded.findings then
    return nil, 'json block missing `findings` array'
  end
  return decoded.findings, nil
end
M._extract_findings = extract_findings  -- exposed for tests

-- Handle a single stream-json event line. Each event is newline-delimited JSON
-- emitted by `claude -p --output-format stream-json`. We only care about:
--   type=assistant with content block `tool_use`  → on.tool
--   type=assistant with content block `text`      → on.text
--   type=result                                   → final text, parsed elsewhere
local function dispatch_event(name, evt, on, buf)
  if evt.type == 'assistant' and evt.message and evt.message.content then
    for _, block in ipairs(evt.message.content) do
      if block.type == 'tool_use' then
        if on.tool then on.tool(name, block.name, block.input) end
      elseif block.type == 'text' and block.text then
        if on.text then on.text(name, block.text) end
        buf.text[#buf.text + 1] = block.text
      end
    end
  elseif evt.type == 'result' and evt.result then
    buf.final_result = evt.result
  end
end

-- Consume stdout chunks (which may split mid-line), accumulate into `pending`,
-- and fire `line_cb` for each complete line. Returns the new pending tail.
local function line_split(chunk, pending, line_cb)
  pending = pending .. chunk
  while true do
    local nl = pending:find('\n', 1, true)
    if not nl then break end
    local line = pending:sub(1, nl - 1)
    pending = pending:sub(nl + 1)
    if line ~= '' then line_cb(line) end
  end
  return pending
end

-- Build the prompt sent to this agent: its own instructions + review context.
local function build_prompt(agent, ctx)
  local parts = { agent.body }

  table.insert(parts, '\n\n---\n\n## Review context\n')
  table.insert(parts, 'Repo root: ' .. ctx.cwd)

  if ctx.changed_files and #ctx.changed_files > 0 then
    table.insert(parts, '\n\nChanged files:')
    for _, f in ipairs(ctx.changed_files) do table.insert(parts, '- ' .. f) end
  end

  if ctx.claude_md and ctx.claude_md ~= '' then
    table.insert(parts, '\n\n### CLAUDE.md\n\n' .. ctx.claude_md)
  end
  if ctx.agents_md and ctx.agents_md ~= '' then
    table.insert(parts, '\n\n### AGENTS.md\n\n' .. ctx.agents_md)
  end

  if ctx.declined and #ctx.declined > 0 then
    table.insert(parts, '\n\n### Previously declined findings\n')
    table.insert(parts, 'Do NOT re-suggest these:')
    for _, d in ipairs(ctx.declined) do table.insert(parts, '- ' .. d) end
  end

  table.insert(parts, [[


### Diff (annotated)

The diff below has been pre-annotated with absolute new-file line numbers so
you do NOT need to count lines. Each non-header line is formatted as:

  `+ NNNNN | <text>`  — added line; cite NNNNN as its line number
  `  NNNNN | <text>`  — context line; NNNNN is its new-file line number
  `-       | <text>`  — removed line; do NOT cite a line number for these

When you report a finding, use the NNNNN number shown in the left column for
the cited line. Do not invent or recompute line numbers.

```diff
]])
  table.insert(parts, (ctx.diff or '') .. '\n```\n')
  table.insert(parts, '\nEmit your findings as a single fenced JSON block per your instructions. Nothing after it.')

  return table.concat(parts, '\n')
end
M._build_prompt = build_prompt

-- Spawn one agent. Returns the vim.system handle (so callers can cancel).
--
-- The prompt is piped via stdin, not argv, because argv has an OS-level size
-- limit (~128KB on Linux) and our prompts routinely include the full diff
-- plus CLAUDE.md/AGENTS.md. `claude -p` with no positional prompt reads from
-- stdin, which has no practical size limit.
function M.run_one(agent, ctx, on)
  on = on or {}
  local model = agent.model or DEFAULT_MODEL
  local prompt = build_prompt(agent, ctx)

  local buf = { text = {}, final_result = nil, pending = '' }

  -- Log the outbound prompt size so we can spot truncation cliffs quickly.
  log.append(agent.name, string.format(
    '[ullr runner] spawning; model=%s prompt_bytes=%d diff_bytes=%d',
    model, #prompt, #(ctx.diff or '')))

  if on.start then on.start(agent.name) end

  return vim.system(
    { 'claude', '-p',
      '--output-format', 'stream-json',
      '--verbose',         -- stream-json requires --verbose on current CLI
      '--model', model,
    },
    {
      text = true,
      cwd = ctx.cwd,
      stdin = prompt,
      stdout = function(err, chunk)
        if err or not chunk then return end
        vim.schedule(function()
          buf.pending = line_split(chunk, buf.pending, function(line)
            log.append(agent.name, line)
            local ok, evt = pcall(vim.json.decode, line)
            if ok and type(evt) == 'table' then
              dispatch_event(agent.name, evt, on, buf)
            end
            -- malformed lines are ignored; the final result still comes through.
          end)
        end)
      end,
    },
    function(obj)
      vim.schedule(function()
        -- Surface stderr regardless of exit code — a 0-exit with stderr
        -- output is the silent-failure case we just got bitten by.
        if obj.stderr and obj.stderr ~= '' then
          log.append(agent.name, '[ullr runner] stderr: ' .. obj.stderr)
        end

        if obj.code ~= 0 then
          if on.error then
            on.error(agent.name, string.format('exit %d: %s',
              obj.code, obj.stderr or ''))
          end
          return
        end

        local raw = buf.final_result or table.concat(buf.text, '')
        log.append(agent.name, string.format(
          '[ullr runner] exit 0; final_result_bytes=%d text_blocks=%d',
          #(buf.final_result or ''), #buf.text))

        local findings, parse_err = extract_findings(raw)
        if not findings then
          if on.error then on.error(agent.name, parse_err) end
          return
        end
        if on.done then on.done(agent.name, findings, raw) end
      end)
    end
  )
end

-- Fan out: run every agent in `agents` in parallel. Returns the table of
-- handles keyed by name (callers can cancel by iterating and calling :kill()).
function M.run_all(agents, ctx, on)
  local handles = {}
  for _, agent in ipairs(agents) do
    handles[agent.name] = M.run_one(agent, ctx, on)
  end
  return handles
end

return M
