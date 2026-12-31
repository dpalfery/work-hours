---
id: todo/1-fill-open-headings-in-standards
title: Fill the open headings in the coding standards
doc-type: todo
status: draft
component: Documentation
owner: 'dave'
last-reviewed: 2026-12-31
---

# Fill the open headings in the coding standards

Every standard carries headings with nothing under them. Fill each one with
the decision this repository has actually made, or delete the heading.

- `docs/standards/swift/swift.standards.md`: `## Security and data handling`
  and `## Done checklist` were filled from the decisions recorded in this
  repository (sync transport, Keychain token storage, `localDetail` never
  in a `SyncRecord`); re-check them if those decisions change.
- `docs/standards/shell/shell.standards.md`: `## Naming and layout`,
  `## Coding standards`, `## Testing`, `## Security and data handling`,
  `## Done checklist` (still open).

The Python standard was rewritten in full from the decisions on the sync
server (stdlib-only, Python 3.12+ via `uv`, loopback + `tailscale serve`);
its headings are no longer open.

Do not restate a language's own documentation. A heading with no decision
behind it should be deleted, not filled with generic advice.
