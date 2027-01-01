---
id: standards/python
title: python coding standard
doc-type: coding-standard
status: current
technology: python
owner: 'dave'
last-reviewed: 2026-12-31
---

# python coding standard

How Python code is written in this repository. The only Python in the repo
is the sync service under `server/`: a small HTTP relay between two Macs,
run over a local Tailscale network. Agents and skills resolve this
document as `<python-coding-standard>` in the repository root `AGENTS.md`.

## Naming and layout

**Project Layout:** The server is a single standard-library file,
`server/hours_server.py`, with its tests in `server/test_hours_server.py`.
No package, no `src/` layout, no runtime dependencies. `pyproject.toml`
at the repository root declares only the Python version floor and the
development tooling (ruff, pyright, pytest); `uv.lock` pins those tools.

**Naming (PEP 8):**

- `snake_case` for modules, functions, methods, and variables.
- `PascalCase` for classes and custom exceptions.
- `UPPER_SNAKE_CASE` for module-level constants.
- Prefix internal helpers with a leading underscore (`_helper`).
- Use `is None` / `is not None` checks, explicit comparisons, and
  `pathlib.Path` for filesystem paths.

## Coding standards

**Environment & Toolchain:**

- Python 3.15.3 or newer, managed with `uv` (pinned in `.python-version`). Never run the server on the
  macOS Command Line Tools Python (3.9.6): Python 3.9 reached end of
  life on 2025-10-31 and that interpreter receives no security fixes.
- Standard library only for the server itself. No runtime dependencies;
  anything that needs a third-party package is a design decision for the
  owner, not a default.
- Format and lint with `ruff`; type-check with `pyright`
  (`typeCheckingMode = "basic"` in `pyproject.toml`).

**Server Design:**

- `ThreadingHTTPServer` with a bounded number of concurrent handlers
  (see Security and data handling). The server makes no outbound HTTP
  calls and does no business logic beyond record validation and
  conflict resolution; async frameworks and outbound HTTP clients are
  not used.
- Validate every record against the contract in `docs/sync-api.md`
  before writing any of them: exact field sets, an allowlist for
  `evidence` bodies, strict ISO 8601 UTC timestamps, and atomic
  all-or-nothing pushes. Reject, never coerce.
- Never use bare `except:`. Catch specific exceptions and return
  structured JSON error responses with appropriate HTTP status codes.
- Log only method, path and status to stderr. Never log bodies, query
  strings, or tokens.

**Authoritative References:**

- PEP 8 Style Guide: https://peps.python.org/pep-0008/
- PEP 20 – The Zen of Python: https://peps.python.org/pep-0020/
- PEP 257 – Docstring Conventions: https://peps.python.org/pep-0257/
- PyPA `pyproject.toml` Specification (PEP 621): https://packaging.python.org/en/latest/specifications/pyproject-toml/
- uv Documentation: https://docs.astral.sh/uv/
- Tailscale Serve Documentation: https://tailscale.com/kb/1312/serve

## Testing

**Framework:** `unittest` (standard library), run with
`python -m unittest discover -s server` or `pytest` (which discovers
the `unittest` classes). Tests run a real server on a free loopback
port against a real SQLite file — no mocks of the HTTP or database
layer.

**Required Coverage:** Happy paths, missing/invalid auth (401),
validation failures (422), repeated and out-of-order pushes, conflict
ties, deletes, atomic rejection of bad batches, and CLI startup
refusals (missing token, non-loopback host).

## Commands

```bash
# Sync the development environment (Python 3.15.3+ venv + dev tools)
uv sync

# Lint, format check, and type check
uv run ruff check server/
uv run ruff format --check server/
uv run pyright

# Run the test suite
uv run python -m unittest discover -s server -p 'test_*.py'

# Run the server (loopback only; publish with tailscale serve)
uv run python server/hours_server.py --db ~/.local/share/work-hours/hours.db \
    --token-file ~/.config/work-hours/token
tailscale serve --bg 8787
```

## Security and data handling

**Binding and Exposure:**

- The server binds `127.0.0.1` by default and refuses any non-loopback
  host unless `--allow-remote` is passed. Never bind `0.0.0.0`. Publish
  over Tailscale with `tailscale serve`, which terminates TLS on the
  tailnet and proxies to loopback; the server itself speaks plain HTTP
  and must never be exposed on a public or LAN address. Tailscale ACLs
  are the second boundary — the token is the third.
- Do not enable `--allow-remote` for a production deployment. It exists
  for debugging only and exposes the token check to the whole network.

**Authentication:**

- Bearer token, compared in constant time (`hmac.compare_digest`).
- Prefer `--token-file` (mode `600`, owned by the service user) over
  `HOURS_TOKEN`; the server refuses a token file readable by group or
  others. Generate tokens with `secrets.token_urlsafe(32)`. The token
  is never committed, logged, or sent over a non-Tailscale connection.

**Storage and Requests:**

- SQLite database and its `-wal`/`-shm` files are mode `600`; the
  parent directory is created under umask `077`.
- Requests require exactly one `Content-Length` header and reject
  `Transfer-Encoding`; bodies are capped at 8 MB and pushes at 2,000
  records. Concurrent handlers are capped so a slow client cannot
  exhaust threads.
- `evidence` bodies may hold only `id`, `kind`, `start`, `end`,
  `project`, `machine`, `app` — titles, prompts and file names cannot
  enter sync records.

## Done checklist

- `uv sync` completes.
- `uv run ruff check server/` and `uv run ruff format --check server/`
  pass.
- `uv run pyright` passes with no errors.
- `uv run python -m unittest discover -s server -p 'test_*.py'` passes
  in full.
