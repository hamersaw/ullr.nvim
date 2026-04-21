# TODO / Rough edges

Tracked separately from the README so usage docs stay focused. Each item is a
known compromise, gap, or future enhancement — not a bug.

## Known limitations

### Comment anchoring
- **Pinned to `(file, line_start, line_end)`.** Any commit that shifts lines
  leaves the comment stranded where it was, not on the code it described.
- Fix path: hash the anchor line's content at creation time, re-locate on
  buffer load, mark stale if we can't find a match. ~100–200 lines.
- Not doing this in v1 because the user confirmed sessions are ephemeral.

### Persistence
- **In-memory only.** `VimLeavePre` calls `state.reset()`. Quit = start over.
- Fix path: serialize `state.all()` to `~/.local/share/nvim/ullr/<repo-hash>.json`
  on write, hydrate on `setup()`.
- Not doing this in v1 for the same reason as above.

### Agent orchestration
- **`claude -p "/ullr review"` assumes slash commands fire in `-p` mode.** If
  that breaks, fallback is `claude -p "Run the ullr skill: review"` or invoke
  the agents directly by reading `~/.claude/ullr/agents/*.md` and spawning
  four parallel `claude -p` calls with each prompt.
- **No progress feedback.** You get one `[ullr] running /ullr review …` toast,
  then wait. A long review feels dead.
- Fix path: `claude -p --output-format stream-json` + incremental injection as
  findings come in. Requires a JSON line parser and a different state-machine
  in `agents.lua`.

### Output parser
- **Format-coupled to `~/.claude/skills/ullr/SKILL.md`.** Any tweak to the
  skill's markdown format (section headers, finding shape, dash character)
  silently drops findings.
- Fix path: ask the skill to emit JSON as its final block (e.g. a fenced
  ```` ```json ```` block) and parse that instead of the pretty markdown.
  Would make the parser trivially robust.

### Declined-items exclusion
- **Best-effort only.** We append a "do not re-suggest" list to the prompt.
  No guarantee the model honors it perfectly across runs.
- Fix path: post-filter on the client side using `state.fingerprint()`, drop
  any incoming finding whose fingerprint matches a declined one. (Already
  half-wired — `agents.lua` checks declined fingerprints before inserting
  new findings. Just needs stronger dedup logic for near-matches.)

### Diff viewer integration (mini.diff)
- **We don't actually restrict commenting to changed files.** You can
  `:UllrComment` on any buffer in the repo. That's by design (you might want
  to annotate a non-changed file the diff references), but it's easy to
  accidentally comment on a file that isn't part of the branch.
- Fix path: warn (don't block) if the file isn't in `diff.changed_files()`.
- **`:UllrOpen` replaces mini.diff's global source** via `MiniDiff.setup()`.
  Users who had their own mini.diff source configured (e.g. git-index) lose
  it for the rest of the session.
- Fix path: capture the previous source before replacing, restore it in a new
  `:UllrClose` command. ~30 lines in `diff.lua`.
- **Ref-text lookup blocks on every buffer attach.** The custom source shells
  out to `git show <merge-base>:<path>` synchronously inside the scheduled
  callback, which is fine for small files but adds latency when opening many
  buffers.
- Fix path: cache ref text per `(path, merge-base-sha)`. Invalidate on
  `:UllrReset` or when `merge_base()` changes.
- **Non-text files get garbled ref content.** `git show` returns raw bytes;
  binary files emit noise. mini.diff's behavior on binary content is
  undefined.
- Fix path: skip ref attachment when the file doesn't match a text mimetype,
  or when `git show` output contains NULs.

### Base ref
- **Single global `base_ref`.** Can't review against multiple bases in one
  session.
- Fix path: optional arg to `:UllrOpen` and `:UllrAgents` — minor.

## Ideas for v2+

- **Per-agent toggles.** `:UllrAgents bugs` already works (the skill supports
  it). Surface a picker so you can run subsets without typing.
- **Rerun with context.** When an agent suggests something, let the user hit
  `<leader>rr` on that finding to spawn a focused follow-up agent that reads
  surrounding code and refines the suggestion.
- **Inline fix application.** Each accepted comment with a `Fix:` line could
  optionally kick off `claude` with just that one fix scope — skip the export
  step for trivial changes.
- **Status line integration.** Show `n pending / n accepted / n declined` in
  the statusline while a review session is active.
- **Git worktree awareness.** If the user is on a worktree checkout,
  `diff.repo_root()` returns the worktree path — verify agent runs still work
  correctly there.
- **Telescope picker.** `:Telescope ullr` to browse comments with previews
  instead of the quickfix list.
- **LSP-style code actions.** Accepted comments with `Fix:` lines could be
  surfaced as code actions on the relevant lines.

## Things explicitly NOT doing

- **Cross-session persistence.** User confirmed ephemeral is correct.
- **Multi-user review / shared state.** This is a single-developer tool, not
  a GitHub PR replacement.
- **Comment threading / replies.** If you need conversation, use a real PR.
- **Comment persistence across line shifts.** See "Comment anchoring" above —
  deliberate scope cut for v1.
