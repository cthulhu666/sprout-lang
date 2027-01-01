# pr-tracker

A side pane (or a band above the prompt) that lists PRs with their CI state, the
`/sprout-review` runs for each, and the issues those runs found with their status.
The same plugin ships the `/pr-tracker:sprout-review` skill (`skills/sprout-review/`) that writes
the ledger.

## Commands

- `/prs` shows it; `/prs pane` and `/prs band` pick the view.
- `/prs add <n…>` and `/prs remove <n…>` edit the list. The reply names a PR whose lookup failed
  (still added) and one that is not tracked (nothing removed). The list holds the PRs added here plus
  any PR that a review from any session in this repo (the ledger is shared) finished after this
  session started, unless removed.
- The default view draws only PRs this session created (`gh pr create`) or added by hand. Of the
  PR URLs such a command printed, those created while it ran count, by GitHub's `createdAt`. The
  `all` button draws the full list; `mine` switches back. Each new session starts on `mine`.
  Scope only filters the drawing: auto-adding goes on for every PR, and polling for every PR but
  merged ones (see Data). A PR you opened that the scope then hides stops being the chosen one;
  the newest open PR is expanded instead.
- The footer (updated time, `refresh`, view, scope, `clear merged`) wraps onto more lines on a
  narrow pane or band; the list gives up rows for them.
- `clear merged (k)` appears when `k` drawn PRs are merged; it removes them, and later review
  runs do not add them back.

## Data

- `gh pr view`, in three kinds of round. A timer ticks every 60 s and fetches only open PRs whose
  checks are pending or not yet posted; every 5th tick fetches every PR except merged ones. The
  same wider round runs at session start, on `/prs add`, after `git push` or `gh pr` in Bash and
  when a review adds a PR. The footer `refresh` button fetches every PR, merged ones too. A merged
  PR keeps its last data until `refresh`. An open PR's header shows its mergeability, and its
  base branch when that is not `master`.
- The review ledger every 5 s, only through the plugin's `scripts/review_ledger.sh` (`runs`,
  `dir`, `issues`), run with the repo root as cwd.

## Loading

In this repo Claude Code loads it as `pr-tracker@skills-dir` in a trusted checkout. No install step.
Do not install `pr-tracker@sprout` here: an installed marketplace plugin wins over the
`@skills-dir` copy by manifest name, so worktree edits would stop taking effect
([name conflicts](https://code.claude.com/docs/en/plugins/loading.md#name-conflicts)).
In another repo, from its checkout:

```
claude plugin marketplace add cthulhu666/sprout-lang --scope project \
  --sparse .claude-plugin .claude/skills/pr-tracker
claude plugin install pr-tracker@sprout --scope project
```

`plugin install` does not fetch a marketplace that is only declared in settings, so `add` comes
first. `add` rewrites `.claude/settings.json` without `"autoUpdate": true`; put it back on the
`sprout` entry and commit the file. `plugin.json` has no `version`, so each commit is an update
([omit `version`](https://code.claude.com/docs/en/plugins/host-marketplace#release-a-new-version):
"users track your commits instead").
`.claude-plugin/types/` is written on first load and is gitignored; `tsc -p` needs the plugin to
have loaded once, because `tsconfig.json` extends it.

## Check

- `just test-pr-tracker` (local only; CI has no `claude` CLI)
- `claude plugin validate .claude/skills/pr-tracker`
