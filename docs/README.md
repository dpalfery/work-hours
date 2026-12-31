---
id: documentation-index
title: Documentation
doc-type: index
status: draft
owner: 'unassigned'
last-reviewed: 2026-12-31
---

# Documentation

The governed documentation corpus for this repository. Every document under
`docs/` conforms to [the documentation ontology](documentation-ontology.md) and is
checked by `kyber-weave docs validate` and `kyber-weave docs drift`.

| Directory | Holds |
|---|---|
| [standards/](standards/README.md) | Coding standards, one per technology |
| [features/](features/README.md) | Feature pages: what is being built and what is decided |
| [plans/](plans/README.md) | Sequenced implementation work |
| [specs/](specs/README.md) | Upfront specification work |
| [todo/](todo/README.md) | Work identified but not done now |
| [adr/](adr/README.md) | Architecture decision records |
| [rules/](rules/README.md) | Repository-wide rules |
| [reference/](reference/README.md) | Reference material |
| [tasks/](tasks/README.md) | Deprecated scaffolding briefs — archived in [archive/plans/](archive/plans/README.md) |
| [archive/](archive/README.md) | Closed plans and superseded material |
| [skills/](skills/work-hours-setup/SKILL.md) | Assistant skills shipped in the repo |

Top-level pages: [setup.md](setup.md) (setting up by hand),
[setup-with-ai.md](setup-with-ai.md) (having an assistant write the setup
file), [sync-api.md](sync-api.md) (the sync service contract),
[packaging-runbook.md](packaging-runbook.md) (building, signing,
notarizing, releasing and first-installing), and
[setup-file.schema.json](setup-file.schema.json) (the setup file schema).

[`catalog.md`](catalog.md) is the authoritative vocabulary for the `component` and
`owner` keys. Start there when adding a document for something new.
