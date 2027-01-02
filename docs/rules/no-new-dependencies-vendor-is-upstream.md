---
id: rules/no-new-dependencies-vendor-is-upstream
title: Dependency approval and updates
doc-type: rule
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# Dependency approval and updates

Do not add a dependency — package, library or tool — without the owner's
approval. Prefer the standard library.

Keep the two Swift packages pinned to exact upstream releases in `Package.swift`.
When updating either package, run `swift package resolve`, review the changed
revisions and licenses, and commit `Package.resolved` with the manifest.
Upstream maintains the libraries. Work Hours tests its integrations with them.
Send fixes upstream or work around them in Work Hours code.
