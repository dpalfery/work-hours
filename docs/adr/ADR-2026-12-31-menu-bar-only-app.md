---
id: adr/2026-12-31-menu-bar-only-app
title: "ADR-2026-12-31: Menu-bar-only app"
doc-type: adr
status: current
owner: 'dave'
last-reviewed: 2026-12-31
code-refs:
  - WorkHoursApp
api-endpoints: []
decided-by: []
supersedes: []
---
# ADR-2026-12-31: Menu-bar-only app

**Status:** Accepted
**Date:** 2026-12-31

## Context

Work Hours runs continuously, recalculating hours in the background. It
is not a document app: there is no file the user opens, and the app must
stay alive while its windows are closed so scheduled runs and sync keep
happening.

## Decision

The `@main` `App` struct defines a `MenuBarExtra` scene, a `Settings`
scene, and named single-instance `Window` scenes (setup, review, error).
It defines no `WindowGroup`. `LSUIElement` is `true`, so the app runs
strictly in the menu bar, without a Dock icon or `Cmd+Tab` entry.

## Alternatives considered

- **`WindowGroup` as the primary window.** A `WindowGroup` closes the
  app's last window and risks the app quitting with it, stopping scheduled
  runs. Rejected.
- **A regular windowed app with a menu bar extra.** A Dock icon and a
  main window imply document-app behaviour the app does not have.
  Rejected.

## Consequences

All interaction starts from the menu bar; windows are opened by id
(`openWindow(id:)`) and `openSettings()`. New top-level surfaces are
named `Window` scenes, never a `WindowGroup`. Full Disk Access and other
permissions must be requestable from the menu bar or a window, since
there is no main window to host them.
