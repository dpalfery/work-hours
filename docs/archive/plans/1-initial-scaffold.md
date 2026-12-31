---
id: archive/plans/1-initial-scaffold
title: Initial scaffold
doc-type: plan
status: superseded
component: WorkHoursApp
owner: 'dave'
last-reviewed: 2026-12-31
documentation-impact: no-design-change
supersedes:
  - tasks/1-git-reader
  - tasks/2-session-readers
  - tasks/3-notes-readers
  - tasks/4-files-reader
  - tasks/5-mac-usage
  - tasks/6-engine
  - tasks/6b-rule-drafting
  - tasks/7-sync-server
  - tasks/8-store-sync
  - tasks/9-app
  - tasks/10-screens
  - tasks/11-packaging
  - tasks/13-configuration
  - tasks/14-sources
---

# 1. Initial scaffold

The original build briefs for the whole app, consolidated into one plan when
the `docs/tasks/` scaffolding folder was deprecated. Each section preserves
the brief's decisions, API shapes and test requirements; the code now lives
in the modules named. Common rules that applied to every task are kept in
their own section below — their final home (rules folder or elsewhere) is a
separate, still-open decision.

## Common rules (from `docs/tasks/README.md`)

1. Work only in the worktree and the folders your task names. Do not edit
   `Package.swift`, `Sources/HoursCore`, `Vendor` or another module. If the
   shared formats block you, stop and say why.
2. Read `Sources/HoursCore/*.swift` first. They are the contract.
3. Tests come first and use made-up data built in a temporary folder. Never
   open the user's real data: nothing under the real `~/Library`, `~/.claude`,
   `~/.codex`, `~/.gemini`, `~/.copilot`, `~/.local`, `~/git`, or OneDrive,
   and nothing in `local/`. Use `ReaderContext.home`.
4. Readers are strictly read-only. Copy a live SQLite database (with `-wal`
   and `-shm`) to a temporary folder before opening it, and delete the copy.
   The vendored `SQLiteReader` does this.
5. One bad line, file or row must not lose the rest. Skip it and add a short
   warning. Never put titles, prompts or file contents in warnings.
6. `localDetail` may hold a short human-readable hint. Nothing else may hold
   titles, prompt text or transcript text.
7. Swift 6 language mode, no new dependencies, no force-unwraps on input
   data. Match the style in `HoursCore`: 4-space indent, short doc comments,
   only where they add something.
8. Done means `swift build` has no warnings from your module and `swift test`
   passes in full. Commit on your branch with a clear message. Do not push,
   merge or touch other branches.
9. Reply with: files changed, tests added, the exact result line of
   `swift test`, and anything you were unsure of or left out. Do not claim
   something you did not run.

## 1. Git reader (`Sources/GitReader`)

`public struct GitReader: EvidenceReader`. Find repositories under
`context.home`, at most 6 folders deep, including worktrees (where `.git` is
a file). Skip `Library`, `node_modules`, `.Trash`, caches and tool-managed
folders (`.codex`, `.oh-my-zsh`, `.cargo`, `.fresh`, `.dotfiles`). Read each
git common directory once; the same commit in two clones is one piece of
evidence, ID `Evidence.id(.commit, sha)`. Project: match on remote URL plus
folder path; else `repo:<name>` from the remote's last path component without
`.git`; else from the folder. Strip credentials from URLs before using them
anywhere. Commits: all refs, author name or email passes `context.isMe`,
time is the author date, `kind: .commit`, `localDetail` is the subject line.
Reflog, `kind: .gitAction`: checkout, merge, rebase, pull, cherry-pick,
reset and push ("update by push"); not fetches or commits. Collapse to one
per project per minute, machine in the ID. Run `/usr/bin/git` with `Process`,
arguments as an array, never a shell; `GIT_OPTIONAL_LOCKS=0`; drain output
while the process runs; stop a repository that takes longer than 30 seconds
with a warning.

Tests: real repositories in a temporary folder with fixed dates and a local
identity — two clones sharing commits, a worktree, another author, a
credential in the remote URL, an empty repository, a corrupt one, interval
edges.

## 2. AI session readers (`Sources/SessionReaders`)

One `EvidenceReader` each: `ClaudeReader`, `CodexReader`, `OpenCodeReader`,
`CopilotReader` (CLI and app session state, plus VS Code, VS Code Insiders
and Cursor chat sessions), `AntigravityReader` (app, IDE and `agy`). The
session's working folder decides the project, using
`matcher.project(forFolder:)`; it can change during a session. For a neutral
or unknown folder, use the project whose paths the session mentions most, if
it has at least 3 mentions and 60% of them. A prompt the user typed is
`.prompt`, at its own time. Everything else (tool results, subagents, task
notifications, hooks, injected instructions) is `.agentActivity`, collapsed
to one per tool, project and 5 minutes. Claude: `origin.kind == "human"`
means typed; files with no `origin` are older — a user message counts as
typed if it is not a sidechain, not meta, not a tool result and does not
start with `<`. Codex: ignore user messages in subagent sessions and ones
starting with `<` or `# AGENTS.md`. OpenCode: support both
`session_v2`/`session_message` and the older `session`/`message` tables;
child sessions are agent activity. Read large JSONL files line by line; skip
files last modified before the interval starts. IDs use the tool plus the
message's own ID, or its time if it has none, and the machine. `localDetail`
is at most the first 80 characters of a prompt. A tool that is not installed
throws `ReaderError.notInstalled`.

