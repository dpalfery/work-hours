---
id: tasks/4-files-reader
title: "Task 4: document changes"
doc-type: plan
status: superseded
component: FilesReader
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 4: document changes

Folder: `Sources/FilesReader`, `Tests/FilesReaderTests`.

Build `public struct FilesReader: EvidenceReader`. Walk each folder in `context.oneDrives` for `.docx .xlsx .xlsm .pptx .md .html .pdf .vsdx .drawio` changed in the interval.

- Skip `node_modules`, `.git`, `.obsidian`, `.smart-env`, `tools`, `Recordings`, `1-Personal`, any `calls` folder and Office lock files (`~$…`).
- Project from the path relative to the OneDrive folder, with a leading `/`.
- Office files are ZIP archives; `docProps/core.xml` holds `cp:lastModifiedBy`. If it passes `context.isMe`, the kind is `.fileEdit`. If it names someone else, leave the file out and count it in the note. If it is empty, missing, `Un-named` or `python-docx`, use `.fileShared`. Read only that entry; do not unpack the archive. Use `/usr/bin/unzip -p` through `Process` with an argument array and a 10-second limit, and beware that unzip treats `[` and `*` in entry names as patterns.
- Other files are `.fileEdit`, except anything under `Shortcuts` (folders shared by other people), which is `.fileShared`.
- Never trigger a download: if an Office file has the `SF_DATALESS` flag, do not open it; use `.fileShared`. Other files are never opened, so the flag does not matter for them.
- ID: relative path and modified time in whole seconds, no machine, since both Macs see the same file. `localDetail` is the file name.
- Do not follow symbolic links.

Tests build small Office files with `/usr/bin/zip`, and cover every rule above.
