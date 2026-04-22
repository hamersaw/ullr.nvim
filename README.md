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
  - [`MunifTanjim/nui.nvim`](https://github.com/MunifTanjim/nui.nvim) (optional
    — falls back to `vim.ui.input` if missing)
  - [`gh`](https://cli.github.com) CLI, authenticated (`gh auth login`) —
    used to resolve the PR's true base ref; also required for `:UllrExportGH`.

## Install (vim-plug)

```vim
Plug 'MunifTanjim/nui.nvim'
Plug '~/Development/ullr.nvim'    " or 'hamersaw/ullr.nvim' once published
```

Configuration is optional — the plugin calls `setup()` with sensible defaults
on load. Override like this:

```lua
require('ullr').setup({
  base_ref = 'origin/main',       -- fallback only; see note below
  keymaps  = { enable = true, prefix = '<leader>r' },
})
```

**Base ref resolution.** ullr asks `gh pr view` what the current branch's PR
actually targets and uses that as the base — either the exact base commit
(`baseRefOid`) if it's present locally, or `<remote>/<baseRefName>` (trying
`upstream` before `origin`). This matters for fork workflows: a stale
`origin/main` on a fork can drift behind `upstream/main`, and if you've pulled
upstream into your branch the merge-base against `origin/main` will wrongly
include those upstream commits as "your changes." Configured `base_ref` is the
fallback when `gh` is missing, no PR exists, or the base can't be resolved.

## Workflow

1. **Start the review.** `<leader>ro` opens a quickfix list of files changed
   vs the PR base. Navigate with `:cn` / `:cp`. On any changed file, `<leader>rt`
   toggles a side-by-side diff split (base on the right) against the file's
   contents at the PR base — native Neovim diff mode, so `]c` / `[c` navigate
   hunks and `do` / `dp` pull changes across. `<leader>rt` again tears the
   split down.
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
| `:UllrOpen`                  | Start review: quickfix of files changed vs the PR base |
| `:UllrDiffToggle`            | Toggle a side-by-side diff split of the current file vs the PR base |
| `:UllrComment`               | Add a comment on the current line or selection      |
| `:UllrAccept`                | Accept the comment under the cursor                 |
| `:UllrDecline`               | Decline the comment under the cursor                |
| `:UllrDelete`                | Delete the comment under the cursor                 |
| `:UllrAgents [action]`       | Run `/ullr` skill. Action defaults to `review`.     |
| `:UllrAgentsFixture <path>`  | Inject findings from a pre-baked markdown file (dev) |
| `:UllrExportClip`            | Copy comments to clipboard, formatted for an agent to apply |
| `:UllrExportGH`              | Post comments as a PR review on the current branch via `gh` |
| `:UllrList`                  | Open all comments in the quickfix window            |
| `:UllrReset`                 | Clear all comments                                   |

## Default keymaps

All under `<leader>r` by default:

| Keys          | Command              |
|---------------|----------------------|
| `<leader>ro`  | `:UllrOpen`          |
| `<leader>rt`  | `:UllrDiffToggle`    |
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