Tests: each format, typed against automated, a folder change mid-session, a
neutral folder resolved by mentions, a damaged line, a missing tool,
interval edges.

## 3. Calls, journals and briefs (`Sources/NotesReaders`)

All paths under `context.vault`; throw `.notInstalled` if it is nil.
`CallReader`: `<client>/calls/transcripts/*.md`; front matter has `date`,
`title`, `granola_id`; lines like `**Name** (08:03): text`, local clock
times. The client folder decides the project (`Notes/<client>/` through the
matcher, else the folder name; `1-Personal` is `Private`). Split wherever
nobody speaks for 6 minutes or more, or the clock goes backwards; a stretch
ends one minute after its last line. Everything after a gap of 10 minutes or
more is `.callTail`. Two transcripts of the same call can exist; IDs use the
Granola ID and the stretch's start; when two files in one client folder cover
the same minutes, keep the union once. Handle calls past midnight.
`JournalReader`: `1-Personal/Journal/YYYY-MM-DD-journal.md`, section
`# Timeline of the Day`, entries like
`- **~10:00–10:30 AM — Daily Stand Up**` with indented `**Project:**`,
`**Topic:**`, `**Source:**` lines. Accept `8:00–8:50 AM`, `11:30 AM–1:30 PM`,
`14:30–16:30`, a leading `~`, and any dash. Skip entries with no range or
longer than 4 hours. Title decides the project, then the fields. Meetings
are `.journalMeeting`; focus time, chats, email and the rest are
`.journalNote`. `BriefReader`: `1-Personal/Morning-brief/Daily Brief —
YYYY-MM-DD.md`, the section whose heading ends in `Meetings`. The date in
the file name is the day of the meetings. Skip cancelled ones. Kind
`.plannedMeeting`. Files are in OneDrive: if a file is not downloaded
(`SF_DATALESS` flag), skip it with a warning rather than blocking. IDs leave
out the machine, because both Macs see the same notes.

Tests: every rule above, with invented names and text.

## 4. Document changes (`Sources/FilesReader`)

`public struct FilesReader: EvidenceReader`. Walk each folder in
`context.oneDrives` for `.docx .xlsx .xlsm .pptx .md .html .pdf .vsdx
.drawio` changed in the interval. Skip `node_modules`, `.git`, `.obsidian`,
`.smart-env`, `tools`, `Recordings`, `1-Personal`, any `calls` folder and
Office lock files (`~$…`). Project from the path relative to the OneDrive
folder, with a leading `/`. Office files are ZIP archives;
`docProps/core.xml` holds `cp:lastModifiedBy`. If it passes `context.isMe`,
the kind is `.fileEdit`. If it names someone else, leave the file out and
count it in the note. If it is empty, missing, `Un-named` or `python-docx`,
use `.fileShared`. Read only that entry; do not unpack the archive. Use
`/usr/bin/unzip -p` through `Process` with an argument array and a 10-second
limit; unzip treats `[` and `*` in entry names as patterns. Other files are
`.fileEdit`, except anything under `Shortcuts` (folders shared by other
people), which is `.fileShared`. Never trigger a download: if an Office file
has the `SF_DATALESS` flag, do not open it; use `.fileShared`. Other files
are never opened, so the flag does not matter for them. ID: relative path
and modified time in whole seconds, no machine, since both Macs see the same
file. `localDetail` is the file name. Do not follow symbolic links.

Tests build small Office files with `/usr/bin/zip` and cover every rule
above.

## 5. Mac usage and browser history (`Sources/MacUsageReader`)

`AppUsageReader`: which app was in front, `kind: .appFocus`, `app` is the
bundle ID, `project` nil. Use the vendored `AppUsage` library (Biome
`ScreenTime.AppUsage`), pointed at `context.home`; read its source in
`Vendor/swift-app-usage` (it also has a writer for test files). If Biome has
nothing for a day, fall back to `/app/usage` in `knowledgeC.db` for that day
and say so in the note. Leave out the lock screen and screen saver
(`com.apple.loginwindow`, `com.apple.ScreenSaver.Engine`). Join stretches of
the same app less than 60 seconds apart. Add an independent check in the
tests: a second, minimal SEGB v2 decoder written in the tests, compared
with the library on the same generated files, including deleted entries, a
bad checksum and a truncated file. `BrowserReader`: Chrome, Edge, Brave and
Arc (`History` in every profile) and Safari (`History.db`). `kind:
.webVisit`. Match the project on title plus URL without its query or
fragment. Drop visits that match nothing: do not return them or mention
them, only count them. Chrome times are microseconds since 1601; Safari
times are seconds since 2001. Collapse repeat visits to one URL within a
minute. `localDetail` is the title, at most 80 characters. `FullDiskAccess`:
`public static func isGranted(home: URL) -> Bool`, a silent check that tries
to open a protected file, and `public static let settingsURL` for the Full
Disk Access page in System Settings. A refusal throws
`.needsFullDiskAccess`; a missing browser is skipped. One unreadable browser
must not lose the others.

## 6. Hours engine and rules (`Sources/HoursEngine`)

