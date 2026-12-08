---
name: desk
description: Read and edit the user's Desk planner (daily pages with top priorities, brain dump, tasks and time blocks; weekly pages and reviews; projects; routines; the Every day checklist) across its whole history. Use it whenever the user asks what is on their day or week, what they planned or wrote on a past day, to add, check off or move a task, to block out time, to plan a day or week, to update a project, or mentions Desk or "my planner".
---

# Desk

Desk is the user's personal planner on Mac and iPhone. You reach it through the `desk` MCP
server (tools named `desk_…`). The server reads the folder Desk syncs its devices through
and joins it as one more device, called "Desk AI" in Desk's settings. What you change shows
up in the apps within seconds, and what the user changes there is what you read next.

If the `desk_…` tools are not available, the same tools run from a shell:

```bash
desk-mcp call desk_overview
```

```bash
desk-mcp call desk_add_task '{"text": "Call the bank", "date": "tomorrow"}'
```

`desk-mcp tools` lists them. If neither works, the tool is not installed: see "Setting it up".

## What is in the planner

- **A day** (`desk_get_days`): top priorities, a brain dump (free text), tasks, the Every day
  checklist and time blocks. Blocks come from one-off blocks and from weekly routines.
- **A week** (`desk_get_week`): up to three intentions, a brain dump, tasks and the weekly
  review (what went well, what didn't, energy from 1 to 5, what next week is for).
- **Projects** (`desk_list_projects`, `desk_get_project`): a title, notes and tasks, in folders.
- **Routines** (`desk_list_routines`): blocks that repeat on chosen weekdays.
- **History**: every past day and week is kept. `desk_list_days` is the index of days with
  notes, `desk_search` finds text anywhere, `desk_open_tasks` lists everything unfinished.

Not in the planner: calendar events, mail and meeting transcripts. Say so if asked; do not guess.

## How to work

1. Call `desk_overview` first. It gives today's date, the time zone, what day the week
   starts on, and the projects and Every day items with their ids.
2. Read before you write. Ids for tasks, blocks, projects and Every day items come from the
   read tools; never make one up.
3. Dates are `yyyy-mm-dd` (or `today`, `tomorrow`, `yesterday`); times are 24-hour, `14:30`.
4. After an edit, tell the user in a line what changed. Every edit returns an `edit_id`.

## Rules for editing

- **Add, don't replace.** `priorities`, `intentions`, `brain_dump` and `notes` replace the
  whole text. To add a note use `add_to_brain_dump` or `add_to_notes`. Replace only when the
  user asked for a rewrite, and read the current text first so nothing they wrote is lost.
- **Ask before deleting** a task, block, project, folder or Every day item, unless the user
  just told you to delete that exact thing. Finishing a task is `desk_update_task` with
  `done: true`, not a deletion.
- **Routines need a scope.** A block whose id starts with `rule:` belongs to a routine.
  `scope: "this"` changes or skips that one day; `"all"` changes the routine on every day,
  past ones included; `"this_and_following"` (delete only) ends it from that day on. If the
  user did not say which, ask.
- **Don't stack blocks.** Before adding a block, look at the day's blocks and pick a free
  slot, or tell the user what it would overlap.
- **Undo is there.** `desk_edit_log` lists your edits; `desk_undo_edit` takes one back. Offer
  it when the user is unhappy with a change. Edits made in the apps are not in that log.
- If a result has a `warning` (a device's file still downloading from iCloud), pass it on:
  what you read may be a little behind.

## Common requests

- "What's on today?" → `desk_get_days` with no arguments.
- "What did I get done last week?" → `desk_get_days` for the seven days, plus `desk_get_week`.
- "When did I last work on X?" → `desk_search`.
- "Plan my day" → read the day, the week's intentions and `desk_open_tasks`; propose
  priorities and blocks; write them only once the user agrees.
- "Add X to my list" → `desk_add_task` (today unless they named a day, a week or a project).
- "Move my 2 pm to 4" → find the block in `desk_get_days`, then `desk_update_block` with `start`
  (the length is kept).

## Setting it up

Once, on a Mac where Desk has "Sync my devices" turned on:

```bash
scripts/desk-mcp.sh install
```

```bash
desk-mcp setup "<the folder chosen in Desk under Settings → Sharing → Sync my devices>"
```

Then give your AI client the command `desk-mcp` as a local (stdio) MCP server. Add
`--read-only` after it for a connection that can look but not change anything. The first
time, macOS may ask to let that app open files in iCloud Drive.
