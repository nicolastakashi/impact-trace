# Collect

One week of your work, from 8 sources, into `data/impact.db`.

```
╭──────────────╮   ╭──────────────╮   ╭──────────────╮
│ 🤖 claude -p │━━▶│ 📄 raw JSON  │━━▶│ 🧪 ingest    │
│ skill, Haiku │   │ data/raw/W42 │   │ checks, SQL  │
╰──────────────╯   ╰──────────────╯   ╰──────────────╯
```

| Source | What | Skill |
|---|---|---|
| GitHub | PRs, review comments received | `collect-github` |
| Reviews | every review you submitted, with its date | `collect-reviews` |
| Requests | who asked you or your teams for a review, with its date | `collect-requests` |
| Linear | your issues and their projects | `collect-linear` |
| Slack | your messages and mentions of you, one call per page | `collect-slack` |
| Calendar | meetings with someone else that you did not decline | `collect-calendar` |
| Drive | docs you own, created or changed that week | `collect-drive` |
| Meetings | the summary, decisions and next steps of your meetings' Gemini notes | `collect-meetings` |

## Why it works this way

- **Claude collects, code checks.** Claude Code already has your logins and connectors, so
  no collector is written twice. `--json-schema` fixes the shape. `ingest` checks the rest.
- **Read-only.** Each call gets only the tools it needs (`--allowedTools` in `run.sh`).
- **Claude copies, code filters.** Claude returns every row; code drops rows outside the
  week. When Haiku filtered dates itself, it lost an issue.
- **Independent counts.** `gh` counts your merged PRs and the PRs you reviewed on its own.
  If Claude returned fewer, `ingest` exits 2, and so does a source that failed. The review
  counts run before the collection, so a review you submit while it runs adds a PR
  instead of flagging the week (W44 failed four days in a row on that).
- **Reviews by date, not by PR.** Search can only filter PRs by their last update, so a PR
  you reviewed weeks ago counted again when its author pushed. Each review now counts in
  the week you submitted it (W42: 9 counted before, 5 real).
- **Asked you, or asked your team.** A request that names you and a CODEOWNERS request to
  your team are two numbers. Since W36: 32 PRs still wait on you, 722 on you or a team.
  Search shows only requests still open, so the PR timeline gives the date of each one.
- **Slack one page per call.** A day in one call read 11 pages and returned the first 20
  rows. Now `run.sh` passes each next cursor itself and ingest joins the pages. Code checks
  that the rows fill all but the last two pages (the last can come back empty), and drops
  rows from other days.
- **Decisions from meetings.** Gemini notes created in the week become `meeting_notes`
  events, linked to the calendar meeting that attaches the notes doc, so a meeting and what
  it decided show in one thread.

Code: `run.sh`, `.claude/skills/collect-*`, `jobs/ingest.ts`. Next: [threads](threads.md).
