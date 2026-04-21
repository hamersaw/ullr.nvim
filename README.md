# ullr.nvim

Agent-assisted PR review inside Neovim. Diff your branch against `origin/main`,
annotate lines with comments, fan out parallel review agents via the
[`/ullr`](https://github.com/hamersaw) skill, accept or decline their findings,
and export the survivors as a machine-parseable file you can feed back to
`claude` to make the changes.

## Requirements

- Neovim **0.10+**
- [`claude`](https://docs.anthropic.com/claude/docs/claude-code) CLI on `$PATH`
- The `ullr` skill installed at `~/.claude/skills/ullr/` with its agents at
  `~/.claude/ullr/agents/{bugs,perf,tests,compliance}.md`
- Runtime dependencies:
  - [`nvim-mini/mini.diff`](https://github.com/nvim-mini/mini.diff)
  - [`MunifTanjim/nui.nvim`](https://github.com/MunifTanjim/nui.nvim) (optional
    — falls back to `vim.ui.input` if missing)
  - [`gh`](https://cli.github.com) CLI, authenticated (`gh auth login`) —
    required only for `:UllrExportGH`.

## Install (vim-plug)

```vim
Plug 'nvim-mini/mini.diff'
Plug 'MunifTanjim/nui.nvim'
Plug '~/Development/ullr.nvim'    " or 'hamersaw/ullr.nvim' once published
```

Configuration is optional — the plugin calls `setup()` with sensible defaults
on load. Override like this:

```lua
require('ullr').setup({
  base_ref = 'origin/main',
  overlay  = false,               -- turn on MiniDiff.toggle_overlay when UllrOpen fires
  keymaps  = { enable = true, prefix = '<leader>r' },
})
```

Note: `:UllrOpen` calls `MiniDiff.setup({ source = … })` with a source pointed
at your branch's merge-base. That **replaces** mini.diff's existing source
(normally git-index) for the rest of the session. Re-invoke your own
`MiniDiff.setup(...)` to revert.

## Workflow

1. **Start the review.** `<leader>ro` points mini.diff at `merge-base(HEAD,
   origin/main)` and opens a quickfix list of changed files. Diff signs appear
   in every file's gutter; if `overlay = true` was configured, inline
   highlights show added/changed/removed regions directly in the buffer.
2. **Comment a line or range.** `<leader>rc` in normal or visual mode. A nui
   popup prompts for the text. The line gets a sign (`■`) and an end-of-line
   label.
3. **Run the agents.** `<leader>rg` fires `claude -p "/ullr review"` async in
   the repo root. All four agents (`bugs`, `perf`, `tests`, `compliance`) run
   in parallel inside the skill. When the skill returns, findings are parsed
   and injected as pending comments, tagged by source.
4. **Triage.** `<leader>rn` / `<leader>rP` to navigate. `<leader>ra` to accept,
   `<leader>rd` to decline. Declined comments are kept in-memory and excluded
   from the next agent run so the same finding isn't re-suggested.
5. **Export.** Two paths:
   - `<leader>ry` (or `:UllrExportClip`) copies the grouped markdown to the
     system clipboard — paste into `claude` to apply.
   - `<leader>rG` (or `:UllrExportGH`) posts the comments as a GitHub PR
     review on the current branch (via `gh`). Each comment becomes an inline
     review comment on the referenced line(s).
6. **Apply.** Hand the export to `claude`:
   ```
   claude "apply the review comments in /tmp/review.md"
   ```

## Commands

| Command                      | Description                                          |
|------------------------------|------------------------------------------------------|
| `:UllrOpen`                  | Start review: configure mini.diff + list changed files |
| `:UllrComment`               | Add a comment on the current line or selection      |
| `:UllrAccept`                | Accept the comment under the cursor                 |
| `:UllrDecline`               | Decline the comment under the cursor                |
| `:UllrDelete`                | Delete the comment under the cursor                 |
| `:UllrAgents [action]`       | Run `/ullr` skill. Action defaults to `review`.     |
| `:UllrExportClip`            | Copy comments to clipboard, formatted for an agent to apply |
| `:UllrExportGH`              | Post comments as a PR review on the current branch via `gh` |
| `:UllrList`                  | Open all comments in the quickfix window            |
| `:UllrReset`                 | Clear all comments                                   |

## Default keymaps

All under `<leader>r` by default:

| Keys          | Command              |
|---------------|----------------------|
| `<leader>ro`  | `:UllrOpen`          |
| `<leader>rc`  | `:UllrComment`       |
| `<leader>ra`  | `:UllrAccept`        |
| `<leader>rd`  | `:UllrDecline`       |
| `<leader>rD`  | `:UllrDelete`        |
| `<leader>rg`  | `:UllrAgents`        |
| `<leader>ry`  | `:UllrExportClip`    |
| `<leader>rG`  | `:UllrExportGH`      |
| `<leader>rl`  | `:UllrList`          |

Disable with `keymaps.enable = false` in setup; use commands directly.

## Export format

Markdown, grouped by file, designed to be pasted straight into `claude`.
Each file gets one `##` section; within it, each comment is a bullet with a
line marker (`L42` or `L42-50`), title, optional context, and optional
suggested fix:

````markdown
# Review follow-ups — apply each bullet as a change; bullets are grouped by file.

## src/auth.rs

- **L42** — Token not validated before use.

  **Context:** Token is dereferenced before the Option::is_some() check, causing a panic on any unauthenticated request.

  **Fix:** Move the is_some() guard above the .unwrap() call on line 40.

## README.md

- **L5** — capitalize project name.
````

Only human comments and accepted agent comments are exported. Export fails
loudly if any agent comment is still pending — triage them (accept or
decline) before running `:UllrExportClip`.

## Known limitations

These are deliberate tradeoffs for the v1 mock-up — see `TODO.md` for the
longer list.

- **Comments don't follow line shifts.** They're pinned to `(file, line)`. If
  you commit and the line moves, the comment sticks where it was. Treat a
  session as ephemeral: review, export, move on.
- **No persistence.** Comments live in memory only. They're cleared on
  `VimLeavePre`, so quit = reset.
- **`:UllrOpen` replaces mini.diff's global source** with one pointed at the
  merge-base. Revert by re-invoking your own `MiniDiff.setup(...)`.
- **`:UllrExportGH` fails if any comment is on an unchanged line.** GitHub's
  review API only accepts inline comments on lines present in the PR diff.
  If the POST is rejected with a 422, decline or re-anchor the offending
  comment and retry.
- **Parser is format-coupled.** `agents.lua::parse_findings` assumes the exact
  markdown shape emitted by `~/.claude/skills/ullr/SKILL.md`. If you change
  that skill's output format, update the parser.
- **`claude -p "/ullr review"` trusts that slash commands fire in
  non-interactive mode.** If Anthropic changes that behavior, swap to a plain
  prompt like `"Run the ullr skill: review"`.
- **No streaming.** You wait for the full review, then see all findings at
  once. No incremental updates.
- **Declined-items exclusion is best-effort.** The skill is told "do not
  re-suggest these" — there's no guarantee it honors the list perfectly.
- **Single base ref.** `base_ref` is global per-session; no per-invocation
  override yet.
