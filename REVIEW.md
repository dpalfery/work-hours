# Review guidance

How a change is reviewed before a pull request in this repository.

## Review gate

Before opening a pull request, dispatch the `kw-reviewer` agent
(`.agents/agents/kw-reviewer.md`) with `MODE: review` and
`BASE: <the branch the pull request targets>`, and address what it reports.
The `kw-code-skeptic` skill (`.agents/skills/kw-code-skeptic/SKILL.md`) is
the evidence-first checklist for the same check. The automatic
`code-reviewer` council is off for this repository
(`review.council.enabled: false` in `.kyber-weave/kyber-weave.yml`), so this
check is the review gate, not an extra one.

## Severity overrides

No overrides are defined; findings keep their default severity.
