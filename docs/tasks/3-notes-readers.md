---
id: tasks/3-notes-readers
title: "Task 3: calls, journals and briefs"
doc-type: plan
status: superseded
component: NotesReaders
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 3: calls, journals and briefs

Folder: `Sources/NotesReaders`, `Tests/NotesReadersTests`. All paths are under `context.vault`; throw `.notInstalled` if it is nil.

`CallReader`: `<client>/calls/transcripts/*.md`. Front matter has `date`, `title`, `granola_id`. Lines look like `**Name** (08:03): text`, with local clock times.
- The client folder decides the project (`Notes/<client>/` through the matcher, else the folder name; `1-Personal` is `Private`).
- Split wherever nobody speaks for 6 minutes or more, or the clock goes backwards. A stretch ends one minute after its last line.
- Everything after a gap of 10 minutes or more is `.callTail`: recordings get left running after meetings. A real case ran three hours past the call.
- Two transcripts of the same call can exist. IDs use the Granola ID and the stretch's start. When two files in one client folder cover the same minutes, keep the union once.
- Handle calls past midnight.

`JournalReader`: `1-Personal/Journal/YYYY-MM-DD-journal.md`, section `# Timeline of the Day`, entries like `- **~10:00–10:30 AM — Daily Stand Up**` with indented `**Project:**`, `**Topic:**`, `**Source:**` lines.
- Accept `8:00–8:50 AM`, `11:30 AM–1:30 PM`, `14:30–16:30`, a leading `~`, and any dash. Skip entries with no range or longer than 4 hours.
- Title decides the project, then the fields. Meetings are `.journalMeeting`; focus time, chats, email and the rest are `.journalNote`.

`BriefReader`: `1-Personal/Morning-brief/Daily Brief — YYYY-MM-DD.md`, the section whose heading ends in `Meetings`. The date in the file name is the day of the meetings. Skip cancelled ones. Kind `.plannedMeeting`.

These files are in OneDrive. If a file is not downloaded (`SF_DATALESS` flag), skip it with a warning rather than blocking. IDs leave out the machine, because both Macs see the same notes.

Tests: every rule above, with invented names and text.
