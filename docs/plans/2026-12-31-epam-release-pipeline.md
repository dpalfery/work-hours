---
id: plans/2026-12-31-epam-release-pipeline
title: Release Work Hours to the EPAM Mac
doc-type: plan
status: draft
component: Packaging
owner: 'dave'
last-reviewed: 2026-12-31
development-mode: test-first
documentation-impact: extends-component
impact-components:
  - Packaging
---

# Release Work Hours to the EPAM Mac

**Status: Draft.**

## Request

> You are a subagent spawned by another session.
> Build a release pipeline PLAN (no implementation) for deploying the Work Hours app to the EPAM machine.
>
> Repo: /Users/dave/git/personal/work-hours (branch: kyber-weave-onboarding, PR #1 draft, all uncommitted work already committed/pushed). Repo is a Swift Package macOS menu-bar app. Existing packaging: packaging/build.sh, packaging/install.sh, packaging/notarize.sh. Existing CI: .github/workflows/ci.yml and .github/workflows/codeql.yml. Kyber-Weave onboarding is done; plans live under docs/plans/ (see docs/plans/README.md and docs/documentation-ontology.md for format/frontmatter conventions).
>
> Your job, plan only:
> 1. Investigate how the app is built, signed, notarized, and installed today (read the three packaging scripts, docs/, README, .kyber-weave/kyber-weave.yml gates). Do not edit code.
> 2. Investigate what is known about the "EPAM machine" from the repo/docs only (do not SSH to, probe, or change any remote machine). If the repo does not say what it is (host, access method, macOS version, whether it has Xcode/uv, Tailscale presence), mark those as open questions in the plan rather than guessing. Do not invent hostnames, IPs, users, or credentials.
> 3. Produce a plan for a repeatable release pipeline that deploys a signed/notarized build to that machine: build/sign/notarize steps, how the artifact is transferred, how install is verified (codesign --verify, Full Disk Access grant preservation, bundle ID com.dpalfery.workhours), rollback, and what runs in GitHub Actions vs. locally vs. on the EPAM machine. Respect the repo's existing patterns: zsh packaging scripts, keychain-only signing/notarytool profile, never inline credentials, verify-before-swap install.
> 4. Persist it as a Draft plan file under docs/plans/ following the repo's plan conventions (frontmatter, status, owner: 'dave'), and register it in docs/plans/README.md if that index requires it. Use the kw-docs / codegraph tools before reading files by hand where practical.
> 5. Return a headless digest: plan file path, plan vs spec recommendation, the open questions that block implementation, and the first implementation step once those are answered.
>
> Do not implement the pipeline, do not deploy anything, do not change visibility/settings, do not push. Leave the plan as an uncommitted Draft for the human to review.

### Revision request

> Revise the Draft plan at docs/plans/2026-12-31-epam-release-pipeline.md with these human answers. Plan only — no code, no deploy, no push, leave it as an uncommitted Draft.
>
> Decisions (from the human):
> 1. The EPAM Mac is on Tailscale. The human is unsure why Tailscale matters for a release/install package. Address this in the plan: if distribution is via GitHub Releases (brew/curl), the end user needs no Tailscale — only the release operator's Mac needs the signing Keychain. Keep Tailscale only as a fallback/operator-access note, not a distribution dependency.
> 2. Support macOS 26 and 27. Note: Package.swift already declares .macOS(.v15) and packaging/build.sh sets LSMinimumSystemVersion 15.0, so 26/27 are already covered; the plan should say so and set any Homebrew cask depends_on accordingly (or leave the floor at 15 — pick one and justify).
> 3. Signing: use the human's existing Developer ID — it is already the default in packaging/build.sh: "Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)", TEAM_ID J2UNNQ466J in packaging/notarize.sh, notarytool keychain profile "workhours-notary" (NOTARYTOOL_PROFILE override). Keychain-only, no inline credentials. The release operator is the human, on their own Mac.
> 4. Greenfield: Work Hours is NOT installed on the EPAM Mac yet. No upgrade/rollback of an existing copy. First install only; rollback = remove the installed app. Full Disk Access grant is granted fresh by that Mac's user — who that user is does not need to be named in the plan; record that the install includes the FDA prompt step.
> 5. Distribution — TWO channels, both from GitHub Releases:
>    a. Homebrew Cask (preferred): what it takes — a tap repo (e.g. dpalfery/homebrew-work-hours), a cask file with version/sha256/url/name/desc/homepage/app stanza, depends_on macos, zap, livecheck, notarized+stapled .zip/.dmg asset on a GitHub Release, brew audit. Note: brew installs into /Applications by default, which differs from install.sh's ~/Applications default — reconcile that in the plan.
>    b. Old-fashioned curl install: a remote install command that downloads the release asset, verifies sha256 + codesign --verify --strict, then installs (reusing packaging/install.sh --source/--target logic). Do not recommend piping curl output straight into a shell without verification; specify download-then-verify-then-run.
> 6. First implementation step becomes: write failing zsh tests proving a rejected notarization / failed staple cannot produce a distributable ZIP (keep from v1), plus the release-asset verification tests for the curl path.
>
> Update the plan file and docs/plans/README.md entry if needed, keep docs validate/drift clean, and return a headless digest: what changed, the brew/curl decision summary, and any remaining open question (there should be few, if any). Do not implement anything.

### Q5 decision request

> Record the human's Q5 decision in docs/plans/2026-12-31-epam-release-pipeline.md. Plan only — no code, no repo creation, no push, leave it as an uncommitted Draft.
>
> Decision 2: the tap lives in a new public repo `dpalfery/homebrew-work-hours` (cask metadata only); GitHub Releases (signed/notarized ZIP assets) live on the now-public source repo `dpalfery/work-hours`. Correct the plan where it still says the source repository stays private — it is public now (flipped 2026-12-31). Fix the Q5 table row to mark it decided, and update any text implying a separate binary-only Releases repo or a private source repo.
>
> Also record the Homebrew registration answer in the plan: no registration with Homebrew is required for a third-party tap. There is no central registry of third-party taps; `brew tap dpalfery/work-hours` clones https://github.com/dpalfery/homebrew-work-hours, then `brew install --cask work-hours` works. Creating the tap repo is the only step; no approval process. (Contrast with submitting to the official Homebrew/homebrew-cask, which is not planned.)
>
> Keep docs validate/drift clean. Return a short digest: what changed and confirmation that Q5 is now closed with no remaining blockers.

## Problem and goal

Publish one signed, notarized ZIP for an EPAM first install, using Homebrew Cask or curl. Recommend a **plan, not a specification**: an extension of Packaging, two consumers of the same artifact, no product behavior or data change.

## Request trace

| Request instruction | Covered by | Evidence that it is met |
|---|---|---|
| Inspect existing scripts, CI, gating, and docs | Investigation findings | Source paths, observed behavior, and gaps are recorded separately from recommendations. |
| Use repository evidence or human answers only for EPAM | Q1–Q4, Investigation findings | No host probe; Tailscale is not required for installation. |
| Support macOS 26 and 27; choose cask floor | D2, Q2 | Cask matches declared 15 floor; smoke on 26 and 27 before claiming tested support. |
| Repeatable signed/notarized GitHub release; prefer brew with verified curl alternative | Proposed release flow, D4, D7, T1–T2 | Shared ZIP, explicit cask fields and audit, downloaded scripts and artifact verified before execution or install. |
| Preserve zsh, Keychain-only credentials, verify before activation, bundle identity | D1, Q3, T1–T2 | Keychain stays on operator Mac; strict checks on app and helper. |
| Greenfield install, new FDA grant, uninstall-only rollback; align target directories | D5–D6, Q4, Proposed release flow | One installed copy, GitHub-only distribution, owner smoke and non-destructive channel-specific removal. |
| Draft, owner `dave`, register in plans index; use indexed discovery first | Frontmatter, `docs/plans/README.md`, Investigation findings | Governed Draft and index row; discovery trail and local docs checks. |
| Record Q5, distinguish repository roles, and explain tap registration | Q5, Proposed release flow | Decisions closed; cask metadata in the new public tap, release assets in public `dpalfery/work-hours`; no Homebrew registration or official cask submission. |
| Return recommendation, decision status, and first test-first step | Problem and goal, Q5, T1–T2 | Draft kept; first RED cases cover notarization failure and curl verification. |
| No implementation, deployment, push, visibility or settings changes; leave uncommitted | Out-of-scope boundaries | Only planning artifacts changed; all release activity below is future work. |

## Scale

Extends Packaging; no Swift or sync-service change and no data schema change.

## Decisions

| ID | Question | Answer / decision | Mitigating and supporting information | Status / approval provenance |
|---|---|---|---|---|
| D1 | Which packaging conventions apply? | Use zsh scripts in `packaging/`; verify before swap; credentials stay in Keychain. | Existing shell standard and explicit request; no signing material or notary credentials in GitHub. | Requirement — request |
| D2 | Which macOS floor applies? | Keep the bundle and cask minimum at macOS 15 (Sequoia). | Owner delegated the choice. `.macOS(.v15)` and plist `15.0` already admit 26 and 27 without artificially excluding older eligible Macs. This is a version floor, not runtime test evidence. | ANSWERED — human direction and delegated choice |
| D3 | Where do release jobs run? | Existing GitHub Actions qualifies the exact source SHA; the owner builds, signs, notarizes and publishes from their Mac; EPAM installs only. | No GitHub signing secrets, hosted signing runner, or automatic endpoint connection. | ANSWERED — human release operator and Keychain constraint |
| D4 | How does the user get the app? | GitHub Releases only: Homebrew Cask preferred, download/verify/run curl alternative. | Both consume the same version-pinned notarized ZIP. Use TLS and an independently authenticated digest for curl; no `curl` output piped to a shell. | ANSWERED — human decision |
| D5 | Which install path and grant? | Use `/Applications/Work Hours.app` for both documented channels; first launch includes a fresh Full Disk Access prompt/instructions. | Curl passes `--target /Applications` explicitly; do not change the legacy `~/Applications` default. Do not create a second copy or elevate the installer if `/Applications` isn't writable; stop for approved access. | ANSWERED — human greenfield decision; aligned path design |
| D6 | What does rollback mean? | Quit and uninstall the newly installed app; no previous version to restore. | Use the original channel to remove the bundle, without `--zap` or data deletion. Future upgrade logic is not a release requirement. | ANSWERED — human decision |
| D7 | What is published? | Tag `v<version>`; upload `WorkHours.zip` (one stapled root `Work Hours.app`), `install-release.sh`, `install.sh`, and `release.txt` together. | Manifest `key=value` lines: `commit` full SHA, `version` short version, `build` integer, `architectures` sorted common Mach-O architecture names, `sha256`, `install_release_sha256`, `install_sha256` (lowercase 64-hex). Names, exact tag and hashes pin bytes; CI provenance is recorded in release notes. | ANSWERED — design for the required shared artifact |
| Q1 | Is Tailscale required? | EPAM is on Tailscale; neither download path uses it. | Fallback only for separately approved operator access, not artifact hosting, signing, or end-user install. | ANSWERED — human decision |
| Q2 | What must the target support? | Support macOS 26 and 27; check CPU compatibility and trust assessment at release acceptance, not by probing now. | Ship only tested architecture(s); neither Swift/Xcode nor `uv` is a prebuilt install prerequisite. | ANSWERED — human support requirements |
| Q3 | Who signs, and with what identity? | The owner on their Mac, with `Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)`, team `J2UNNQ466J`, profile `workhours-notary` (`NOTARYTOOL_PROFILE` override). | Existing script defaults; Keychain only, no inline credentials. | ANSWERED — human decision |
| Q4 | Prior app or permission to preserve? | None; EPAM user grants Full Disk Access fresh and verifies it. | No name required, no TCC modification by installer. Preserve stable bundle ID and signer for later releases. | ANSWERED — human decision |
| Q5 | Which repositories host the tap and GitHub Releases? | New public `dpalfery/homebrew-work-hours` holds cask metadata only; public `dpalfery/work-hours` hosts the GitHub Releases and D7 assets. | Source visibility changed on 2026-12-31 per the owner. No separate releases repository or Homebrew registration; no repository is being created in this Draft revision. | ANSWERED — human decision 2, 2026-12-31 |

## Design harvest

| Target component | Target doc type | Section | Content to harvest |
|---|---|---|---|
| Packaging | runbook | Release eligibility and creation | Exact-commit CI, local Keychain build/sign/notarize, version-pinned GitHub Release and evidence. |
| Packaging | runbook | Brew, curl, first-launch consent and removal | Cask audit, independent script/ZIP pins, one path, Full Disk Access grant and channel-specific removal. |

## Investigation findings

Base examined: `kyber-weave-onboarding` at `e35296d`. Discovery: codegraph 3, docs 6, direct reads 11. CodeGraph served live on-disk Swift source for `Package.swift` and `FullDiskAccess.isGranted`; two packaging/CI queries did not surface `packaging/build.sh`, `packaging/install.sh`, `packaging/notarize.sh`, `.github/workflows/ci.yml`, `.github/workflows/codeql.yml` or `.kyber-weave/kyber-weave.yml`, so those six were read directly. The root README, docs index, ontology, component catalog and plan index were read for repository behavior and conventions. The indexed shell standard is Draft guidance.

- `packaging/build.sh` builds the app and bundled `hoursctl`, generates the icon and plist, and signs helper then app with hardened runtime and timestamp. It is native to its build toolchain/architecture unless changed. Version comes from `VERSION` or Git; build number uses commit count plus 100, so use full Git history and check monotonicity instead of building from a shallow checkout. The README's Apple Development alternate works for local use, not notarized distribution.
- `packaging/notarize.sh` requires a Developer ID Application signature and named Keychain profile. It writes a submit ZIP, waits, staples/validates the app and recreates `dist/WorkHours.zip`. Today the submit ZIP occupies the final filename before success; the release must not hand it off on failure. Its missing-profile example shows an inline password argument; replace with safe out-of-band provisioning guidance, not a credential-bearing command.
- `packaging/install.sh` verifies source, stage and installed bundle, stages beside `~/Applications/Work Hours.app` by default, quits the current process and leaves Application Support alone. It restores on explicit verification failure, but its interrupt trap only restores when destination is absent, and its temporary backup is deleted before launch. It does not enforce approved identity, notarization or functional Full Disk Access. The app's own check can read a protected source without printing user data; no protected source available is inconclusive, not a successful grant check.
- `.github/workflows/ci.yml` builds/tests Swift and parses packaging shell on macOS, runs Python checks on Linux, and aggregates Swift, server, gitleaks, Semgrep and Bandit. `uv` is a test/CI dependency, not an app-install dependency. CodeQL is a separate analysis workflow with a documented licensing/visibility caveat; the YAML itself still declares triggers, so do not infer active availability or change settings. Host gates include Swift build/test, Python unittest and shell syntax; `shell-dev` task syntax uses Bash, which is not runtime proof for zsh. The currently declared `zsh -n` command passes several paths to one shell invocation; add explicit per-file syntax checks to task evidence.
- The initial EPAM lookup missed; the human has since confirmed Tailscale and a greenfield install. `docs/sync-api.md` describes Tailscale for sync, not release delivery. The Homebrew/GitHub Releases lookup returned no usable repository guidance. Revision discovery: codegraph 1, docs 2, direct reads 0 before the edit; no target probe.
- Read-only research confirmed third-party `Casks/` layout, `depends_on macos: :sequoia`, default `/Applications`, and audit/livecheck behavior against the [Tap guide](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap), [Cask Cookbook](https://docs.brew.sh/Cask-Cookbook), [brew manpage](https://docs.brew.sh/Manpage), and [livecheck guide](https://docs.brew.sh/Brew-Livecheck). Recheck against the installed Homebrew release before publishing.

## Proposed release flow

1. **GitHub Actions — qualify source.** Require a green `CI Summary` for a trusted, approved `main` commit with precisely the intended full SHA (run ID/attempt and head SHA recorded); no PR merge-head substitution or release from the draft branch. Use existing CI only. GitHub neither holds signing/target credentials nor initiates transfer or install.
2. **Owner's Mac — prepare.** Use a clean full-history checkout of that SHA and `packaging/release.sh --commit <full-sha> --output <new-private-dir>`. Sign with Q3; verify both binaries, their architecture, bundle ID, Developer ID and designated requirement; record version/build. Require explicit Apple acceptance, staple, validate, then form the distributable ZIP. Assemble D7 only on success.
3. **GitHub Release — public source repository.** Publish D7 on `dpalfery/work-hours` using the exact `v<version>` asset URL, not `latest`. The tap hosts metadata only. Review the allowlisted D7 payload for public disclosure, including any embedded configuration; exclude local data and all credentials. Record qualifying source SHA/CI run and hashes. Verify uploaded bytes before advancing the cask. Do not replace tag assets in place after distribution; publish a new version for corrections. No Tailscale; only the operator's Mac needs the signing Keychain.
4. **Homebrew Cask — preferred.** In `dpalfery/homebrew-work-hours`, add `Casks/work-hours.rb` (`cask "work-hours"`) with `version`, fixed ZIP `sha256`, versioned `url` on `dpalfery/work-hours` Releases, `name`, `desc`, `homepage` (public source page), `app "Work Hours.app"`, `depends_on macos: :sequoia`, and `livecheck` for stable `v<version>` tags using the source Git URL and Git strategy. Cut a release for every matching stable tag; if tag/release parity cannot be maintained, use a GitHub Releases strategy and test it. Include a narrowly scoped optional `zap` stanza (only explicitly reviewed Work Hours files; never use it for rollback). Run `brew audit --new --cask dpalfery/work-hours/work-hours` and `brew livecheck --cask dpalfery/work-hours/work-hours`, plus disposable install and uninstall. There is no central third-party tap registry, registration, or Homebrew approval: create and populate the tap repo, then `brew tap dpalfery/work-hours` clones `https://github.com/dpalfery/homebrew-work-hours` and `brew install --cask work-hours` installs the cask. Submission to official `Homebrew/homebrew-cask` is a different process and is not planned. `/Applications` is the documented appdir; do not override to a second location. Keep quarantine and require normal Gatekeeper/signature acceptance on launch. If brew already manages an install, do not lay a curl copy over it.
5. **Curl — no Homebrew required.** Download exact-tag `install-release.sh` via HTTPS into a new private directory. Get the expected SHA-256 of both scripts and the ZIP from an independently authenticated operator source (e.g. reviewed digest pins in the approved tap at a known commit); same-download checksum files alone do not authenticate. Check the bootstrap script's SHA-256 **before running** it. Then run `zsh <verified-script> --release-url <approved-exact-tag-base-url> --zip-sha256 <trusted-zip-digest> --installer-sha256 <trusted-install.sh-digest>`. The script downloads both fixed-name assets, verifies both hashes, extracts into scratch, checks `codesign --verify --strict` on app and helper, pins bundle ID and Developer ID team, and requires Gatekeeper's accepted Notarized Developer ID assessment. It calls verified `install.sh --first-release --source <extracted-app> --target /Applications --no-start`, then confirms the same installed trust. No pipe-to-shell, removal of quarantine, admin escalation or TCC change. Refuse unexpected redirects outside approved HTTPS GitHub service/asset endpoints, failed/partial downloads, incompatible CPU, unapproved policy, and existing destination. Only one channel per machine.
6. **First launch and rollback.** The EPAM user opens the installed app in the GUI. In the app's setup prompt, follow the Full Disk Access instructions and grant permission in System Settings (or approved management flow); relaunch if prompted. Check menu bar, expected version and the app's Full Disk Access indicator plus an approved protected-source read; record only pass/fail, not source details. If first-install verification fails, remove only the candidate bundle: quit, then `brew uninstall --cask <tap>/work-hours` for brew (no `--zap`), or remove only `/Applications/Work Hours.app` for curl. Keep Application Support/Keychain untouched; the user may remove the now-unused Full Disk Access entry through System Settings. No previous version to restore. Tailscale is a fallback only for approved operator access, not required for installation or verification.

## Test contract (development-mode: test-first)

| Task | Test project or file | Runner command | Observable behavior | RED evidence required | GREEN acceptance |
|---|---|---|---|---|---|
| T1 | `packaging/test-release.sh`: `publishes_only_stapled_artifact`, `refuses_unqualified_inputs`, `leaves_no_artifact_on_failure` | `zsh packaging/test-release.sh` | Scratch checkout and external-tool doubles: clean exact commit, correct identity and accepted notarization yield D7 with recomputed hashes. Missing/invalid flags, mismatched/dirty checkout, existing output, wrong identity, missing profile, rejected/not completed notarization and failed staple exit nonzero with phase diagnostics and no publishable new output. | Rejected notarization or failed staple leaves a final-name ZIP today; packaging entry point absent. | Same assertions pass. No real signing key or Apple service in fixtures. |
| T2 | `packaging/test-install-release.sh`: `installs_verified_assets`, `rejects_untrusted_downloads`, `rejects_invalid_bundle`, `refuses_existing_app`, `cleans_failed_first_install`, `preserves_legacy_install` | `zsh packaging/test-install-release.sh` | Scratch target, no live process signals: valid exact-tag assets reach installer only after checks; missing/malformed pins or URL, wrong host/redirect, partial transfer, digest mismatch for ZIP or script, invalid ZIP layout, unsupported architecture, invalid signature/ID/team/helper and failed notarized assessment each fail with phase diagnostic before destination mutation. Existing destination is never changed; failed post-copy verification/catchable interruption removes only the new bundle. Legacy default and `--no-start` still work under doubles. | Downloader absent; existing installer has no first-release trust/refusal mode. | Same tests pass; simulated app data untouched. Fresh grant is verified only in owner-run acceptance. |

## Tasks

Unapproved tasks; no source changes in this dispatch. First, after plan approval, write the failing zsh cases for rejected notarization/failed stapling in T1 and release-asset verification in T2, before changing production scripts.

### T1: Produce a release from a qualified checkout

- **Objective:** Make a trusted local Keychain build yield one identifiable payload or no new published release.
- **Capabilities:** macOS zsh packaging, Developer ID signing and Apple notarization, shell regression checks.
- **Difficulty:** hard
- **Technology:** shell
- **Session:** `release-preparation`
- **Depends on:** none
- **Files:**
  - `packaging/release.sh`: new entry point `--commit <full-sha> --output <new-private-dir>`; accept equals forms, require both options, call existing `build.sh` and `notarize.sh`, copy versioned installer scripts and emit D7. Run integrated acceptance with T2's real scripts; T1 regression tests use placeholder script fixtures until T2 lands.
  - `packaging/notarize.sh`: submit/staple/publish sequence and profile-preflight guidance; keep existing CLI and successful standalone output filename.
  - `packaging/test-release.sh`: named Test contract cases as small zsh checks, scratch paths and boundary doubles only, no new framework.
- **Commands:**
  - `kyber-weave review gates . --agent dev-hard --task T1 --red`
  - `kyber-weave review gates . --agent dev-hard --task T1`
- **Failure mode:** Sharing an unstapled submit ZIP or a previous output after rejection mislabels it as a notarized release.
- **Mitigation:**
  - Require a clean, non-shallow checkout and exact expected SHA; retain evidence of CI qualification outside the script (no CI token).
  - Reuse existing build entry point; verify expected Developer ID team, ID, designated requirement and helper, and measure bundle version/build and architecture. Verify signing before and after stapling.
  - Keep submission and final ZIPs separate; check explicit notary acceptance, then staple, validate and recreate the distributable. Reject non-Developer-ID input; profile setup is owner-managed, with no password passed on the command line or logged.
  - Assemble the release in a private same-parent stage and publish to the new output directory only after all checks and digest generation. Use a fresh checkout and serialize preparation per checkout (the legacy build writes fixed paths in `dist/`). Never report partial output as releasable.
- **Acceptance:** D7 matches the actual ZIP, clean repeat builds preserve the designated requirement, and no negative path creates a consumable new release. A genuine signing/notary run is separate owner-operated evidence.

### T2: Verify GitHub Release assets and install a fresh copy

- **Objective:** Download, authenticate and install a fresh release without changing ordinary developer install behavior.
- **Capabilities:** macOS zsh, secure HTTPS downloads, signature/Gatekeeper checks and shell regression tests.
- **Difficulty:** hard
- **Technology:** shell
- **Session:** `release-installation`
- **Depends on:** none for implementation; consumes D7. Cross-boundary acceptance uses T1's real published-layout output, not a hand-built fixture.
- **Files:**
  - `packaging/install-release.sh`: D7 release downloader; flags `--release-url`, `--zip-sha256`, `--installer-sha256`, required, with equals forms; require approved GitHub version-tag HTTPS URL and exact fixed asset names. Pins supplied by the verified caller; never source or execute `release.txt`.
  - `packaging/install.sh`: add `--first-release` mode to usage and parser; reuse `--source`, `--target`, `--no-start`, same-volume stage and strict verification; fail closed when installed destination already exists, including a dangling symlink. Legacy behavior stays default.
  - `packaging/test-install-release.sh`: named Test contract cases with scratch target and external-tool doubles, not live apps or TCC manipulation.
- **Commands:**
  - `kyber-weave review gates . --agent dev-hard --task T2 --red`
  - `kyber-weave review gates . --agent dev-hard --task T2`
- **Failure mode:** An unverified script can execute arbitrary code, or an interrupted first install can leave an unvalidated app in `/Applications`.
- **Mitigation:**
  - Verify bootstrap out of band, then pin the ZIP and installer script bytes before extracting/executing. Use private scratch, validate archive paths/layout before unpacking, accept only complete HTTPS downloads from approved GitHub hosts, and validate target architecture.
  - Require strict bundle/helper signature, `com.dpalfery.workhours`, Apple Developer ID Application team `J2UNNQ466J`, and accepted Notarized Developer ID assessment before installation and on the installed bundle; never disable Gatekeeper.
  - Stage on destination volume, lock first-release installs per target and publish only if destination absent without overwriting a concurrently created copy. Refuse an existing or ambiguous target; never stop or delete a prior copy. After a catchable failure, remove only the new uncommitted app/staging owned by this attempt; an uncatchable interruption calls for operator inspection, not automatic deletion.
  - Preserve legacy options and behavior outside first-release mode; operational uninstall removes only the new bundle, not app data, credentials or TCC state.
- **Acceptance:** Trusted ZIP and installer only; no execution on either hash mismatch, and no installation on signature/identity/policy failure. Verified first release activates at `/Applications/Work Hours.app` without clobbering any prior path; legacy `~/Applications` default stays unchanged.

## Dependency graph

Plan approval → T1 and T2 may execute independently, starting with both RED cases → integrated packaged-artifact verification → review and docs closeout. The owner-operated release path is to publish D7 on the source repository, verify downloads and hashes, audit and publish the tap metadata, then smoke first install. The external Ruby cask belongs in the approved tap (outside this repo's declared technologies/worker scope), not in a Swift/shell task or this Draft's file changes.

## Risks

- Managed security policy, missing write access/tooling or unsupported architecture → stop rather than escalate privileges, install a toolchain, or bypass Gatekeeper.
- Public releases are visible beyond EPAM → review the exact asset allowlist and embedded configuration before upload; keep the tap metadata-only.
- Notary outage or rejected result → publish nothing. Unexpected installed behavior → remove the new app using its install channel without zapping user data.

## Out-of-scope boundaries

- This dispatch is planning only: do not sign, transfer, deploy, probe, change settings/visibility, commit, or push.
- No GitHub-hosted signing credentials, self-hosted runner, source visibility changes, SSH enablement, firewall/MDM/Tailscale or sync-service changes, target build or source clone, or existing-install upgrade. Source hosting is already public; tap creation and publication are future owner operations, not tasks in this checkout.
- PR note: `.kyber-weave/kyber-weave.yml`, `.github/workflows/ci.yml` — existing Bash task parsing and multi-file zsh syntax limitations are compensated by focused checks here; changing host gating/CI configuration is outside this release path.
- PR note: EPAM Full Disk Access — developer tests and CodeSign cannot prove the first grant works. Owner-run GUI smoke is required before calling deployment good.

## Verification gates

- Developer proof: task-gate RED/GREEN and the same focused runner after each relevant fix. Also parse each edited script independently with `zsh -n`: `release.sh`, `notarize.sh`, `install-release.sh`, `install.sh`, `test-release.sh` and `test-install-release.sh` under `packaging/`.
- Existing `CI Summary` must be green on the exact release commit. Review uses repository-declared Swift build/test, Python unittest and shell checks. No CodeQL setting changes or assumed license.
- Owner-run release evidence: exact CI run/SHA, Developer ID/designated requirement, bundle ID, architecture/version/build, Apple acceptance and validated staple, matching downloaded hashes. Validate D7 through both channels on representative macOS 26 and 27 systems before declaring tested support and record CPU architecture. Verify normal Gatekeeper acceptance, `codesign --verify --strict` on installed app and helper, fresh GUI/FDA smoke and uninstall without deleting app data. If a platform or architecture cannot be tested, record the gap instead of claiming support evidence.

## Review

Review this Draft before approving implementation. For implementation review, follow root `AGENTS.md`: `kw-reviewer` under `kw-code-skeptic` guidance before a pull request; the automatic council is off. Ask review to challenge notarization success, trust of remote scripts and ZIP provenance, interrupted first install, and the limits of Full Disk Access evidence.

## docs-dev closeout

Harvest the approved workflow into a governed Packaging runbook using the two Design harvest rows, link it from canonical docs, and update stale distribution guidance in the root README. Preserve the approved trust contract and rollback evidence, but leave endpoints, accounts, credentials and user data out of documentation. Record unresolved PR notes in closeout and archive only after verified delivery work is closed.
