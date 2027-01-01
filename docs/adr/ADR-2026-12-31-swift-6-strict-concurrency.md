---
id: adr/2026-12-31-swift-6-strict-concurrency
title: "ADR-2026-12-31: Swift 6 strict concurrency"
doc-type: adr
status: current
owner: 'dave'
last-reviewed: 2026-12-31
code-refs: []
api-endpoints: []
decided-by: []
supersedes: []
---
# ADR-2026-12-31: Swift 6 strict concurrency

**Status:** Accepted
**Date:** 2026-12-31

## Context

The package compiles readers, an engine, a store and a menu bar app that
share data across actors, background tasks and two machines' worth of
concurrent work. Concurrency mistakes here surface as data races in the
collector and store, not as compile errors in a single-threaded tool.

## Decision

`Package.swift` sets `swiftLanguageModes: [.v6]`. All Swift code is written
and reviewed against Swift 6 strict concurrency: cross-actor data conforms
to `Sendable`, and UI-facing state is `@MainActor`.

## Alternatives considered

- **Swift 5.10 mode with strict concurrency as a warning.** Keeps the
  compiler from blocking on data races; the races would be found by
  testing, if at all. Rejected: the whole point is that the compiler
  catches them.
- **Swift 5 mode.** Rejected for the same reason, with more of the
  concurrency model unusable.

## Consequences

Every new type that crosses an actor boundary must be `Sendable` or be
designed around the boundary; some convenient shared mutable state is no
longer expressible. In return, concurrency bugs fail the build instead of
failing silently at runtime.
