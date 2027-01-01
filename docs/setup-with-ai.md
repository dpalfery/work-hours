---
id: setup-with-ai
title: Let an AI assistant write your setup file
doc-type: onboarding
status: draft
component: HoursCore
source-root: Sources/HoursCore
owner: 'dave'
last-reviewed: 2026-12-31
---

# Let an AI assistant write your setup file

You can ask an AI coding assistant to look at folder and file names on your Mac and write the
setup file for you. Work Hours never lets the assistant change the app or its database. You import
the file yourself after seeing what it will change.

## What to paste

Attach or paste the skill in [`docs/skills/work-hours-setup/SKILL.md`](skills/work-hours-setup/SKILL.md)
into your assistant, then say:

> Follow the work-hours-setup skill in this repository. Help me write my Work Hours setup file.

The skill tells the assistant to:

1. say what it is about to look at, and warn you that anything it reads may be sent to your
   assistant's provider;
2. look only at folder and file names first, and ask you before opening any note (it opens a note
   only to learn the layout);
3. run `hoursctl setup scan` and ask short questions, one topic at a time: your clients or
   projects, the words that identify them, time codes, rules such as daily caps, private things to
   leave out, your notes and calls, and your working hours;
4. write the file outside any git repository, readable only by you (`chmod 600`);
5. run `hoursctl setup check <file>` and `hoursctl setup try <file> 7`, explain the result in plain
   words, and fix and repeat until you agree;
6. tell you to import it in Work Hours.

## What it will ask about

- Which clients or projects you work on, and the plain words that identify them.
- Which time codes to book them to, and any daily caps or rules.
- Private things to leave out. "Private" is just an ordinary project with your own words.
- Where your calls, journals, agendas and documents are, if you want Work Hours to read them.
- Your working hours and code folders.

## How to import the result

1. Open Work Hours and choose **Settings > General**.
2. Click **Import setup…** and choose the file the assistant wrote.
3. Work Hours lists how many projects, codes and rules will be added and changed, and any problems
   or warnings. Nothing is saved while there is a problem.
4. If it looks right, confirm the import. New items are added and matching ones are replaced;
   nothing is deleted.
5. To check it before importing, run `hoursctl setup check <file>` in a shell. Your working hours
   are stored so both Macs use the same ones.

The assistant never edits the app's database, never grants permissions, never uploads the file,
and never puts client names in a repository.
