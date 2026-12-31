---
id: archive/index
title: Archive
doc-type: index
status: archived
owner: 'unassigned'
last-reviewed: 2026-12-31
documentation-impact: no-design-change
---

# Archive

Superseded and completed material. Nothing here is current guidance: the
archive is excluded from `kyber-weave docs validate` and `docs drift` by
default, and retrieval demotes it. A document moves here only when its work
is closed and anything durable in it has been promoted into the canonical
docs.

| Directory | Holds |
|---|---|
| [plans/](plans/README.md) | Closed plans, in the order they were written |

## Decisions

This index is not a plan and records no design decisions. The single row
below records only what this file is, as shown by its own body and its
creation in the onboarding commit.

| ID | Question | Answer / decision | Mitigating and supporting information | Status / approval provenance |
|---|---|---|---|---|
| A1 | What is this file? | A container index for closed work only: it lists `plans/` and holds no current guidance, design decisions, or implementation briefs. | Body above: "Superseded and completed material. Nothing here is current guidance"; the only entry in the table is `plans/`. Created in onboarding commit `72db99c` (2026-12-31) as part of the governed docs tree. | Recorded 2026-12-31 from the file and commit `72db99c`; no separate decision approval is recorded in this file or its history. |

## Design harvest

Documentation waiver: container index only — no design, behaviour, interface, or component to harvest. Its sole content is the `plans/` pointer, already recorded in the live documentation index.

## Closeout mapping

| ID | Destination |
|---|---|
| A1 | [Documentation index](../README.md) — lists `archive/` as "Closed plans and superseded material". documentation-impact: no-design-change; last-reviewed: 2026-12-31; status: archived |
