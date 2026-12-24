#!/usr/bin/env bash
# Collect one ISO week with Claude Code, then ingest it.
# Usage: ./run.sh [YYYY-MM-DD Monday]   (default: this week's Monday)
set -euo pipefail
cd "$(dirname "$0")"

monday=${1:-$(python3 -c 'import datetime as d; t=d.date.today(); print(t-d.timedelta(t.weekday()))')}
week=$(python3 -c '
import datetime as d, sys
m = d.date.fromisoformat(sys.argv[1])
if m.weekday() != 0: sys.exit(f"{m} is not a Monday")
y, w, _ = m.isocalendar(); print(f"{y}-W{w:02d}")' "$monday")
sunday=$(python3 -c 'import datetime as d,sys; print(d.date.fromisoformat(sys.argv[1])+d.timedelta(6))' "$monday")
out="data/raw/$week"; mkdir -p "$out"

# Who you are comes from the setup page.
[ -f data/config.json ] || { echo "No data/config.json yet. Run bun app/server.ts and open http://127.0.0.1:4317/#/setup" >&2; exit 1; }
cfg() { python3 -c 'import json,sys; v=json.load(open("data/config.json"))[sys.argv[1]]; print(",".join(v) if isinstance(v,list) else v)' "$1"; }
login=$(cfg github); orgs=$(cfg orgs); name=$(cfg name)

# Read-only tools per source. The skill forbids write flags on `gh api`; the prefix
# pattern alone cannot. ponytail: prompt-level guard, move to a wrapper script if it slips.
linear_tools="mcp__claude_ai_Linear__list_issues,mcp__claude_ai_Linear__get_issue,mcp__claude_ai_Linear__list_projects"
github_tools="Bash(gh search prs:*),Bash(gh api --paginate repos/:*)"
slack_tools="mcp__claude_ai_Slack__slack_search_public_and_private"
calendar_tools="mcp__claude_ai_Google_Calendar__list_events"
drive_tools="mcp__claude_ai_Google_Drive__search_files"
meetings_tools="mcp__claude_ai_Google_Drive__search_files,mcp__claude_ai_Google_Drive__read_file_content"

collect() { # source tools [skill args]: the raw file is named after the source
  echo "▶ $1 $week"
  claude -p "/collect-${1%%_*} $monday ${3:-}" \
    --model haiku \
    --allowedTools "$2" \
    --output-format json \
    --json-schema "$(cat "schemas/${1%%_*}.json")" \
    < /dev/null > "$out/$1.run.json"
}

# One call per Slack page, the cursor passed on by code: a call that paged by itself read
# 11 pages and returned the first 20 rows. Ingest joins the pages.
collect_pages() { # source pass day [name]
  local page=1 cursor=-
  rm -f "$out/$1.run.json" "$out/$1".p*.run.json
  while :; do
    collect "$1.p$page" "$slack_tools" "$2 $3 $cursor ${4:-}"
    cursor=$(jq -r '.structured_output.next_cursor // empty' "$out/$1.p$page.run.json")
    # ponytail: 40 pages (800 rows) a day; past it the day stays flagged as not exhausted.
    [ -n "$cursor" ] && [ "$page" -lt 40 ] || break
    page=$((page + 1))
  done
}

# GitHub's secondary rate limit trips when a run closes several weeks back to back, and it
# clears in about a minute: wait and try again before failing the week.
gh() {
  local result try
  for try in 1 2 3; do
    result=$(command gh "$@") && { [ -z "$result" ] || printf '%s\n' "$result"; return; }
    [ "$try" = 3 ] || { echo "gh failed, try $try of 3, waiting 60s" >&2; sleep 60; }
  done
  return 1
}

# Searched before the collection, so a review submitted while it runs cannot make it look
# short: ingest takes these as a floor.
gh search prs --reviewed-by "$login" --updated ">=$monday" --limit 1000 \
  --json author --jq "[.[]|select(.author.login!=\"$login\")]|length" > "$out/reviews.expected"
# PRs that asked you or your teams, or that you reviewed. A request added or removed while the
# collection runs moves a PR in or out of the search, so the floor is the PRs in the search
# before and after it.
requested() {
  { gh search prs --review-requested "$login" --updated ">=$monday" --limit 1000 --json url,author
    gh search prs --reviewed-by "$login" --updated ">=$monday" --limit 1000 --json url,author; } |
    jq -s "[add[]|select(.author.login!=\"$login\")|.url]|unique"
}
requested > "$out/requests.before.json"

collect linear "$linear_tools"
collect github "$github_tools" "$login ${orgs:--}"
# Reviews by when you submitted them: search can only filter PRs by their last update.
collect reviews "$github_tools" "$login"
# Who asked you: GitHub keeps a request on the PR timeline, searches only show pending ones.
collect requests "$github_tools" "$login"
# One pass and one day at a time: a single call skipped the mention pass.
for i in 0 1 2 3 4 5 6; do
  day=$(python3 -c 'import datetime as d,sys; print(d.date.fromisoformat(sys.argv[1])+d.timedelta(int(sys.argv[2])))' "$monday" "$i")
  # A day that has not happened has no messages; Haiku answered those with today's.
  [[ "$day" > "$(date +%F)" ]] && continue
  collect_pages "slack_own_$((i + 1))" own "$day"
  collect_pages "slack_mention_$((i + 1))" mention "$day" "$name"
done
collect calendar "$calendar_tools"
collect drive "$drive_tools"
collect meetings "$meetings_tools"

# Independent count for GitHub, to catch rows Claude dropped.
gh search prs --author "$login" --merged --merged-at "$monday..$sunday" --limit 200 \
  --json repository --jq "[.[]|select(.repository.nameWithOwner|startswith(\"$login/\")|not)]|length" \
  > "$out/github.expected"
gh search prs --author "$login" --created "$monday..$sunday" --limit 200 \
  --json repository --jq "[.[]|select(.repository.nameWithOwner|startswith(\"$login/\")|not)]|length" \
  > "$out/github_opened.expected"
requested | jq --slurpfile before "$out/requests.before.json" '$before[0] - ($before[0] - .) | length' \
  > "$out/requests.expected"
# Your teams, for the ingest filter.
gh api --paginate user/teams --jq '.[]|"team:\(.organization.login)/\(.slug)"' > "$out/teams.txt"

# Exit 2 is a short count: what was stored still gets projects and labels, and the week ends
# flagged so the schedule says so and retries it. Any other failure stops here.
ingest=0; bun jobs/ingest.ts "$week" || ingest=$?
[ "$ingest" = 0 ] || [ "$ingest" = 2 ] || exit "$ingest"

# Place threads Linear does not put in a project, before labels, so labels see whole threads.
echo "▶ projects $week"
bun jobs/assign.ts emit "$week" > "$out/unplaced.json"
claude -p "/assign-projects $week" --model sonnet --output-format json \
  --json-schema "$(cat schemas/assign.json)" < "$out/unplaced.json" > "$out/assign.run.json"
bun jobs/assign.ts save "$week" "$out/assign.run.json"

# Labels are judgment, not lifting: a stronger model, no tools, only the threads as input.
echo "▶ labels $week"
bun jobs/review.ts emit "$week" > "$out/threads.json"
claude -p "/suggest-labels $week" --model sonnet --output-format json \
  --json-schema "$(cat schemas/labels.json)" < "$out/threads.json" > "$out/labels.run.json"
bun jobs/review.ts save "$week" "$out/labels.run.json"

# Praise, asks and bots among the mentions of you: North shows praise and who comes to you.
echo "▶ mentions $week"
bun jobs/mentions.ts emit "$week" > "$out/mentions.json"
claude -p "/classify-mentions $week" --model sonnet --output-format json \
  --json-schema "$(cat schemas/mentions.json)" < "$out/mentions.json" > "$out/mentions.run.json"
bun jobs/mentions.ts save "$week" "$out/mentions.run.json"

# Feedback on how you show up, from your own messages: Claude quotes, the code checks quotes and counts.
# Once per week, after it ends: the weekday runs would pay for feedback on half a week.
# Not on a flagged week: feedback closes a week, and a flagged week must stay open to retry.
if [ "$ingest" = 0 ] && [[ "$(date +%F)" > "$sunday" ]]; then
  echo "▶ feedback $week"
  if [ "$(bun jobs/feedback.ts count "$week")" = 0 ]; then bun jobs/feedback.ts empty "$week"; else
  bun jobs/feedback.ts emit "$week" > "$out/feedback.json"
  claude -p "/weekly-feedback $week" --model sonnet --output-format json \
    --json-schema "$(cat schemas/feedback.json)" < "$out/feedback.json" > "$out/feedback.run.json"
  bun jobs/feedback.ts save "$week" "$out/feedback.run.json"; fi
fi

exit "$ingest"
