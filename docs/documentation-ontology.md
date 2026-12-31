---
id: documentation-ontology
title: The documentation ontology
doc-type: reference
status: draft
owner: 'unassigned'
last-reviewed: 2026-12-31
---

# The documentation ontology

Every governed document in `docs/` conforms to this schema. `kyber-weave docs
validate` enforces it; `kyber-weave docs drift` checks that what documents claim
about code is still true.

## Frontmatter

Keys are hyphenated. Unknown keys are ignored, so your own metadata never breaks
parsing.

```yaml
---
id: payments/architecture
title: Payments service
doc-type: architecture
status: current
component: Payments
source-root: src/Payments
owner: payments-team
last-reviewed: 2026-12-31
code-refs:
  - PaymentProcessor
---
```

| Key | Meaning |
|---|---|
| `id` | Permanent, unique slug. Other documents reference this, never the file path. |
| `title` | Human title. |
| `doc-type` | One of the closed set below. Decides which other keys are required. |
| `status` | Currency of the document, from the closed set below. |
| `component` | The unit of the system this covers. Must exist in `catalog.md`. |
| `source-root` | Repository-relative path to that component's source. Must exist. |
| `technology` | The stack a coding standard governs. Declared in configuration; matches its folder. |
| `owner` | Who answers for it. Must exist in `catalog.md`. |
| `last-reviewed` | ISO `yyyy-MM-dd`. Any other format is an error. |
| `code-refs` | Symbols this document formally claims. Resolved against the code graph. |
| `api-endpoints` | Exact route strings, e.g. `GET /api/me/usage`. |
| `decided-by` | Ids of the ADRs that decided this document's content. |
| `supersedes` | Ids of documents this one replaces. |

## Closed vocabularies

**doc-type** — `architecture`, `onboarding`, `requirements`, `adr`, `plan`, `spec`,
`todo`, `runbook`, `reference`, `rule`, `governance`, `index`, `coding-standard`

**status** — `current`, `draft`, `needs-review`, `superseded`

**technology** — whatever `ontology.technologies` declares. Empty until this
repository says which stacks it writes code in, which is also what creates each
standard's folder and its registry property.

A value outside these sets is an error. An open vocabulary is not a vocabulary — it
is a text field that drifts until two documents of the same kind carry different
labels and neither is findable by the other's name. If nothing fits, use
`reference`; widen the set in `.kyber-weave/kyber-weave.yml` deliberately or not at
all.

## Required keys

**Every document**: `id`, `title`, `owner`, `last-reviewed`, `doc-type`, `status`

| Doc type | Additionally required |
|---|---|
| `architecture`, `requirements`, `runbook`, `plan`, `spec`, `todo` | `component` |
| `onboarding` | `component`, `source-root` |
| `coding-standard` | `technology` |
| `adr`, `reference`, `rule`, `governance`, `index` | — |

A standard takes no `component`: a language's standard governs code in every component
the catalog lists, so naming one of them would be a false claim about its reach.

## Rules and standards

Every instruction this repository gives its agents is a rule or part of a standard.

- **Rules** apply to every task, whatever the technology, and breaking one is never
  acceptable: secrets, what may be committed or pushed, architecture boundaries, scope,
  what needs human approval. Every agent reads them on every dispatch, so they are few and
  short, and ideally checkable by a gate. They live in the root `AGENTS.md` and `rules/`.
- **Standards** are per technology, under `standards/<technology>/`. Only the agent
  working in that technology fetches one, through `docs_get_coding_standard_for_technology`.
  They can be long, with examples; reviewers grade against them.

**The placement test:** does the statement apply to every task, and is breaking it never
OK? Yes means a rule; anything else goes in a standard. Each statement has one home: a
rule may point to a standard for detail, never restate it. Keep everything always loaded
(the root `AGENTS.md`, the files it tells every agent to read, harness instruction files)
to about 3 KB; a rule set larger than that contains standards.

## The pairing invariant

For `architecture` and `runbook`, `source-root` and `code-refs` travel together. A
source root without symbols claims coverage the document does not have; symbols
without a root leave nothing to check them against. Both halves are what make drift
detection possible.

## code-refs are claims, not mentions

Listing a symbol asserts the document is answerable for it. A document that merely
discusses `PaymentProcessor` in prose has not claimed it; one listing it in
`code-refs` has, and will fail `KW-DOC-DRIFT-001` when the symbol is renamed.

That distinction is the point of the ontology. After a rename, prose still reads
correctly — no linter, reviewer, or test notices. Only resolution does.

## Ranking consequences

Retrieval weights declared identity above prose, and scales by how far a document
counts as current guidance: `plan` and `spec` are demoted to 0.55, `superseded` to
0.4, `draft` and `needs-review` to 0.85, `adr` to 0.9.

So `doc-type` and `status` are not cosmetic. Labelling a standard as a `plan` buries
it; labelling a closed plan as `reference` promotes a work artifact into guidance an
agent will act on.

## Adopting an existing tree

Fill the mechanical keys in bulk with `status: draft`, get `docs validate` clean,
then add `code-refs` selectively and promote to `current` as each component is
reviewed. The `kyber-docs-authoring` skill covers the whole procedure.
