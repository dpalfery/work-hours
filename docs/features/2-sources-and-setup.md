---
id: features/2-sources-and-setup
title: 2. Sources and setup
doc-type: requirements
status: draft
component: HoursApp
owner: 'dave'
last-reviewed: 2026-12-31
---

# 2. Sources and setup

**Status:** Done, not installed yet. **Brief:** [task 14](../tasks/14-sources.md)

**Why:** the app assumes one person's folders and note layout. Anyone should be able to describe their own, or have an AI assistant do it.

**Decided**
- Notes, calls, journals, agendas, documents, code folders and working hours move into a `sources` part of the setup file.
- Paths are plain, with only `~`, `*`, `{project}` and `{date}`.
- Settings and the setup window get a Sources screen with a Test button that saves nothing.
- A guide, a JSON Schema and a skill in `docs` let an AI coding assistant write the file. The user imports it; the assistant never changes the app.
- The assistant says what it will look at, and asks before it opens a note.

**Done when:** the old layout written as configuration gives the same hours, and the app works with no notes at all.
