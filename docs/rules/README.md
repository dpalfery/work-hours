---
id: rules/index
title: Rules
doc-type: index
status: draft
owner: 'unassigned'
last-reviewed: 2026-12-31
---

# Rules

Repository-wide rules that govern how the system is built, independent of any one
technology. Every agent reads them on every task, so a rule applies to every task and
breaking it is never acceptable; anything else, including how one language is
written, belongs in a coding standard (see the documentation ontology's "Rules and
standards"). Keep each rule short.

Add one document per rule and list it here.

| Rule | Applies to |
|---|---|
| [Never touch real user data](never-touch-real-user-data.md) | Tests, fixtures, manual checks |
| [Privacy and read-only readers](privacy-and-read-only-readers.md) | Readers, evidence, sync, warnings, logs |
| [One bad record must not lose the rest](one-bad-record-must-not-lose-the-rest.md) | Readers and parsers |
| [No new dependencies; Vendor is upstream](no-new-dependencies-vendor-is-upstream.md) | Every change |
