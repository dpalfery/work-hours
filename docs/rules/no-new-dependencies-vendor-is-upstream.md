---
id: rules/no-new-dependencies-vendor-is-upstream
title: No new dependencies; Vendor is upstream
doc-type: rule
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# No new dependencies; Vendor is upstream

Do not add a dependency — package, library or tool — without the owner's
approval. Prefer the standard library and the vendored code already in
the repository.

`Vendor/` holds upstream packages. Never edit it; changes go upstream or
are worked around in this repository's own code.
