---
id: tasks/13-configuration
title: "Task 13: everything personal becomes configuration"
doc-type: plan
status: superseded
component: HoursCore
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 13: everything personal becomes configuration

Adding a client must never need a new build. The app ships with no projects, codes, rules, names or company
names in it. Everything comes from Settings, sync or a setup file.

This task may edit any module except `Vendor`. Rules 3 to 9 in `README.md` still apply.

## 1. Setup file

One JSON file holds the whole setup:

```json
{
  "version": 1,
  "me": ["rivera"],
  "projects": [{ "name": "LARK", "patterns": ["lark insurance"] }],
  "codes": [{ "code": "LARK", "name": "Lark Insurance", "details": "Client work", "projects": ["LARK"], "active": true }],
  "rules": []
}
```

- `projects`, `codes` and `rules` use the existing `ProjectDefinition`, `TimeCode` and `Rule` coding.
- `me`: plain names or email parts that identify the user in git and Office files. Matching ignores case.
- `SetupFile` in `HoursCore`, with `decode` and `encode` (pretty, sorted keys, slashes not escaped). Missing lists mean
  "leave as it is". An unknown newer `version` is refused.
- Before anything is saved, check it all and list every problem in plain English: duplicate project names, codes or
  rule IDs, blank names, patterns that do not compile, and everything `RuleValidator` finds.
  Any problem means nothing is saved.
- Import adds new items and replaces items with the same name, code or rule ID. It never deletes. New items go to the
  end, except new rules, which keep their order from the file and go before existing ones. Store all three lists in one
  transaction in `HoursStore`, marked as pending so they sync. Importing the same file twice changes nothing.
- Export writes the current setup. Export then import into an empty store gives the same setup.

## 2. Nothing built in

- `ProjectDefinition.defaults`, `default-projects.json`, `Defaults.codes` and `Defaults.rules` go away. `Defaults.workday`
  stays. A new store starts empty. Existing stores are left alone: nothing already stored is deleted or changed.
- `ProjectMatcher` and `ReaderContext` lose their personal default values. An empty `me` list matches nobody; the git and file readers then
  return no evidence that depends on it, with one warning: "Add your name in Settings so your commits count".
- `me` is kept per Mac in `UserDefaults` through `AppModel`. When `me` was never set, suggest
  the values of `git config --global user.name` and `user.email`; do not save them without the user.
- `ReaderContext.oneDrives` returns every folder in `Library/CloudStorage` whose name starts with `OneDrive`.
  Task 14 makes OneDrive folder choice configurable.
- `SessionSupport`'s path expression must accept any `OneDrive-<name>/` and `OneDrive - <name>/` folder.
- `hoursctl` takes `--config <setup file>` and says so when it is missing.
- Delete `prototype/`. Update any document that mentions it.

## 3. Screens

- **Projects**: "Add client or project" asks for a name, "Words to look for" (plain text, one per line, starting with the name) and
  "Book to" (an existing code, a new code with its name, or "Decide in review"). One Save stores the project and
  the code together. Regular expressions stay possible under "Advanced patterns".
  A plain word becomes an escaped pattern that ignores case, lets a space also match `-`, `_` or nothing, and does not match
  inside a longer word: "elm" must not match "helmet", but must match "elm_api" and "/ELM/". The screen shows such a pattern as its word again.
- Renaming a project moves the rules and codes that name it in the same transaction, as renaming a code already does.
- After a save, the last 31 days are read and worked out again, as today. No restart.
- **General**: "Your name" (`me`), "Import setup…" and "Export setup…". Import first shows how many projects, codes and rules
  will be added and changed, then asks.
- **Setup window**: a step "Your projects and codes" with "Import setup file…" and "Start empty", and "Your name" filled with the suggestion.
  The window must not close by itself when Full Disk Access is on until this step is done. A store that already has codes counts as done, but `me` must still be confirmed.
- Empty Codes, Projects and Rules screens say in one line what to do first. Placeholders and previews use made-up names.
- Any logic goes in `HoursApp`, where tests can reach it.

## 4. Made-up names everywhere

Real client, prospect, employer, person and Mac names must be gone from code, comments, tests, previews, the on-device model's examples and docs.
The conductor gives you the list of replacements outside the repository. Do not put that list, or any real name from it, in a commit message, comment, test or document.
Tests that used the old defaults get the same shapes from one test fixture per test target, or a shared `TestSetup` helper; do not weaken or delete assertions.
`RuleChecker` must know nothing about a particular code. Generic words such as "pre-sales" and "business development" may stay as synonyms of each other.

## Tests

Setup file: round trip, partial file, newer version, each kind of problem, nothing saved on a problem, import twice, conflict with synced data. Empty store. Plain words to patterns and back.
New client with a new code books hours without a restart. Project rename. Empty `me`. Setup step logic.
