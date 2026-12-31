---
id: standards/swift
title: swift coding standard
doc-type: coding-standard
status: current
technology: swift
owner: 'dave'
last-reviewed: 2026-12-31
decided-by:
  - adr/2026-12-31-swift-6-strict-concurrency
  - adr/2026-12-31-menu-bar-only-app
---

# swift coding standard

How Swift code is written in this repository for native macOS menu bar applications. Agents and skills resolve this document as `<swift-coding-standard>` in the repository root `AGENTS.md`.

## Naming and layout

* **App Entry & Scene Layout:** Define a `MenuBarExtra` scene, a `Settings` scene, and named single-instance `Window` scenes in the `@main` `App` struct; omit `WindowGroup` so the app stays alive when windows close.
* **Agent App Configuration:** Set `LSUIElement` to `true` (`YES`) in `Info.plist` so the app runs strictly in the menu bar without appearing in the Dock or `Cmd+Tab` switcher.
* **Access Control:** Mark helpers, properties, and subviews `private` by default; expose only what other files or tests require.
* **Swift API Design Guidelines:**
  * Prioritize clarity at the point of use over brevity, and omit needless words that repeat type information (e.g., `remove(_ member: Element)` over `removeElement(_ member: Element)`).
  * Strive for fluent English phrases at call sites (e.g., `x.insert(y, at: z)`).
  * Use imperative verbs for mutating methods (`sort()`, `append(y)`) and `-ed`/`-ing` suffixes for non-mutating counterparts (`sorted()`, `appending(y)`).
  * Name boolean properties and methods as assertions about the receiver (`isEmpty`, `isConnected`, `hasUpdates`).
  * Name protocols as nouns for *what something is* (`Service`, `Collection`) and `-able`/`-ible`/`-ing` for *capabilities* (`Equatable`, `ProgressReporting`).

## Coding standards

* **SwiftUI Menu Bar UI:**
  * Use native SwiftUI `MenuBarExtra` instead of legacy AppKit `NSStatusItem` unless an unsupported AppKit feature is strictly required. Use `.menuBarExtraStyle(.menu)` for simple lists and `.menuBarExtraStyle(.window)` for interactive popovers.
  * Use monochrome SF Symbols or template images for menu bar icons so macOS handles Light/Dark mode and vibrancy automatically.
  * Always include a clearly labeled **Quit** action (`Cmd+Q`) calling `NSApplication.shared.terminate(nil)`.
  * Never override standard macOS global keyboard shortcuts.
* **State & Types:**
  * Default to value types (`struct`, `enum`); use `class` only for reference semantics or `@Observable` state.
  * Use the `@Observable` macro (Observation framework) instead of legacy `ObservableObject` / `@Published`.
  * Never use force-unwrapping (`!`) or force-trying (`try!`) in production code.
* **Concurrency & Long-Lived Resource Hygiene:**
  * Enable Swift Strict Concurrency checking and ensure cross-actor data conforms to `Sendable`.
  * Annotate all UI-facing view models and state managers with `@MainActor`.
  * Prefer structured concurrency (`async`/`await`, `TaskGroup`, and SwiftUI's `.task` modifier). Explicitly cancel manual `Task` instances when no longer needed.
  * Use `[weak self]` in long-lived closures, timers, and notification observers to prevent retain cycles.
  * Use event-driven APIs (`AsyncStream`, `NotificationCenter`, system callbacks) instead of polling loops so idle CPU stays near 0%.
* **Authoritative References:**
  * Swift API Design Guidelines: https://www.swift.org/documentation/api-design-guidelines/
  * Apple HIG – The Menu Bar: https://developer.apple.com/design/human-interface-guidelines/the-menu-bar
  * SwiftUI `MenuBarExtra`: https://developer.apple.com/documentation/swiftui/menubarextra
  * Swift Concurrency Guide: https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/
  * Observation Framework: https://developer.apple.com/documentation/observation

## Testing

* **Framework:** Use Apple's Swift Testing framework (`import Testing`, `@Test`, `#expect`) for all unit tests in this repository. XCTest is not used: there is no legacy exemption, and existing tests are migrated to Swift Testing rather than left behind.
* **State & Concurrency Isolation:** Keep business logic and `@Observable` state managers decoupled from SwiftUI views so they can be unit tested directly with `async` test functions.
* **Lifecycle Verification:** Test task cancellation and cleanup paths for any background observers, streams, or timers to prevent leaks over multi-week runtimes.
* **Parallel Execution:** Swift Testing runs suites in parallel by default. A suite whose fixtures share process-global state (for example, `MacUsageReaderTests` writing SQLite fixtures) is marked `@Suite(.serialized)`; do not work around interference by weakening assertions.

## Commands

Run before finishing a change:

- `swift build`
- `swift test`

### Apple Official Xcode MCP (`xcrun mcpbridge` — Headless)
Agents should use Xcode's official MCP (`DocumentationSearch`, build, and test tools) when available.

```bash
# One-time headless setup (no Xcode UI required)
sudo xcrun mcp-server enable
xcrun mcp-server status

# Register with local agents
claude mcp add --transport stdio xcode -- xcrun mcpbridge
opencode mcp add xcode -- xcrun mcpbridge
agy mcp add xcode -- xcrun mcpbridge
```

## Security and data handling

* **Sync Transport:** `SyncClient` accepts `https`, or `http` for loopback only. Never follow a redirect to another host — the token would go with it.
* **Secrets:** The sync token lives in the Keychain through `TokenStore` (generic password, service `com.dpalfery.workhours.sync`, never synced to iCloud). Never store secrets in `UserDefaults`, plists, or source code.
* **Sync Payloads:** `localDetail` lives in its own `HoursStore` table and is never placed in a `SyncRecord`; sync bodies are built with `Evidence.forSync`. The server rejects unknown record fields and any `evidence` body key outside its allowlist, so titles, prompts and file names cannot enter sync.
* **Input Handling:** Readers are read-only and never trigger a download of a dataless file. No force-unwraps or force-trying on input data.

## Done checklist

- `swift build` completes with no warnings from the changed module.
- `swift test` passes in full.
- Before opening a pull request, dispatch the `kw-reviewer` agent as described in `REVIEW.md` and address what it reports.
