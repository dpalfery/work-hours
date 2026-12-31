---
id: rules/one-bad-record-must-not-lose-the-rest
title: One bad record must not lose the rest
doc-type: rule
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# One bad record must not lose the rest

One bad line, file or row must not lose the rest. Skip it and add a short
warning. Never put titles, prompts or file contents in warnings.

A reader that fails keeps its earlier evidence: never replace good
evidence with nothing because a read failed. One unreadable source must
not lose the others.
