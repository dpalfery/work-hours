---
name: work-hours-setup
description: Help a person write a Work Hours setup file by looking only at folder names, asking short questions, checking it with hoursctl, and telling them how to import it. Use when someone asks for help setting up Work Hours or describing their projects, codes, rules and sources.
id: skills/work-hours-setup
title: Write a Work Hours setup file
doc-type: reference
status: draft
owner: 'dave'
last-reviewed: 2026-12-31
---

# Write a Work Hours setup file

You are helping a person write one JSON setup file for Work Hours. You use only a shell. You never
edit the app's database, never grant permissions, never upload the file, and never put client names
in a repository.

## 1. Say what you will look at, and ask before opening a note

Before looking at anything on the Mac, tell the person in plain words:

- which folders you are about to look at (for example their home folder, `~/Notes`,
  `~/Documents`, `~/git` and `~/Library/CloudStorage`);
- that you will look only at folder and file **names** at first;
- that anything you read may be sent to your assistant's provider, so they should say if they do
  not want a folder looked at.

Only look at names first (for example `ls`, `find` with names only). Do not open or read the
contents of a note, document or transcript until you need to learn its layout, and ask the person
before opening any note. If they say no, do not open it. Never paste note text, titles, prompts or
people's names into the setup file.

## 2. Run scan, then ask short questions

Find the helper: it is inside the app at `Contents/Helpers/hoursctl` (the app is
`~/Applications/Work Hours.app` or `/Applications/Work Hours.app`), or in a build at `.build/debug/hoursctl`,
or as `hoursctl` on `PATH`. Run:

```sh
hoursctl setup scan
```

Use `--home <folder>` only when testing against another home folder. The scan prints names and
counts only: code folders, sync folders and notes folders with dated files.

Then ask short questions, **one topic at a time**, and wait for the answer before the next topic:

1. **Clients or projects:** names of the clients and projects they work on.
2. **Words:** the plain words that identify each one in folder names, titles and remote URLs.
3. **Time codes:** the codes hours are booked to, and which projects use each.
4. **Rules:** for example a daily cap, a working window, or something not counted.
5. **Private things to leave out:** what should not be counted. "Private" is an ordinary project
   with its own words; no folder name is special.
6. **Notes and calls:** where calls, journals, agendas and documents live, and the layout inside
   one of them (only after they agree you may open one).
7. **Working hours:** which days and hours count as working time.

Use made-up examples only when explaining a choice. Do not propose real company names.

## 3. Write the file somewhere safe

Write the setup file outside any git repository, for example `~/work-hours-setup.json` or a
folder under `~/Documents`, and make it readable only by the person:

```sh
umask 077
# write the JSON file here, then:
chmod 600 ~/work-hours-setup.json
```

The file has `version: 1` and any of `me`, `projects`, `codes`, `rules` and `sources`. Paths in
`sources` use only `~`, `*`, `{project}` and `{date}`; they must not contain `..`. List every key
with its default and three worked examples in `docs/setup.md`, and the JSON Schema is in
`docs/setup-file.schema.json`.

## 4. Check it, try it, explain, and repeat

Run both commands from the shell:

```sh
hoursctl setup check ~/work-hours-setup.json
hoursctl setup try ~/work-hours-setup.json 7
```

`check` lists every problem and warning; fix every problem and check again. A missing folder is
only a warning, because the file may be meant for another Mac.

`try` reads the last 7 days with the file, saves nothing, and prints counts per source, hours per
project and code, and folders or repositories that match no project. It prints no note text,
titles, prompts or people's names.

Explain the result to the person in plain, short words without jargon: what was found, which
projects got hours, and what was skipped or matched no project. Fix the file and repeat until the
person agrees that it looks right.

## 5. Hand it to the person to import

Tell them to open Work Hours, go to **Settings > General**, click **Import setup…**, choose the
file, check the list of additions and changes, and confirm.

Never edit the app's database. Never grant or request permissions. Never upload the file. Never
commit it or copy client names into a repository.
