---
id: features/1-clients-and-codes
title: 1. Clients and codes as configuration
doc-type: requirements
status: draft
component: HoursApp
owner: 'dave'
last-reviewed: 2026-12-31
---

# 1. Clients and codes as configuration

**Status:** Done, not installed yet. **Brief:** [task 13](../tasks/13-configuration.md)

**Why:** adding a client must never need a new build, and no real name belongs in the code.

**Decided**
- The app starts with no projects, codes, rules or names. They come from Settings, sync or a setup file.
- "Add client or project" takes a name, plain words to look for and the code to book to.
- One JSON setup file can be exported and imported. Import adds and replaces, never deletes, and saves nothing if anything in it is wrong.
- Renaming a project or code moves the rules, corrections and codes that use it. Confirmed days keep what was confirmed.
- Code, tests and docs use made-up names.

**Done when:** a real setup file gives the same hours as the old built-in lists, and a new client books hours without a restart.
