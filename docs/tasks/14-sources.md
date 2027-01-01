---
id: tasks/14-sources
title: "Task 14: folder and note conventions become configuration, with setup by hand or by an AI assistant"
doc-type: plan
status: superseded
component: HoursApp
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 14: folder and note conventions become configuration, with setup by hand or by an AI assistant

The app still assumes one person's folder names, note layout and habits. Move those into a `sources` section of the setup
file (task 13), give it a screen, and document it so that an AI coding assistant can write it. With no `sources` at all, the app must still
work from git, AI tools, app usage and the browser.

This task may edit any module except `Vendor`. Rules 3 to 9 in `README.md` apply. Made-up names only.

## 1. What is assumed today

| Where | Assumption |
|---|---|
| `ReaderContext.vault` | Notes are in `Notes` inside OneDrive and hold a `1-Personal` folder |
| `CallReader` | `<client>/calls/transcripts/*.md`; front matter `date`, `title`, `granola_id`; lines like `Name (14:05):` |
| `JournalReader` | `1-Personal/Journal/<date>-journal.md`; heading "Timeline of the Day"; bullets starting `- **`; fields Project, Topic, Source; meeting and note words |
| `BriefReader` | `1-Personal/Morning-brief/Daily Brief…<date>.md`; a heading ending "meetings"; "Prep:" field; skips "cancel" |
| `NotesSupport.clientProject` | `1-Personal` is private; any other top folder is a client |
| `FilesReader` | Only OneDrive; a fixed list of file types and skipped folders; "Shortcuts" means shared |
| `ProjectMatcher.project(forFolder:)`, `MentionCounter` | Code is under `/git/`, `/git/personal/` or `/Code/` |
| `Defaults.workday` | Unexplained time matters on weekdays 08:00 to 18:00 |

## 2. Format

```json
"sources": {
  "off": ["Copilot"],
  "codeFolders": ["~/git", "~/git/personal", "~/Code"],
  "workday": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "08:00", "to": "18:00" },
  "transcripts": [
    { "name": "Calls", "path": "~/Notes/{project}/calls/*.md", "dateField": "date", "titleField": "title", "idField": "call_id" }
  ],
  "timelines": [
    { "name": "Journal", "path": "~/Notes/Journal/{date}.md", "heading": "Timeline of the Day", "counts": "attended",
      "projectFields": ["Project", "Topic"], "meetingWords": ["meeting", "call"], "noteWords": ["email"], "skipWords": [] },
    { "name": "Agenda", "path": "~/Notes/Agenda/{date}.md", "heading": "*meetings", "counts": "planned",
      "projectFields": ["Prep"], "skipWords": ["cancel"] }
  ],
  "documents": [
    { "name": "Documents", "path": "~/Documents", "types": ["docx", "pptx", "md"], "skipFolders": ["archive"], "sharedFolders": ["Shortcuts"] }
  ]
}
```

- Paths: `~` is the home folder, `*` matches within one folder or file name, `{project}` and `{date}` (yyyy-mm-dd) each match
  part of one name. No other pattern language. A path may not leave the home folder through `..`. Symbolic links are not followed.
- `{project}` is looked up with the project words first; without a match the folder name is the project, as today.
- A date comes from `{date}` in the path, else from `dateField`.
- "Private" is an ordinary project whose words can match a folder. No folder name is special in the code.
- `counts` is `attended` or `planned`. Any list or field left out has a sensible general default, documented in one place.
- Several entries of one kind are allowed and each reports its own status under its name. The same file matched twice counts once.
- Evidence kinds and IDs stay exactly as they are for the same files, so that both Macs still agree.
- `off` turns readers off by name. Turning one off removes its evidence from days that are not confirmed.
- `workday` is part of the calculation, so both Macs must use the same one: store it so that it syncs like rules. The other source settings are per Mac.
- Validation joins the setup file's list of problems: unknown reader, bad path, missing `path`, bad time, empty heading.
  A folder that does not exist is a warning, not a problem, because the file may be meant for another Mac.
- Import replaces the `sources` parts present in the file and leaves the others.

## 3. Screen

Settings gets a "Sources" tab, and the setup window a matching step that can be skipped:
- built-in sources with a switch, and what each reads in one line;
- "Notes and folders": add, edit and remove transcripts, timelines and documents with a folder picker that writes the path, and
  plain labels for the other fields. Rarely used fields go under "Advanced";
- **Test**: reads the last 7 days with the unsaved entry and shows how many files matched, how many timed entries were found, which projects, and why files were
  skipped. It saves nothing;
- code folders and working hours.
Saving reads the last 31 days again. No restart.

## 4. Command line for people and assistants

`hoursctl` ships inside the app at `Contents/Helpers/hoursctl` and is signed with it.
- `hoursctl setup check <file>`: every problem and warning, exit 0 only without problems.
- `hoursctl setup try <file> [days]`: runs the readers with that file, saves nothing, prints counts per source, hours per project
  and code, and the folders or repositories that match no project. No titles, prompts or note text.
- `hoursctl setup scan`: finds likely sources (code folders, notes folders with dated files, sync folders) and prints names and counts only.
- `hoursctl setup export`: the running app's current setup, read-only.
There is no import command: the user imports in the app, after seeing what will change.

## 5. Documents

- `docs/setup.md`: setup by hand, every key with its default, three worked examples (code only; Obsidian notes; a consultant with several clients), and problems and fixes.
- `docs/setup-file.schema.json`: JSON Schema. A test checks that it and the decoder accept and refuse the same examples, and that every example in the documents decodes and has no problems.
- `docs/setup-with-ai.md`: one page for the user: what to paste into the assistant, what it will ask and read, and how to import the result.
- `docs/skills/work-hours-setup/SKILL.md`: a skill with `name` and `description` front matter that works in any assistant that reads SKILL.md, and without tools beyond a shell. It must:
  1. say what it is about to look at and that whatever it reads may be sent to the assistant's provider; look only at folder and file names first, and ask before opening any note, which it may only do to learn a layout;
  2. run `scan`, then ask short questions, one topic at a time: clients or projects, the words that identify them, time codes, rules such as daily caps, private things to leave out, notes and calls, working hours;
  3. write the file in a place that is not in a git repository, readable only by the user;
  4. run `check` and `try`, explain the result in plain words, fix and repeat until the user agrees;
  5. tell the user to import it in the app. It never edits the app's database, never grants permissions, never uploads the file and never puts client names in a repository.
- `README.md` links to all of these.

## Tests

Path patterns, including spaces, dots, several `*`, `..` and links. Each old assumption above written as configuration gives the same evidence, with the same IDs, as the old readers did
on the same fixture. No sources at all. Two transcript folders. A reader turned off. Workday synced. Validation messages. `setup` commands against a fixture home, including that no note text is printed.
