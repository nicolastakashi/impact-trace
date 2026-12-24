---
name: collect-meetings
description: Collect the decisions from the Gemini notes of your meetings in one ISO week, as JSON for impact-trace. Read-only.
argument-hint: "<YYYY-MM-DD of the Monday>"
---

`$ARGUMENTS` is the Monday that starts the week. Collect facts, copy, never interpret.
Do not judge which meetings or decisions matter: the ingest step does that in code.

You are read-only. Never create, update, copy, share or trash a file.

## 1. Find the notes

`search_files` with `excludeContentSnippets: true`, `pageSize: 100` and this query, where
START is `<Monday>T00:00:00Z` and END is `<next Monday>T00:00:00Z`:

`title contains 'Notes by Gemini' and mimeType = 'application/vnd.google-apps.document' and createdTime >= 'START' and createdTime < 'END'`

Page with `pageToken` until no `nextPageToken` comes back or a page is empty.
Pages can repeat a file: keep it once. Shortcuts are not documents: the query leaves them out.

## 2. Read each note

`read_file_content` with the file `id`, once per note. Copy from the notes, never write your own:

- `summary`: the one paragraph under the meeting's title, before the first section.
- `decisions`: each bullet under `Decisions`, as written, bold title included. Empty when the
  notes have no `Decisions` section.
- `next_steps`: each bullet under the first `Next steps`, as written, owner in brackets included.

If a read fails, still return the note with `summary: ""` and empty lists.

## 3. Rows

One row per note. `id` is the file `id`, `title` its `title`, `url` its `viewUrl`,
`created_time` its `createdTime`.

An empty result is a valid answer: return `notes: []`.

`pages_read` counts every `search_files` call. `exhausted` is true only when the last page
came back without `nextPageToken` or empty.

Return only the structured output. Nothing else.
