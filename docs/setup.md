---
id: setup
title: Setting up Work Hours by hand
doc-type: onboarding
status: draft
component: HoursCore
source-root: Sources/HoursCore
owner: 'dave'
last-reviewed: 2026-12-31
---

# Setting up Work Hours by hand

Work Hours keeps its setup in one JSON file. You can write it in a text editor, import it in
Settings > General under "Import setup…", or export your current setup and edit that.

This page lists every key, its default, three worked examples, and how to fix common problems.
The file format is also described in [setup-file.schema.json](setup-file.schema.json).

## Top level

| Key | Default | Meaning |
|---|---|---|
| `version` | required, `1` | The file format version. A newer version is refused. |
| `me` | leave unchanged | Names or email parts that identify you in git and Office files. Matching ignores case. |
| `projects` | leave unchanged | Projects and the words or patterns that recognise them. |
| `codes` | leave unchanged | Time codes hours can be booked to. |
| `rules` | leave unchanged | Rules that send projects to codes, with optional daily caps and windows. |
| `sources` | leave unchanged | Where notes, calls, documents and working hours come from. See below. |

A missing list means "leave it as it is". Import adds new items and replaces items with the same
name, code or rule ID. It never deletes. Unknown keys are ignored.

### Projects

| Key | Default | Meaning |
|---|---|---|
| `name` | required | The project name. It is also the key used by codes and rules. |
| `patterns` | required | Case-insensitive regular expressions. A plain word is stored as an escaped pattern that ignores case, lets a space match `-`, `_` or nothing, and does not match inside a longer word. |

### Codes

| Key | Default | Meaning |
|---|---|---|
| `code` | required | The short code shown in reports and exports. |
| `name` | required | The full name of the code. |
| `details` | `""` | What belongs on this code, in your words. |
| `projects` | `[]` | Projects booked here when no rule says otherwise. |
| `active` | `true` | Whether this code can be booked. |

### Rules

| Key | Default | Meaning |
|---|---|---|
| `id` | required | A UUID for the rule. |
| `name` | required | The rule name shown in review. |
| `enabled` | `true` | Whether the rule runs. |
| `action` | `assign` | `assign` books to the steps; `exclude` marks the time as not counted. |
| `match.projects` | required | The projects this rule applies to. |
| `when.days` | all days | Days of the week: `mon` to `sun`. |
| `when.from` | all day | 24-hour `HH:MM`, inclusive. |
| `when.to` | all day | 24-hour `HH:MM`, exclusive. |
| `assign` | `[]` | Steps filled earliest first. Each step has `code` and an optional `maxHoursPerDay`. |
| `leftover` | `review` | What happens to time after every step is full: `review`, `ignore` or `nextRule`. |
| `outsideWindow` | `nextRule` | What happens outside `when`: `review`, `ignore` or `nextRule`. |
| `sourceText` | none | The sentence a rule was drafted from, if any. |

### Sources

| Key | Default | Meaning |
|---|---|---|
| `off` | `[]` | Reader names turned off. Turning one off removes its evidence. Confirmed days keep their hours; a day you reopen is worked out again without it. |
| `codeFolders` | `["~/git", "~/git/personal", "~/Code"]` | Folders whose immediate subfolders are repositories. A folder there that matches no project word becomes `repo:<folder>`. |
| `workday` | weekdays 08:00 to 18:00 | Working hours. Time at a Mac that nothing else explains asks for review only inside these hours. Synced between Macs. |
| `transcripts` | `[]` | Folders of call transcripts. |
| `timelines` | `[]` | Daily notes with a timed section: journals or agendas. |
| `documents` | `[]` | Folders of documents to watch for edits. |

Paths use `~` for your home folder, `*` for any characters within one folder or file name, and
`{project}` or `{date}` for part of one name. `{date}` is `yyyy-mm-dd`. There is no other pattern
language. A path may not contain `..`, and symbolic links are never followed. A path that starts with `/`
can point outside your home folder, for example to another drive.

`{project}` is looked up with your project words first; if nothing matches, the folder name itself
is the project. "Private" is not special: if you want a project called `Private`, add it like any
other project with words that match your private folder.

A date comes from `{date}` in the path, or else from `dateField` in the file's front matter. Files
that are only in the cloud are never downloaded; they are skipped with a warning.

Several entries of one kind are allowed, and each reports its own status under its name. The same
file matched twice counts once. A folder that does not exist is a warning, not a problem, because
the file may be meant for another Mac.

#### Transcripts

| Key | Default | Meaning |
|---|---|---|
| `name` | required | Name shown in Settings and in status lines. |
| `path` | required | Pattern ending in the transcript files, such as `~/Notes/{project}/calls/*.md`. |
| `dateField` | `date` | Front-matter field holding the date, when the path has no `{date}`. |
| `titleField` | `title` | Front-matter field used as the short local hint in review. |
| `idField` | `granola_id` | Front-matter field used as the stable ID when present. |

