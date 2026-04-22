# ullr.nvim

Agent-assisted PR review inside Neovim. Diff your branch against `origin/main`,
annotate lines with comments, fan out parallel review agents (bugs, perf,
tests, compliance) directly against the `claude` CLI, accept or decline their
findings, and export the survivors as markdown you can feed back to a coding
agent.

## Requirements

- Neovim **0.10+**
- [`claude`](https://docs.anthropic.com/claude/docs/claude-code) CLI on `$PATH`
- Agent prompts ship with the plugin at `agents/{bugs,perf,tests,compliance}.md`.
  Add or override via `setup({ agents = { ... } })` — no external skill install.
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
2. **Comment a line or range.** `<leader>rc` in normal or visual mode opens a
   multi-line popup (`<CR>`/`<C-s>` submits, `<Esc>`/`q` cancels). The line
   gets a sign (`■`) and an end-of-line label. Run `<leader>rc` again on a
   line with an existing comment — no visual range — and the same popup
   re-opens pre-filled with the current text so you can edit it in place;
   agent findings edit the same way (the `source` stays as the agent, so the
   sign/label don't change).
3. **Run the agents.** `<leader>rg` fans out all four agents (`bugs`, `perf`,
   `tests`, `compliance`) as parallel `claude -p` processes, streaming
   progress into a floating status window. Each agent's JSON findings are
   parsed and injected as pending comments as it completes — incremental, not
   all-at-once.
4. **Triage.** `<leader>rn` / `<leader>rP` to navigate. `<leader>ra` to accept,
   `<leader>rd` to decline. Declined comments are kept in-memory and excluded
   from the next agent run so the same finding isn't re-suggested.
5. **Export.** Two paths:
   - `<leader>ry` (or `:UllrExportClip`) copies the grouped markdown to the
     system clipboard — paste into `claude` to apply.
   - `<leader>rG` (or `:UllrExportGH [<owner>/<repo>#<number>]`) posts the
     comments as a GitHub PR review (via `gh`). Auto-detects the PR via
     `gh pr view`; pass an explicit ref when gh can't resolve one — e.g.
     fork PRs without `gh pr checkout` set up, or worktrees where
     `gh pr view` picks the wrong PR. Before posting, a popup prompts for
     the top-level review body (pre-filled with a short default; submit as-is
     or edit). Each comment becomes an inline review comment on the
     referenced line(s).
6. **Apply.** Hand the export to `claude`:
   ```
   claude "apply the review comments in /tmp/review.md"
   ```

## Commands

| Command                      | Description                                          |
|------------------------------|------------------------------------------------------|
| `:UllrOpen`                  | Start review: quickfix of files changed vs the PR base |
| `:UllrDiffToggle`            | Toggle a side-by-side diff split of the current file vs the PR base |
| `:UllrComment`               | Add a comment on the current line or selection; on a line with an existing comment (no visual range), edits it in place |
| `:UllrAccept`                | Accept the comment under the cursor                 |
| `:UllrDecline`               | Decline the comment under the cursor                |
| `:UllrDelete`                | Delete the comment under the cursor                 |
| `:UllrAgents [action]`       | Run agents. Action defaults to `review` (all agents); also accepts any agent name or user-defined action |
| `:UllrAgentsLog [filter]`    | Open raw stream-json log + live progress header; optional agent/action filter |
| `:UllrAgentsLogClear`        | Wipe the stream-json log ring buffer                |
| `:UllrAgentsStatusClose`     | Dismiss the agent status float (if stuck on an error) |
| `:UllrExportClip`            | Copy comments to clipboard as markdown               |
| `:UllrExportGH [<owner>/<repo>#<number>]` | Post comments as a PR review via `gh`; auto-detects the PR, or uses the explicit ref when supplied (fork PRs, ambiguous worktrees). Prompts for the top-level review body |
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

A flat numbered list of review comments, each tagged with a type (`ISSUE`,
`SUGGESTION`, or `NOTE`) and a backtick-wrapped location. Designed to be
pasted straight into a coding agent prompt.

Type mapping from ullr's internal model:
- Human comments → `NOTE`
- Agent findings, severity `critical` or `high` → `ISSUE`
- Agent findings, everything else → `SUGGESTION`

Comments are sorted alphabetically by file, then ascending by line within a
file. The legend only lists types actually present.

````markdown
I reviewed your code and have the following comments. Please address them.

Comment types: ISSUE (problems to fix), SUGGESTION (improvements), NOTE (observations)

1. **[ISSUE]** `src/auth.rs:42` - Token not validated before use — Token is dereferenced before the Option::is_some() check, causing a panic on any unauthenticated request. — **Fix:** Move the is_some() guard above the .unwrap() call on line 40.
2. **[NOTE]** `README.md:5` - capitalize project name.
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
- **Declined-items exclusion is best-effort.** Agents are told "do not
  re-suggest these" — there's no guarantee they honor the list perfectly.
- **Single base ref.** `base_ref` is global per-session; no per-invocation
  override yet.

## Acknowledgements

- [tuicr](https://github.com/agavra/tuicr) — terminal-UI code review tool;
  its review-output format (numbered list, `[TYPE]` tags, backtick-wrapped
  locators) inspired the export format used by `:UllrExportClip`.
