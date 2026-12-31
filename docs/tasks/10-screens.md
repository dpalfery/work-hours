---
id: tasks/10-screens
title: "Task 10: review, codes, rules, projects, settings, export"
doc-type: plan
status: superseded
component: WorkHoursApp
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 10: review, codes, rules, projects, settings, export

Folders: `Sources/WorkHoursApp/Screens`, plus logic and tests in `Sources/HoursApp/Screens` and `Tests/HoursAppTests`. Build on `AppModel` from task 9.

Plain, native macOS: standard controls, system fonts and colours, light and dark, keyboard and VoiceOver labels. Short words. Hours to one decimal; exact times on hover.

`AppModel` keeps the last 35 days in `results`. For older days in the review list or the export, add a function that calculates any range from the store off the main thread; do not widen the window.

**Review** (window `review`): a list of days with total and state (Needs review, Ready, Confirmed). For the chosen day:
- Totals per code at the top, with how much is high, medium and low confidence.
- A timeline of allocations: time, code, project, confidence, why ("Paper-boat daytime", "Default for ORCH", "Corrected by you").
- Selecting one shows its evidence, with `localDetail` where this Mac has it, and "Seen on <other Mac>" where it does not.
- Change the code of a piece or split it at a time; mark it "Not work"; add time the app missed; undo. Each is a `Correction`.
- After correcting, offer "Always do this for <project>", which opens a new rule, filled in.
- Confirm day, and Reopen.

Adding time the app missed needs time outside any block. `Engine.allocate` clips corrections to blocks today: extend it so a correction with a code also covers empty time, giving an allocation with no project, high confidence and "Added by you". Keep the no-overlap rule and add tests. This is the only change allowed in `Sources/HoursEngine`.

**Settings** (window `settings`), in tabs:
- **Codes**: table with code, name, description, projects and active. Add, edit, remove, reorder. Removing a code used by a rule names the rules and asks first; prefer turning it inactive.
- **Rules**: ordered list, each shown as its `RuleDescriber` sentence with a switch; drag to reorder; edit in a form that covers every field. "Describe a rule" takes a sentence and uses `RuleDrafter`: show the draft in the form with its assumptions and problems. Save stays off while there are problems, until the user edits the form and `RuleValidator` is content. Before saving, show the effect on the last 14 unconfirmed days from `preview`. Give `RuleVocabulary` the active codes, and the saved projects plus every project name seen in the last 35 days that does not start with `repo:` (call folders such as "Private" are projects too). If `AppleRuleModel.isAvailable` is false, hide the text box and explain in one line.
- **Projects**: name and patterns, a box to test a path or title, and a warning for a pattern that is not valid. List `repo:` projects seen lately with "Add to project" and "Not work".
- **Sync**: server address, token (stored through `TokenStore`, never shown again), Test, last sync, status.
- **General**: daily run time, start at login, sources with their last result, Full Disk Access state.

Time at a Mac that nothing explains only asks for review on weekdays from 8:00 to 18:00 (`Defaults.workday`); the rest is "Not counted" with "Outside working hours". Hide those pieces in Review behind a "Show time not counted" switch, off at first.

**Export**: a chosen week or month as CSV and "Copy as table". Rows are day and code; hours rounded to a quarter hour so that each day's rounded total matches its true total as closely as possible (largest remainder). Only assigned time. Warn if some days are not confirmed. Start text fields that begin with `=`, `+`, `-` or `@` with an apostrophe, so a spreadsheet does not run them.

Tests cover the logic: rounding, CSV text, correction and split maths, what blocks a rule from saving, deleting a code in use, and rule reordering.