Pure functions: no files, no clock, no randomness. The same input in any
order gives the same output, because both Macs calculate separately and
must agree.

```swift
public struct Engine: Sendable {
    public init(calendar: Calendar)
    public func blocks(for day: DayKey, evidence: [Evidence]) -> [WorkBlock]
    public func allocate(_ blocks: [WorkBlock], day: DayKey, rules: [Rule], codes: [TimeCode], corrections: [Correction]) -> DayResult
    public func result(for day: DayKey, evidence: [Evidence], rules: [Rule], codes: [TimeCode], corrections: [Correction]) -> DayResult
}
public enum RuleValidator { public static func problems(in rule: Rule, codes: [TimeCode], projects: [String]) -> [String] }
public enum RuleDescriber { public static func sentence(for rule: Rule, codes: [TimeCode]) -> String }
```

**Blocks.** Work in 5-minute slots. Each slot gets at most one project,
chosen in this order: 1. `.call`: high. If two calls overlap, the one with
more time in that hour wins; break ties by name. 2. `.journalMeeting`:
medium. 3. Activity, from commits, git actions, prompts, file edits, shared
files and visits. Join signs of one project no more than 30 minutes apart
into a run, and start it 15 minutes before its first sign. High with two or
more kinds of evidence, else medium. A run made only of visits and shared
files needs at least 3 of them, and is low. When runs compete for a slot,
prefer stronger kinds (commit and prompt, then file edit, git action, then
the rest), then the nearest sign, then name. 4. `.callTail`: low, and only
if the user was present. 5. `.plannedMeeting`: low, and only if present.
6. Present with nothing else: a block with no project, low.

**Presence.** `.appFocus` shows someone at that Mac, stretched by 10
minutes each way. Activity from a Mac that reported any app use that day
counts only near its own presence: agents commit overnight. If a Mac
reported no app use that day, accept its activity, but at most medium. File
evidence can come from either Mac, so it needs presence on any Mac, and is
accepted if none reported. `.agentActivity` never makes a block; it may only
add to a reason. `.journalNote` can raise an overlapping block of the same
project by one level, no more.

**Allocation.** Go through blocks in time order. A correction beats
everything. Then the first enabled rule that matches the project: split
blocks exactly at window edges and caps. A rule cap is per rule and code per
day. Steps, `leftover` and `outsideWindow` work as documented in
`Rule.swift`; `exclude` gives `.ignored`. With no deciding rule, use the
first active code whose `projects` has the project. With none, or no
project, the status is `.review`; a `repo:` project or `Private` with no
rule or code is `.ignored`. A step naming a missing or inactive code gives
`.review`, never a silent booking. Allocations never overlap, and their
total equals the blocks' total. Test that with a few hundred seeded random
days. Also test: the default paper-boat rule (3.5 h on a weekday gives 2 h
ORCH and 1.5 h PRESALES; the same on a Saturday is ignored), rule order,
every fallback, clock-change days, evidence crossing midnight, overlapping
activity on two Macs, and shuffled input. `RuleValidator` reports unknown
codes and projects, bad times, `from` not before `to`, no days, caps not
above 0 or over 24, steps after an uncapped step, and an assign rule with no
steps. `RuleDescriber` writes plain English, such as "Paper-boat on
weekdays, 8:00 AM–6:00 PM: first 2 h to Orchard Health, then the rest to
Business development / pre-sales. Other times aren't counted."

## 6b. Turn a sentence into a rule (`Sources/RuleDrafting`)

The user types "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH,
anything over that pre-sales" and gets a draft `Rule`. Apple's on-device
model (`FoundationModels`, macOS 26+) writes the draft. It is often wrong,
so plain code must catch mistakes. The model never decides anything alone.

```swift
public protocol RuleModel: Sendable { func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields }
public struct RuleVocabulary: Sendable { public init(projects: [String], codes: [TimeCode]) }
public struct RuleDraft: Sendable {
    public var rule: Rule
    public var assumptions: [String]   // things the user did not say
    public var problems: [String]      // mismatches between the sentence and the rule; any problem blocks saving as is
}
public struct RuleDrafter: Sendable {
    public init(model: any RuleModel)
    public func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields
}
public struct AppleRuleModel: RuleModel { public static var isAvailable: Bool { get } }
```

