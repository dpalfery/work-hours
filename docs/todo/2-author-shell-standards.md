---
id: todo/2-author-shell-standards
title: Author the shell coding standard
doc-type: todo
status: draft
component: Documentation
owner: 'dave'
last-reviewed: 2026-12-31
---

# Author the shell coding standard

`docs/standards/python/python.standards.md` was rewritten from the
decisions on the sync server (stdlib-only, Python 3.12+ via `uv`,
loopback + `tailscale serve`) and promoted to `status: current` with
owner `dave`. That half of this todo is done.

`docs/standards/shell/shell.standards.md` is still the scaffold template
("Replace this file with the decisions that actually apply…"), draft and
unassigned, although the repository has real shell code in `packaging/`
and an accepted `zsh -n` gate for it.

Write the decisions this repository has made for shell — naming, layout,
testing, security — then promote the standard to `status: current` with a
real owner. The finish command already in it matches the gate in
`.kyber-weave/kyber-weave.yml` and should stay.