Lines like `Name (14:05):` or `Name (14:05:30):` are timed; a gap of 6 minutes splits a call, and a
stretch after a gap of 10 minutes or more is marked as a possible recording tail. Two transcripts
in one folder that cover the same minutes count once.

#### Timelines

| Key | Default | Meaning |
|---|---|---|
| `name` | required | Name shown in Settings and in status lines. |
| `path` | required | Pattern for the daily files, such as `~/Notes/Journal/{date}.md`. |
| `heading` | required | Heading of the timed section. `*` matches any part of the heading, for example `*meetings`. |
| `counts` | `attended` | `attended` reads time you spent; `planned` reads meetings not proof of attendance. |
| `projectFields` | `["Project", "Topic"]` | Fields whose values are searched for project words. |
| `meetingWords` | meeting, stand up, standup, stand-up, session, discussion, sync, call, review | Words that make an attended entry a meeting. |
| `noteWords` | focus, chat, conversation, email, e-mail | Words that make an attended entry a note. |
| `skipWords` | `[]` | Lines containing any of these words are skipped, ignoring case. |
| `dateField` | `date` | Front-matter date field when the path has no `{date}`. |

Attended entries start with a bullet such as `- **10:00–10:30 — Title**` and may carry fields on
later lines like `**Project:** LARK`. Planned entries are lines in the section with a time range.

#### Documents

| Key | Default | Meaning |
|---|---|---|
| `name` | required | Name shown in Settings and in status lines. |
| `path` | required | Folder pattern, such as `~/Documents` or `~/Library/CloudStorage/OneDrive*`. |
| `types` | docx, xlsx, xlsm, pptx, md, html, pdf, vsdx, drawio | File extensions to read. |
| `skipFolders` | node_modules, .git, .obsidian, .smart-env, tools, recordings | Folder names skipped anywhere below `path`. |
| `sharedFolders` | `[]` | Folder names whose non-Office files count as shared instead of your edit. |

Office files are opened only to read their author; a file that is only in the cloud counts as
shared and is never downloaded.

## Worked examples

### 1. Code only

Use this when you work only in git repositories and AI tools and have no notes to read.

```json
{
  "version": 1,
  "me": ["rivera"],
  "projects": [
    { "name": "Paper-boat", "patterns": ["paper-?boat", "pb-worktrees"] },
    { "name": "Northwind", "patterns": ["northwind"] }
  ],
  "codes": [
    { "code": "ORCH", "name": "Orchard Health", "details": "Client work", "projects": ["Paper-boat"], "active": true },
    { "code": "PRESALES", "name": "Business development", "details": "Proposals and calls", "projects": ["Northwind"], "active": true }
  ],
  "rules": [
    {
      "id": "6b1f0b1e-0000-4000-8000-000000000001",
      "name": "Paper-boat daytime",
      "enabled": true,
      "action": "assign",
      "match": { "projects": ["Paper-boat"] },
      "when": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "08:00", "to": "18:00" },
      "assign": [{ "code": "ORCH", "maxHoursPerDay": 2 }, { "code": "PRESALES" }],
      "leftover": "review",
      "outsideWindow": "ignore"
    }
  ],
  "sources": {
    "codeFolders": ["~/git", "~/Code"],
    "workday": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "08:00", "to": "18:00" }
  }
}
```

### 2. Obsidian notes

Use this when your notes live in an Obsidian vault of your own rather than in OneDrive.

```json
{
  "version": 1,
  "me": ["rivera"],
  "projects": [
    { "name": "Bluebird", "patterns": ["bluebird"] },
    { "name": "Harbor Company", "patterns": ["harbor company", "harbor"] }
  ],
  "codes": [
    { "code": "BLUE", "name": "Bluebird", "details": "Client work", "projects": ["Bluebird"], "active": true },
    { "code": "HARBOR", "name": "Harbor Company", "details": "Client work", "projects": ["Harbor Company"], "active": true }
  ],
  "rules": [],
  "sources": {
    "codeFolders": ["~/git"],
    "workday": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "09:00", "to": "17:00" },
    "transcripts": [
      {
        "name": "Calls",
        "path": "~/Obsidian/Hours/{project}/calls/*.md",
        "dateField": "date",
        "titleField": "title",
        "idField": "call_id"
      }
    ],
    "timelines": [
      {
        "name": "Journal",
        "path": "~/Obsidian/Hours/Journal/{date}.md",
        "heading": "Timeline of the Day",
        "counts": "attended",
        "projectFields": ["Project", "Topic"],
        "meetingWords": ["meeting", "call"],
        "noteWords": ["email"],
        "skipWords": []
      }
    ],
    "documents": [
      {
        "name": "Documents",
        "path": "~/Documents",
        "types": ["docx", "pptx", "md"],
        "skipFolders": ["archive"],
        "sharedFolders": ["Shortcuts"]
      }
    ]
  }
}
```

### 3. A consultant with several clients

Use this when calls, journals, an agenda and client documents are in synced folders and some
clients are billed under different codes.