What testing the real model showed: free text for projects and codes made
it invent names — use `DynamicGenerationSchema(name:anyOf:)` built from the
vocabulary, so it can only choose real ones. It needs "not stated" as a
choice for days, times and leftover, or it invents them. Keep these
examples in the instructions, with greedy sampling: "ELM work between 9 and
5 goes to ELM up to 4 hours, then internal"; "ignore anything on LARK";
"ORCH goes to ORCH, 6 hours max, check with me after that". With all that,
4 of 8 sentences were still wrong: it dropped a second code ("the rest to
pre-sales"), dropped caps ("max 3 hours"), and turned "split 50/50" into
caps of 25.

Checks, in plain code, over the user's own sentence: every number in the
sentence is used as a time or cap, and every time and cap in the rule comes
from the sentence ("two" counts as 2; 8-6 can mean 08:00 to 18:00). Every
code and project mentioned (by code, name, or a word in its name, such as
"pre-sales" or "business development") is in the rule, and the rule has
none that were not mentioned. One word can be both a project and a code,
such as ORCH. "Never", "ignore" and "don't count" match `exclude`, or an
ignored fallback. "The rest", "anything over" and "then" need a further step
or a leftover. Percentages, "split", "half", weekly or monthly limits and
"every other" are not supported: say so. Add the messages from
`RuleValidator`. Defaults when not stated: every day, all day, `leftover`
review, `outsideWindow` nextRule. Record each default used as an
assumption. "During the day" with times is not a statement about weekdays.

`import FoundationModels` behind `#if canImport` and `@available(macOS 26,
*)`. The app must work without it. Tests use a fake model that returns right
and wrong fields. Cover about 40 sentences, including every failure above;
each wrong draft must produce a problem and each right one none. Add one
test that calls the real model only when `HOURS_TEST_APPLE_MODEL=1`.

## 7. Sync service (`server/`)

Contract: `docs/sync-api.md`. Build `server/hours_server.py`: Python 3.9+,
standard library only, one file, runs on Linux and macOS.
`ThreadingHTTPServer` and SQLite in WAL mode. Options: `--db`, `--host`
(default `127.0.0.1`), `--port` (default 8787), `--token-file`. Implement
the contract exactly. Compare tokens in constant time. Check
`Content-Length` before reading a body. Validate every record before
writing any. Parse times before comparing them; do not compare text. `seq`
never repeats or goes backwards, including with several pushes at once or
after a restart. Set the database file to mode 600. Log method, path and
status only, never bodies or tokens. Refuse a non-loopback `--host` unless
`--allow-remote` is also given. Add `server/README.md`: running it, creating
a token, `tailscale serve`, backup, and a systemd unit in
`server/hours-server.service`.

Tests in `server/test_hours_server.py` with `unittest`, against a real
server on a free port: every call and error, repeated and out-of-order
pushes, ties, paging, deletes, simultaneous pushes, restart, and a rejected
extra evidence key. Run them with `/usr/bin/python3 -m unittest discover -s
server`.

## 8. Local storage and sync client (`Sources/HoursStore`, `Sources/SyncClient`)

Contract for the service: `docs/sync-api.md`. **`HoursStore`**: an actor
over a SQLite file, using the system `SQLite3` module, WAL mode and file
mode 600. Each Mac keeps everything here and works offline.

```swift
public actor HoursStore {
    public init(url: URL, machine: String) throws
    // Evidence
    public func replaceEvidence(_ new: [Evidence], kinds: Set<Evidence.Kind>, in interval: DateInterval) throws
    public func evidence(in interval: DateInterval) throws -> [Evidence]
    // Settings, in the user's order
    public func projects() throws -> [ProjectDefinition];  public func saveProjects(_: [ProjectDefinition]) throws
    public func codes() throws -> [TimeCode];              public func saveCodes(_: [TimeCode]) throws
    public func rules() throws -> [Rule];                  public func saveRules(_: [Rule]) throws
    // Review
    public func corrections(in interval: DateInterval) throws -> [Correction]
    public func save(_ correction: Correction) throws;     public func deleteCorrection(_ id: UUID) throws
    public func confirm(_ result: DayResult, at: Date) throws;  public func unconfirm(_ day: DayKey) throws
    public func confirmed(_ day: DayKey) throws -> DayResult?
    // Sync
    public func pendingRecords(limit: Int) throws -> [SyncRecord];  public func markPushed(_ records: [SyncRecord]) throws
    public func apply(_ records: [SyncRecord]) throws
    public func syncState() throws -> SyncState;           public func setSyncState(_: SyncState) throws
    public nonisolated var changes: AsyncStream<Void> { get }
}
```

`replaceEvidence` makes the stored evidence of those kinds that *this Mac*
reported, and that starts in the interval, equal to `new`: add, update, and
mark missing items deleted. A second identical call changes nothing and
queues nothing. Both Macs can report the same ID (commits, calls, notes,
files). If a live row differs only in `machine` or `localDetail`, keep it.
A row naming a real Mac beats `Evidence.elsewhere`. This Mac may delete a
shared row only if the row carries its own name. `localDetail` lives in its
own table and is never in a `SyncRecord`. Use `Evidence.forSync`. Saving a
list writes a record only for items that changed, moved or went away. Order
is part of the record body. A new store starts empty. Stores from older
versions keep the rows seeded then (machine `default`, `updatedAt` 1970, not
pending) unchanged; an import that touches such a row stores it as a normal
pending row, so real edits from the other Mac always win. Conflict rule:
exactly as the contract. A tie must end the same on both Macs. `updatedAt`
for a local edit is always later than the row it replaces, even if the
clocks differ. Unknown fields or tables from a newer version are kept or
skipped, never fatal. Schema version in `user_version`, with a place for
migrations.

**`SyncClient`**

```swift
public struct SyncClient: Sendable {
    public init(store: HoursStore, server: URL, token: String, session: URLSession = .shared)
    public func sync() async throws -> SyncReport       // pushed, pulled; pull first, then push, in pages
}
public enum SyncError: Error { case unauthorized, unreachable, rejected(String), badAddress }
```

Accept `https`, or `http` for loopback only. Do not follow redirects to
another host: the token would go with them. 20-second timeout. A failure
part way leaves the store correct, and the next call carries on. When
`store` in a reply differs from the saved one, reset the cursor and queue
everything for push again. `TokenStore`: save, read and delete the token in
the Keychain (generic password, service `com.dpalfery.workhours.sync`), not
available for syncing to iCloud. Tests must not touch the real Keychain;
put it behind a protocol.

Tests: two stores with a fake transport for conflicts, ties, deletes,
reordering and offline edits. Then the real service: start
`server/hours_server.py` with `/usr/bin/python3` on a free port and a
temporary database, and sync two stores through it both ways, including a
replaced server database. Check the bytes sent never contain a
`localDetail`.

## 9. App logic, menu and setup (`Sources/HoursApp`, `Sources/WorkHoursApp`, `Sources/hoursctl`)

A menu bar app with no Dock icon. It works out the hours each day without
being asked, and the user checks them. **Collector** (`HoursApp`): runs
every reader off the main thread for whole days, from the oldest unconfirmed
day in the last 7 up to now, and stores each reader's result with
`HoursStore.replaceEvidence`, passing the kinds that reader owns. If a
reader throws, keep its earlier evidence and record the error. Never replace
good evidence with nothing because a read failed. `notInstalled` is not an
error. One run at a time. Record per reader: last success, note, warnings,
error, duration. At launch, before any file access, call
`setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)`,
so reading never downloads from OneDrive. `replaceEvidence` deletes what a
reader no longer reports, so the kinds passed must belong to that reader
alone. Several session readers share `.prompt` and `.agentActivity`, and
calls and journals may share kinds too: run readers that share a kind as one
group, and store the group only if every reader in it succeeded or was not
installed. If one failed, add what the others found with
`keepingMissing: true`. When the app version differs from the one that last
ran, set the sync cursor back to 0, so records an older version could not
read are fetched again.

**Schedule**: once a day at a time the user can change (default 7:00 AM
local), in a pure function: given now, the last run and the setting, is a
run due? If the Mac was asleep or the app closed, run at the next chance.
Check every minute and on wake. Sync before and after a run if sync is set
up, and every 15 minutes. A sync failure is shown but never blocks a run.

**AppModel** (`@MainActor @Observable`, `HoursApp`): holds what views need:
results per day (calculated by `Engine` from stored evidence, rules, codes
and corrections, or the confirmed result), week totals, days that need
review, reader status, sync status, permission state, running state.
Recalculates when the store's `changes` fires, off the main thread, joining
bursts. Confirmed days never change. Takes the store, readers, clock and
defaults through its initializer so tests need no real data. Functions for
the screens: `runNow()`, `confirm(day)`, `unconfirm(day)`,
`correct(start:end:code:)`, `removeCorrection(id:)`, `saveCodes`,
`saveRules`, `saveProjects`, `preview(rules:days:)` (totals before and after
a rule change, without saving), `evidence(for allocation:)`.

**Views**: `MenuBarExtra` in window style: yesterday's and this week's hours
per code, hours that need review, a line for problems, then buttons:
Review…, Run now, Settings…, Quit. The icon changes while running, when a
permission is missing, and when days wait for review. Setup window, shown on
first launch or when Full Disk Access is missing: explain in two sentences
what is read and that it stays on this Mac, a button that opens
`FullDiskAccess.settingsURL`, and a check every 2 seconds that moves on when
access is granted and the setup step is done. macOS may need the app
restarted: offer a Relaunch button. "Continue without it" is allowed; say
what will be missing. Start at login through `SMAppService`, on after the
first launch, with a switch in Settings. Placeholder windows for Review and
Settings with stable IDs (`review`, `settings`); task 10 fills them.
**hoursctl**: add `day <date>` and `month <yyyy-mm>`, which read, calculate
and print hours per code, project and confidence, using a temporary store.
No titles, prompts or file names in the output. Store:
`~/Library/Application Support/WorkHours/hours.sqlite`. If it cannot be
opened, show an error; never delete or recreate it.

Tests: the schedule (sleep, clock change, changed time, first launch), a
failing reader keeping earlier evidence, confirmed days staying fixed,
recalculation after a rule change, preview not saving, one run at a time.

## 10. Review, codes, rules, projects, settings, export (`Sources/WorkHoursApp/Screens`, `Sources/HoursApp/Screens`)

Plain, native macOS: standard controls, system fonts and colours, light and
dark, keyboard and VoiceOver labels. Short words. Hours to one decimal;
exact times on hover. `AppModel` keeps the last 35 days in `results`. For
older days in the review list or the export, add a function that calculates
any range from the store off the main thread; do not widen the window.
**Review** (window `review`): a list of days with total and state (Needs
review, Ready, Confirmed). For the chosen day: totals per code at the top,
with how much is high, medium and low confidence. A timeline of allocations:
time, code, project, confidence, why ("Paper-boat daytime", "Default for
ORCH", "Corrected by you"). Selecting one shows its evidence, with
`localDetail` where this Mac has it, and "Seen on <other Mac>" where it
does not. Change the code of a piece or split it at a time; mark it "Not
work"; add time the app missed; undo. Each is a `Correction`. After
correcting, offer "Always do this for <project>", which opens a new rule,
filled in. Confirm day, and Reopen. Adding time the app missed needs time
outside any block. `Engine.allocate` clips corrections to blocks today:
extend it so a correction with a code also covers empty time, giving an
allocation with no project, high confidence and "Added by you". Keep the
no-overlap rule and add tests. This is the only change allowed in
`Sources/HoursEngine`. **Settings** (window `settings`), in tabs: **Codes**:
table with code, name, description, projects and active. Add, edit, remove,
reorder. Removing a code used by a rule names the rules and asks first;
prefer turning it inactive. **Rules**: ordered list, each shown as its
`RuleDescriber` sentence with a switch; drag to reorder; edit in a form that
covers every field. "Describe a rule" takes a sentence and uses
`RuleDrafter`: show the draft in the form with its assumptions and problems.
Save stays off while there are problems, until the user edits the form and
`RuleValidator` is content. Before saving, show the effect on the last 14
unconfirmed days from `preview`. Give `RuleVocabulary` the active codes, and
the saved projects plus every project name seen in the last 35 days that
does not start with `repo:` (call folders such as "Private" are projects
too). If `AppleRuleModel.isAvailable` is false, hide the text box and
explain in one line. **Projects**: name and patterns, a box to test a path
or title, and a warning for a pattern that is not valid. List `repo:`
projects seen lately with "Add to project" and "Not work". **Sync**: server
address, token (stored through `TokenStore`, never shown again), Test, last
sync, status. **General**: daily run time, start at login, sources with
their last result, Full Disk Access state. Time at a Mac that nothing
explains only asks for review on weekdays from 8:00 to 18:00
(`Defaults.workday`); the rest is "Not counted" with "Outside working
hours". Hide those pieces in Review behind a "Show time not counted" switch,
off at first. **Export**: a chosen week or month as CSV and "Copy as
table". Rows are day and code; hours rounded to a quarter hour so that each
day's rounded total matches its true total as closely as possible (largest
remainder). Only assigned time. Warn if some days are not confirmed. Start
text fields that begin with `=`, `+`, `-` or `@` with an apostrophe, so a
spreadsheet does not run them.

Tests cover the logic: rounding, CSV text, correction and split maths, what
blocks a rule from saving, deleting a code in use, and rule reordering.

## 11. Build, sign, install (`packaging/`)

`packaging/build.sh`: release build of `WorkHoursApp` as
`dist/Work Hours.app`, bundle ID `com.dpalfery.workhours`, `LSUIElement`,
minimum macOS 15, version from `git describe` or a `VERSION` file. Sign
with the "Developer ID Application" identity for team `J2UNNQ466J`, hardened
runtime, timestamp, and no entitlements beyond what the app needs. A stable
identity and bundle ID keep the Full Disk Access permission across updates.
`packaging/install.sh`: quit the running copy, replace
`~/Applications/Work Hours.app` in one step, keep the old one until the new
one passes `codesign --verify --strict`, and start it. It never touches
`~/Library/Application Support/WorkHours`. `packaging/notarize.sh`: for the
Contoso Mac. Submits with a named `notarytool` keychain profile, staples,
and makes a zip. It stops with clear instructions if the profile does not
exist. Do not run it or create credentials. An app icon drawn by a small
Swift script (a clock face, light and dark), no outside images. Scripts are
`zsh` with `set -euo pipefail`, quote every path, and are safe to run twice.
Check: build, verify the signature, launch from `dist`, confirm the process
runs and the menu bar item appears, quit. Build twice and show that
`codesign -d -r-` prints the same designated requirement both times.

## 13. Everything personal becomes configuration

Adding a client must never need a new build. The app ships with no
projects, codes, rules, names or company names in it. Everything comes from
Settings, sync or a setup file. This task may edit any module except
`Vendor`. One JSON file holds the whole setup (`version`, `me`, `projects`,
`codes`, `rules`). `projects`, `codes` and `rules` use the existing
`ProjectDefinition`, `TimeCode` and `Rule` coding. `me`: plain names or
email parts that identify the user in git and Office files. Matching ignores
case. `SetupFile` in `HoursCore`, with `decode` and `encode` (pretty,
sorted keys, slashes not escaped). Missing lists mean "leave as it is". An
unknown newer `version` is refused. Before anything is saved, check it all
and list every problem in plain English: duplicate project names, codes or
rule IDs, blank names, patterns that do not compile, and everything
`RuleValidator` finds. Any problem means nothing is saved. Import adds new
items and replaces items with the same name, code or rule ID. It never
deletes. New items go to the end, except new rules, which keep their order
from the file and go before existing ones. Store all three lists in one
transaction in `HoursStore`, marked as pending so they sync. Importing the
same file twice changes nothing. Export writes the current setup. Export
then import into an empty store gives the same setup.

Nothing built in: `ProjectDefinition.defaults`, `default-projects.json`,
`Defaults.codes` and `Defaults.rules` go away. `Defaults.workday` stays. A
new store starts empty. Existing stores are left alone. `ProjectMatcher`
and `ReaderContext` lose their personal default values. An empty `me` list
matches nobody; the git and file readers then return no evidence that
depends on it, with one warning: "Add your name in Settings so your commits
count". `me` is kept per Mac in `UserDefaults` through `AppModel`. When
`me` was never set, suggest the values of `git config --global user.name`
and `user.email`; do not save them without the user.
`ReaderContext.oneDrives` returns every folder in `Library/CloudStorage`
whose name starts with `OneDrive`. Task 14 makes OneDrive folder choice
configurable. `SessionSupport`'s path expression must accept any
`OneDrive-<name>/` and `OneDrive - <name>/` folder. `hoursctl` takes
`--config <setup file>` and says so when it is missing. Delete
`prototype/`. Update any document that mentions it. Screens: **Projects**:
"Add client or project" asks for a name, "Words to look for" (plain text,
one per line, starting with the name) and "Book to" (an existing code, a
new code with its name, or "Decide in review"). One Save stores the project
and the code together. Regular expressions stay possible under "Advanced
patterns". A plain word becomes an escaped pattern that ignores case, lets
a space also match `-`, `_` or nothing, and does not match inside a longer
word: "elm" must not match "helmet", but must match "elm_api" and "/ELM/".
The screen shows such a pattern as its word again. Renaming a project moves
the rules and codes that name it in the same transaction, as renaming a code
already does. After a save, the last 31 days are read and worked out again,
as today. No restart. **General**: "Your name" (`me`), "Import setup…"
and "Export setup…". Import first shows how many projects, codes and rules
will be added and changed, then asks. **Setup window**: a step "Your
projects and codes" with "Import setup file…" and "Start empty", and "Your
name" filled with the suggestion. The window must not close by itself when
Full Disk Access is on until this step is done. A store that already has
codes counts as done, but `me` must still be confirmed. Empty Codes,
Projects and Rules screens say in one line what to do first. Placeholders
and previews use made-up names. Any logic goes in `HoursApp`, where tests
can reach it. Made-up names everywhere: real client, prospect, employer,
person and Mac names must be gone from code, comments, tests, previews, the
on-device model's examples and docs. Tests that used the old defaults get
the same shapes from one test fixture per test target, or a shared
`TestSetup` helper; do not weaken or delete assertions. `RuleChecker` must
know nothing about a particular code. Generic words such as "pre-sales" and
"business development" may stay as synonyms of each other.

Tests: setup file round trip, partial file, newer version, each kind of
problem, nothing saved on a problem, import twice, conflict with synced
data. Empty store. Plain words to patterns and back. New client with a new
code books hours without a restart. Project rename. Empty `me`. Setup step
logic.

## 14. Folder and note conventions become configuration

The app still assumes one person's folder names, note layout and habits.
Move those into a `sources` section of the setup file (task 13), give it a
screen, and document it so that an AI coding assistant can write it. With
no `sources` at all, the app must still work from git, AI tools, app usage
and the browser. Assumptions moved: `ReaderContext.vault` (notes in `Notes`
inside OneDrive, `1-Personal` folder); `CallReader` layout
(`<client>/calls/transcripts/*.md`, front matter `date`, `title`,
`granola_id`, lines like `Name (14:05):`); `JournalReader` layout
(`1-Personal/Journal/<date>-journal.md`, "Timeline of the Day", bullets
starting `- **`, fields Project, Topic, Source); `BriefReader` layout
(`1-Personal/Morning-brief/Daily Brief…<date>.md`, a heading ending
"meetings", "Prep:" field, skips "cancel"); `NotesSupport.clientProject`
(`1-Personal` is private); `FilesReader` (Only OneDrive, fixed types and
skipped folders, "Shortcuts" means shared); `ProjectMatcher` and
`MentionCounter` (code under `/git/`, `/git/personal/` or `/Code/`);
`Defaults.workday` (weekdays 08:00 to 18:00).

Format: a `sources` object with `off`, `codeFolders`, `workday`,
`transcripts`, `timelines` and `documents` entries. Paths: `~` is the home
folder, `*` matches within one folder or file name, `{project}` and
`{date}` (yyyy-mm-dd) each match part of one name. No other pattern
language. A path may not leave the home folder through `..`. Symbolic links
are not followed. `{project}` is looked up with the project words first;
without a match the folder name is the project, as today. A date comes
from `{date}` in the path, else from `dateField`. "Private" is an ordinary
project whose words can match a folder. No folder name is special in the
code. `counts` is `attended` or `planned`. Any list or field left out has a
sensible general default, documented in one place. Several entries of one
kind are allowed and each reports its own status under its name. The same
file matched twice counts once. Evidence kinds and IDs stay exactly as they
are for the same files, so that both Macs still agree. `off` turns readers
off by name. Turning one off removes its evidence from days that are not
confirmed. `workday` is part of the calculation, so both Macs must use the
same one: store it so that it syncs like rules. The other source settings
are per Mac. Validation joins the setup file's list of problems: unknown
reader, bad path, missing `path`, bad time, empty heading. A folder that
does not exist is a warning, not a problem, because the file may be meant
for another Mac. Import replaces the `sources` parts present in the file
and leaves the others.

Screen: Settings gets a "Sources" tab, and the setup window a matching
step that can be skipped: built-in sources with a switch, and what each
reads in one line; "Notes and folders": add, edit and remove transcripts,
timelines and documents with a folder picker that writes the path, and
plain labels for the other fields. Rarely used fields go under "Advanced";
**Test**: reads the last 7 days with the unsaved entry and shows how many
files matched, how many timed entries were found, which projects, and why
files were skipped. It saves nothing; code folders and working hours.
Saving reads the last 31 days again. No restart.

Command line: `hoursctl` ships inside the app at `Contents/Helpers/hoursctl`
and is signed with it. `hoursctl setup check <file>`: every problem and
warning, exit 0 only without problems. `hoursctl setup try <file> [days]`:
runs the readers with that file, saves nothing, prints counts per source,
hours per project and code, and the folders or repositories that match no
project. No titles, prompts or note text. `hoursctl setup scan`: finds
likely sources (code folders, notes folders with dated files, sync folders)
and prints names and counts only. `hoursctl setup export`: the running
app's current setup, read-only. There is no import command: the user
imports in the app, after seeing what will change.

Documents: `docs/setup.md` (setup by hand, every key with its default,
three worked examples, problems and fixes); `docs/setup-file.schema.json`
(JSON Schema; a test checks that it and the decoder accept and refuse the
same examples, and that every example in the documents decodes and has no
problems); `docs/setup-with-ai.md` (one page for the user); and
`docs/skills/work-hours-setup/SKILL.md` (a skill with `name` and
`description` front matter that works in any assistant that reads SKILL.md,
and without tools beyond a shell). The skill must: say what it is about to
look at and that whatever it reads may be sent to the assistant's provider;
look only at folder and file names first, and ask before opening any note,
which it may only do to learn a layout; run `scan`, then ask short
questions, one topic at a time: clients or projects, the words that identify
them, time codes, rules such as daily caps, private things to leave out,
notes and calls, working hours; write the file in a place that is not in a
git repository, readable only by the user; run `check` and `try`, explain
the result in plain words, fix and repeat until the user agrees; tell the
user to import it in the app. It never edits the app's database, never
grants permissions, never uploads the file and never puts client names in a
repository. `README.md` links to all of these.

Tests: path patterns, including spaces, dots, several `*`, `..` and links.
Each old assumption above written as configuration gives the same evidence,
with the same IDs, as the old readers did on the same fixture. No sources
at all. Two transcript folders. A reader turned off. Workday synced.
Validation messages. `setup` commands against a fixture home, including
that no note text is printed.

## Decisions

This closeout records only archival facts evidenced by this file and its
history. It does not claim that every brief section above has been harvested
into canonical documentation; sections 1–14 remain the archived brief
record, as written.

| ID | Question | Answer / decision | Mitigating and supporting information | Status / approval provenance |
|---|---|---|---|---|
| D1 | How should the deprecated `docs/tasks/` briefs be preserved? | Consolidate tasks 1, 2, 3, 4, 5, 6, 6b, 7, 8, 9, 10, 11, 13 and 14 into this single archived plan, preserving each brief's decisions, API shapes and test requirements, with the `supersedes` frontmatter listing those task ids. | Introduction above: "consolidated into one plan when the `docs/tasks/` scaffolding folder was deprecated"; the `supersedes` list names the same fourteen task ids; onboarding commit `72db99c` (2026-12-31) message: "Retire the `docs/tasks` scaffolding briefs into an archived plan". | Recorded 2026-12-31 from this file and commit `72db99c`; owner `dave` in frontmatter; no separate approval is recorded in this file. |
| D2 | What is the status of this plan and the original briefs? | Superseded record only, not current guidance: the code now lives in the modules named in each section, and the original briefs are deprecated in favour of this plan. | Frontmatter `status: superseded`; introduction: "the code now lives in the modules named"; each file in `docs/tasks/` is marked "Deprecated. Superseded by the archived plan `1-initial-scaffold`". | Recorded 2026-12-31 from this file and `docs/tasks/`; owner `dave` in frontmatter; no separate approval is recorded in this file. |
| D3 | Where do the Common rules (from `docs/tasks/README.md`) live now? | Still an open decision, recorded as a deferral rather than resolved here. | Introduction above: "their final home (rules folder or elsewhere) is a separate, still-open decision"; `docs/tasks/README.md` likewise says the common rules "await a decision on their final home". Individual rules that now exist in `docs/rules/` (never touch real user data, read-only readers, one bad record, no new dependencies) are pre-existing records from onboarding, not a complete harvest of the Common rules section. | Still open — no decision recorded in this file or its history as of 2026-12-31. |

## Design harvest

Documentation waiver: this closeout edit only — it records archival consolidation and superseded status and introduces no design, behaviour, interface, or component change. Sections 1–14 above remain the archived brief record; pre-existing live documents named in the Closeout mapping are cited as existing context, not as proof that every brief detail has been harvested.

## Closeout mapping

| ID | Destination |
|---|---|
| D1 | [Documentation index](../../README.md) — lists `tasks/` as "Deprecated scaffolding briefs — archived in archive/plans/" and `archive/` as "Closed plans and superseded material". documentation-impact: no-design-change; last-reviewed: 2026-12-31; status: superseded |
| D2 | [Component and owner catalog](../../catalog.md) — lists each module named in sections 1–14 as a current component with its source root. documentation-impact: no-design-change; last-reviewed: 2026-12-31; status: superseded |
| D3 | Documentation waiver — final home of the Common rules is still open, as stated in this plan's introduction and in `docs/tasks/README.md`; this closeout creates no new lasting record for them and makes no harvest claim for the Common rules section. documentation-impact: no-design-change; last-reviewed: 2026-12-31; status: superseded |
