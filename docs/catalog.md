---
id: catalog
title: Component and owner catalog
doc-type: reference
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# Component and owner catalog

This table is the **authoritative vocabulary** for the `component` and `owner`
frontmatter keys. A document naming a component with no row here fails
`KW-DOC-SPEC-004`. The check exists so that components cannot be invented one
document at a time until nobody can say how many there are.

One row per genuine unit of the system. The Swift rows are the package targets
in `Package.swift`; the rest are the sync service, packaging scripts and the
documentation corpus itself.

| Component | Type | Source root | Overview | Detailed documentation | Owner | Last reviewed | Status |
|---|---|---|---|---|---|---|---|
| HoursCore | Library | `Sources/HoursCore` | Shared types and contracts: Evidence, Rule, DayKey, TimeCode, ReaderContext, SetupFile | — | dave | 2026-12-31 | current |
| GitReader | Library | `Sources/GitReader` | Commit and git-action evidence from local repositories | — | dave | 2026-12-31 | current |
| SessionReaders | Library | `Sources/SessionReaders` | Prompt and agent-activity evidence from AI tool session files | — | dave | 2026-12-31 | current |
| NotesReaders | Library | `Sources/NotesReaders` | Call, journal and brief evidence from the notes vault | — | dave | 2026-12-31 | current |
| FilesReader | Library | `Sources/FilesReader` | Document-change evidence from OneDrive folders | — | dave | 2026-12-31 | current |
| MacUsageReader | Library | `Sources/MacUsageReader` | App-focus and browser-visit evidence from Biome, knowledge and browser histories | — | dave | 2026-12-31 | current |
| HoursEngine | Library | `Sources/HoursEngine` | Pure calculation: work blocks, presence, allocation by rules and codes | — | dave | 2026-12-31 | current |
| RuleDrafting | Library | `Sources/RuleDrafting` | Turns a sentence into a draft Rule, checked by plain code | — | dave | 2026-12-31 | current |
| HoursStore | Library | `Sources/HoursStore` | Local SQLite store, sync records and pending changes | — | dave | 2026-12-31 | current |
| SyncClient | Library | `Sources/SyncClient` | Push and pull against the sync service, Keychain token | — | dave | 2026-12-31 | current |
| HoursApp | Library | `Sources/HoursApp` | App logic: collector, schedule, AppModel | — | dave | 2026-12-31 | current |
| WorkHoursApp | Application | `Sources/WorkHoursApp` | Menu bar app views and screens | — | dave | 2026-12-31 | current |
| hoursctl | Command-line tool | `Sources/hoursctl` | Command-line hours reporting and setup checks | — | dave | 2026-12-31 | current |
| Sync server | Service | `server` | Python sync service: HTTP, SQLite, constant-time token check | `docs/sync-api.md` | dave | 2026-12-31 | current |
| Packaging | Packaging | `packaging` | Build, sign, install, notarize and release scripts | `docs/packaging-runbook.md` | dave | 2026-12-31 | current |
| Documentation | Documentation | `docs` | The governed documentation corpus | `docs/README.md` | dave | 2026-12-31 | current |
| Unassigned | — | — | Owner placeholder for documents not yet assigned | — | unassigned | 2026-12-31 | draft |

## How the columns are read

Only **Component** (index 1) and **Owner** (index 6) are parsed, counting the empty
cell produced by the leading pipe. The other columns are for human readers and may
be reworded freely. Moving either parsed column requires a matching
`ontology.catalog` override in `.kyber-weave/kyber-weave.yml`.