```json
{
  "version": 1,
  "me": ["rivera"],
  "projects": [
    { "name": "LARK", "patterns": ["lark insurance"] },
    { "name": "ORCH", "patterns": ["orchard health"] },
    { "name": "ELM", "patterns": ["elm airport"] },
    { "name": "Private", "patterns": ["1-personal"] }
  ],
  "codes": [
    { "code": "LARK", "name": "Lark Insurance", "details": "Client work", "projects": ["LARK"], "active": true },
    { "code": "ORCH", "name": "Orchard Health", "details": "Client work", "projects": ["ORCH"], "active": true },
    { "code": "ELM", "name": "Elm Airport", "details": "Client work", "projects": ["ELM"], "active": true },
    { "code": "PRESALES", "name": "Business development", "details": "Proposals and calls", "projects": [], "active": true }
  ],
  "rules": [
    {
      "id": "6b1f0b1e-0000-4000-8000-000000000002",
      "name": "Orch mornings only",
      "enabled": true,
      "action": "assign",
      "match": { "projects": ["ORCH"] },
      "when": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "08:00", "to": "12:00" },
      "assign": [{ "code": "ORCH", "maxHoursPerDay": 3 }, { "code": "PRESALES" }],
      "leftover": "review",
      "outsideWindow": "review"
    }
  ],
  "sources": {
    "off": ["Copilot"],
    "codeFolders": ["~/git", "~/git/personal", "~/Code"],
    "workday": { "days": ["mon", "tue", "wed", "thu", "fri"], "from": "08:00", "to": "18:00" },
    "transcripts": [
      {
        "name": "Calls",
        "path": "~/Library/CloudStorage/OneDrive-Contoso/Notes/{project}/calls/transcripts/*.md",
        "dateField": "date",
        "titleField": "title",
        "idField": "granola_id"
      }
    ],
    "timelines": [
      {
        "name": "Journal",
        "path": "~/Library/CloudStorage/OneDrive-Contoso/Notes/1-Personal/Journal/{date}-journal.md",
        "heading": "Timeline of the Day",
        "counts": "attended",
        "projectFields": ["Project", "Topic", "Source"],
        "meetingWords": ["meeting", "stand up", "call", "review"],
        "noteWords": ["focus", "email"],
        "skipWords": []
      },
      {
        "name": "Agenda",
        "path": "~/Library/CloudStorage/OneDrive-Contoso/Notes/1-Personal/Morning-brief/Daily Brief*{date}.md",
        "heading": "*meetings",
        "counts": "planned",
        "projectFields": ["Prep"],
        "skipWords": ["cancel"]
      }
    ],
    "documents": [
      {
        "name": "Documents",
        "path": "~/Library/CloudStorage/OneDrive*",
        "types": ["docx", "xlsx", "xlsm", "pptx", "md", "html", "pdf", "vsdx", "drawio"],
        "skipFolders": ["node_modules", ".git", ".obsidian", ".smart-env", "tools", "recordings", "1-personal", "calls"],
        "sharedFolders": ["Shortcuts"]
      }
    ]
  }
}
```

## Problems and fixes

Problems stop an import; warnings do not. In Settings they are listed in plain English when you
import, and `hoursctl setup check <file>` lists them before you touch the app.

| Problem | Fix |
|---|---|
| "Unknown reader turned off: X" | Use the exact reader name shown in Settings > Sources, or remove it from `off`. |
| "A path must start with ~ or /." or "A path cannot contain .." | Write `~/Notes/...`. Do not use `..`; choose the real folder instead. |
| "A path only understands {project} and {date}." | Use only `*`, `{project}` and `{date}`. Regular expressions are not part of paths. |
| "Transcript source X has no path." or "Timeline source X has no path." | Add a `path` such as `~/Notes/{project}/calls/*.md`. |
| "Timeline source X has an empty heading." | Put the exact heading or a `*` pattern such as `*meetings` in `heading`. |
| "Bad working hours from time: 25:00" | Use a 24-hour time such as `08:00`, with hours 00 to 23 and minutes 00 to 59. |
| "Working hours from time must be before to time." | Make `from` earlier than `to`. |
| "X is the name of a built-in source." | Give your source another name. |
| "The folder for X is a link to another folder." (warning) | Use the real folder, often under `~/Library/CloudStorage`. |
| "Duplicate project name", "Duplicate code" or "Duplicate rule ID" | Rename one, or remove the duplicate. |
| "Unknown code: X" or "Unknown project: X" in a rule | Add the code or project to the file, or fix the spelling in the rule. |
| "The folder for X does not exist on this Mac." (warning) | Check the spelling, or ignore it if the file is meant for another Mac. |
| Nothing appears from a notes source on this Mac | Run `hoursctl setup try <file> 7` against the file. It shows counts per source, hours per project and code, and folders that match no project, without showing note text. |

To check a file from a shell, use:

```sh
hoursctl --home ~ setup check my-setup.json
```

`--home` points Work Hours at another home folder, which is useful for testing. For a real run
leave it out.
