---
id: plans/2026-12-31-epam-release-pipeline
title: Release Work Hours to the EPAM Mac
doc-type: plan
status: archived
component: Packaging
owner: 'dave'
last-reviewed: 2026-12-31
development-mode: test-first
documentation-impact: extends-component
impact-components:
  - Packaging
---

# Release Work Hours to the EPAM Mac

**Status: Archived, 2026-12-31.**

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
| Use repository evidence or human answers only for EPAM | Q1–Q4, EPAM deployment questions | Unknowns recorded, no host probe, and owner-provided CPU required before publication. |
| Support macOS 26 and 27; choose cask floor | D2, Q2 | Cask matches declared 15 floor; smoke on 26 and 27 before claiming tested support. |
| Repeatable signed/notarized GitHub release; prefer brew with verified curl alternative | Proposed release flow, D4, D7, T1–T2 | Shared ZIP, explicit cask fields and audit, downloaded scripts and artifact verified before execution or install. |
| Preserve zsh, Keychain-only credentials, verify before activation, bundle identity | D1, Q3, T1–T2 | Keychain stays on operator Mac; strict checks on app and helper. |
| Greenfield install, new FDA grant, uninstall-only rollback; align target directories | D5–D6, Q4, Proposed release flow | One installed copy, GitHub-only distribution, owner smoke and non-destructive channel-specific removal. |
| Draft, owner `dave`, register in plans index; use indexed discovery first | Frontmatter, `docs/plans/README.md`, Investigation findings | Governed Draft and index row; discovery trail and local docs checks. |
| Record Q5, distinguish repository roles, and explain tap registration | Q5, Proposed release flow | Hosting decision closed; cask metadata in the new public tap, release assets in public `dpalfery/work-hours`; no Homebrew registration or official cask submission. |
| Return recommendation, decision status, and first test-first step | Problem and goal, Q5, T1–T2 | Draft kept; first RED cases cover notarization failure and curl verification. |
| No implementation, deployment, push, visibility or settings changes; leave uncommitted | Out-of-scope boundaries | Only planning artifacts changed; all release activity below is future work. |

## Scale

Extends Packaging; one internal Swift packaging operation in the existing `hoursctl` helper, with no normal CLI/UI or sync-service behavior change and no schema change.

## Decisions

| ID | Question | Answer / decision | Mitigating and supporting information | Status / approval provenance |
|---|---|---|---|---|
| D1 | Which packaging conventions apply? | Use zsh scripts in `packaging/`; verify before swap; credentials stay in Keychain. | Existing shell standard and explicit request; no signing material or notary credentials in GitHub. | Requirement — request |
| D2 | Which macOS floor applies? | Keep the bundle and cask minimum at macOS 15 (Sequoia). | Owner delegated the choice. `.macOS(.v15)` and plist `15.0` already admit 26 and 27 without artificially excluding older eligible Macs. This is a version floor, not runtime test evidence. | ANSWERED — human direction and delegated choice |
| D3 | Where do release jobs run? | Existing GitHub Actions qualifies the exact source SHA; the owner builds, signs, notarizes and publishes from their Mac; EPAM installs only. | No GitHub signing secrets, hosted signing runner, or automatic endpoint connection. | ANSWERED — human release operator and Keychain constraint |
| D4 | How does the user get the app? | GitHub Releases only: Homebrew Cask preferred, download/verify/run curl alternative. | Both consume the same version-pinned notarized ZIP. Use TLS and an independently authenticated digest for curl; no `curl` output piped to a shell. | ANSWERED — human decision |
| D5 | Which install path and grant? | Use `/Applications/Work Hours.app` for both documented channels; first launch includes a fresh Full Disk Access prompt/instructions. | Curl passes `--target /Applications` explicitly; do not change the legacy `~/Applications` default. Do not create a second copy or elevate the installer if `/Applications` isn't writable; stop for approved access. | ANSWERED — human greenfield decision; aligned path design |
| D6 | What does rollback mean? | Quit and uninstall the newly installed app; no previous version to restore. | Use the original channel to remove the bundle, without `--zap` or data deletion. Future upgrade logic is not a release requirement. | ANSWERED — human decision |
| D7 | What is published? | Tag `v<version>` at the qualified SHA; upload `WorkHours.zip` (one stapled root `Work Hours.app`), `install-release.sh`, `install.sh`, and `release.txt` together. | Manifest `key=value` fields: `commit` full SHA, `version` `MAJOR.MINOR.PATCH`, `build` integer, `architectures` sorted common Mach-O architecture names, `sha256`, `install_release_sha256`, `install_sha256` (lowercase 64-hex). CI provenance goes in release notes; this manifest is metadata, not curl's trust root. | ANSWERED — shared artifact design |
| D8 | How are release identity and order enforced? | Require committed `VERSION`, expected version, `CFBundleShortVersionString`, tag and cask version to agree; build must exceed the highest prior distributed `CFBundleVersion` for this bundle ID. | Operator supplies the highest prior build from release records (inspect the prior signed bundle for legacy releases with no manifest; `0` only if no prior distribution is verified). Non-shallow history is required; fail closed when the baseline is unknown. `release.sh` checks local tag conflicts; the operator creates/publishes the tag from the exact SHA only after prep succeeds and rechecks the remote tag, dereferencing annotated tags. Never retag an existing release. | ANSWERED — safety design, owner approval is the final plan gate |
| D9 | What authenticates curl before any downloaded code runs? | Release operator supplies the exact tag and all three SHA-256 pins in a separately authenticated, verified-sender message from the known owner; the installer refuses absent pins. | The operator sends immutable literals from the independently qualified local output after verifying the uploaded bytes; never derive pins from the target's GitHub download, a release page, or mutable tap HEAD. No new signing service or credential. | ANSWERED — trust design for the required verified curl path |
| D10 | What counts as Full Disk Access evidence? | Verify the fresh consent entry in System Settings and do a non-sensitive GUI smoke in a clean synthetic-use account/fixture Mac; do not test protected reads on real data. | The app indicator is heuristic. One readable path plus missing paths reports true; a refusal or all missing reports false. Neither a green indicator nor fixture checks prove access to all real sources. The repository's hard privacy rule wins if any requested proof would require real data. | ANSWERED — request and `docs/rules/never-touch-real-user-data.md` |
| D11 | What may Homebrew zap? | Include only `zap trash: "~/Library/Preferences/com.dpalfery.workhours.plist"`. | Explicit opt-in removes only the bundle-ID preference file; no application database, Application Support, caches shared with other apps, Keychain, or TCC. Test rollback without `--zap`; verify stanza semantics from metadata, not by deleting live preferences. | ANSWERED — requested cask stanza, narrowest identified scope |
| D12 | Where do executable zsh checks run? | Require focused, per-file zsh syntax/runtime evidence in the checkout and re-run it on the qualified release SHA locally. | Existing CI Summary qualifies only its declared checks. Do not add CI/host configuration to compensate: existing CI is unchanged, and the request does not need a new CI step. | ANSWERED — required local proof, existing CI unchanged |
| D13 | How does first install publish without clobber? | The verified staged `Contents/Helpers/hoursctl` accepts an internal `--packaging-exclusive-rename <source> <destination>` mode using Darwin `renamex_np` with `RENAME_EXCL`. Exit `0` on rename, `3` on destination conflict, `2` on invalid invocation, `1` on other OS/volume failures; no fallback. | Stock macOS `mv -n` is check-then-rename; a lock would not cover other channels. Reuse the already signed, bundled helper so the endpoint needs no new binary, service, dependency or compiler. | ANSWERED — failure-safe packaging design |
| Q1 | Is Tailscale required? | EPAM is on Tailscale; neither download path uses it. | Fallback only for separately approved operator access, not artifact hosting, signing, or end-user install. | ANSWERED — human decision |
| Q2 | What must the target support? | Support macOS 26 and 27; require owner confirmation of EPAM CPU before publishing for EPAM. | Confirm that both signed binaries carry the target slice; no Rosetta assumption. Neither Swift/Xcode nor `uv` is a prebuilt install prerequisite. Deployment facts below are separate from the design approval. | ANSWERED — human support requirements |
| Q3 | Who signs, and with what identity? | The owner on their Mac, with `Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)`, team `J2UNNQ466J`, profile `workhours-notary` (`NOTARYTOOL_PROFILE` override). | Existing script defaults; Keychain only, no inline credentials. | ANSWERED — human decision |
| Q4 | Prior app or permission to preserve? | None; EPAM user grants Full Disk Access fresh and verifies it. | No name required, no TCC modification by installer. Preserve stable bundle ID and signer for later releases. | ANSWERED — human decision |
| Q5 | Which repositories host the tap and GitHub Releases? | New public `dpalfery/homebrew-work-hours` holds cask metadata only; public `dpalfery/work-hours` hosts the GitHub Releases and D7 assets. | Source visibility changed on 2026-12-31 per the owner. No separate releases repository or Homebrew registration; no repository is being created in this Draft revision. | ANSWERED — human decision 2, 2026-12-31 |
| AP1 | Approve and execute | Approved for execution as planned. | Recorded by the finalize step, which changed no task, file scope, test row or command. | ANSWERED: owner approval, Owner said 'run it' after Q1-Q5 closed and plan review revision returned PLAN_READY; approve and execute., 2026-12-31 |

## EPAM deployment questions

The owner answers from existing knowledge or an approved inventory; no remote probing. These are operational facts, not open software-design decisions or a reopening of Q5.

| Open fact | When needed |
|---|---|
| EPAM CPU architecture (`arm64` or `x86_64`) | Before publication for EPAM. Build on a matching operator toolchain or use a build with a verified compatible slice in every shipped executable; otherwise hold the release. |
| Actual EPAM macOS version | Before installation; support targets 26 and 27 but the installed version is not known. |
| EPAM host identifier and approved operator-access method | Only if a separately approved fallback is needed; Tailscale presence is confirmed, access is not inferred. |
| Xcode and `uv` presence | Unknown and not needed on EPAM; the installed app is prebuilt. |

## Design harvest

| Target component | Target doc type | Section | Content to harvest |
|---|---|---|---|
| Packaging | runbook | Release eligibility and creation | Exact-commit CI, local Keychain build/sign/notarize, version-pinned GitHub Release and evidence. |
| Packaging | runbook | Brew, curl, first-launch consent and removal | Cask audit, independent script/ZIP pins, one path, Full Disk Access grant and channel-specific removal. |
| Packaging | coding-standard | Shell layout, testing and commands | Refresh the existing shell standard in place to name the new packaging entry points and per-file zsh syntax and focused test commands; no standards migration. |

## Investigation findings

Base examined: `kyber-weave-onboarding` at `e35296d`. Discovery: codegraph 3, docs 6, direct reads 11. CodeGraph served live on-disk Swift source for `Package.swift` and `FullDiskAccess.isGranted`; two packaging/CI queries did not surface `packaging/build.sh`, `packaging/install.sh`, `packaging/notarize.sh`, `.github/workflows/ci.yml`, `.github/workflows/codeql.yml` or `.kyber-weave/kyber-weave.yml`, so those six were read directly. The root README, docs index, ontology, component catalog and plan index were read for repository behavior and conventions. The indexed shell standard is Draft guidance.

- `packaging/build.sh` builds the app and bundled `hoursctl`, generates the icon and plist, and signs helper then app with hardened runtime and timestamp. It is native to its build toolchain/architecture unless changed. Version comes from `VERSION` or Git; build number uses commit count plus 100, so use full Git history and check monotonicity instead of building from a shallow checkout. The README's Apple Development alternate works for local use, not notarized distribution.
- `packaging/notarize.sh` requires a Developer ID Application signature and named Keychain profile. It writes a submit ZIP, waits, staples/validates the app and recreates `dist/WorkHours.zip`. Today the submit ZIP occupies the final filename before success; the release must not hand it off on failure. Its missing-profile example shows an inline password argument; replace with safe out-of-band provisioning guidance, not a credential-bearing command.
- `packaging/install.sh` verifies source, stage and installed bundle, stages beside `~/Applications/Work Hours.app` by default, quits the current process and leaves Application Support alone. It restores on explicit verification failure, but its interrupt trap only restores when destination is absent, and its temporary backup is deleted before launch. It does not enforce approved identity, notarization or functional Full Disk Access. `FullDiskAccess.isGranted` and `MacUsageReaderTests.FullDiskAccessTests` show that a readable protected fixture with other paths missing passes, a refusal fails, and an empty home fails. None of these observations is proof of all-files access on EPAM.
- `.github/workflows/ci.yml` builds/tests Swift and parses packaging shell on macOS, runs Python checks on Linux, and aggregates Swift, server, gitleaks, Semgrep and Bandit. `uv` is a test/CI dependency, not an app-install dependency. CodeQL is a separate analysis workflow with a documented licensing/visibility caveat; the YAML itself still declares triggers, so do not infer active availability or change settings. Host gates include Swift build/test, Python unittest and shell syntax; `shell-dev` task syntax uses Bash, which is not runtime proof for zsh. The currently declared `zsh -n` command passes several paths to one shell invocation; add explicit per-file syntax checks to task evidence.
- The initial EPAM lookup missed; the human has since confirmed Tailscale and a greenfield install. `docs/sync-api.md` describes Tailscale for sync, not release delivery. The Homebrew/GitHub Releases lookup returned no usable repository guidance. Revision discovery: codegraph 1, docs 2, direct reads 0 before the edit; no target probe.
- Read-only research confirmed third-party `Casks/` layout, `depends_on macos: :sequoia`, default `/Applications`, and audit/livecheck behavior against the [Tap guide](https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap), [Cask Cookbook](https://docs.brew.sh/Cask-Cookbook), [brew manpage](https://docs.brew.sh/Manpage), and [livecheck guide](https://docs.brew.sh/Brew-Livecheck). Recheck against the installed Homebrew release before publishing.

### Review evidence

- Review revision examined `kyber-weave-onboarding` at `ba1a5f8` plus the current checkout: codegraph 4 (three MCP calls and one CLI), docs 4, direct reads 10 (including two targeted searches). CodeGraph had no branch/revision header but served live Swift source and did not surface the three shell files or the FDA test body; those four were read directly. The plan/index and two unindexed gate/workflow files were read to verify review evidence. Targeted searches confirmed the preferences scope and bundled signed helper path; no EPAM access. [Apple's `mv` source](https://raw.githubusercontent.com/apple-oss-distributions/file_cmds/file_cmds-479/mv/mv.c) checks and then calls ordinary `rename`; [Darwin `RENAME_EXCL`](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/rename.2) instead fails atomically on conflict, or fails if unsupported by the volume.

## Proposed release flow

1. **GitHub Actions — qualify source.** Require a green `CI Summary` for a trusted, approved `main` commit with precisely the intended full SHA (run ID/attempt and head SHA recorded); no PR merge-head substitution or release from the draft branch. Use existing CI only. GitHub neither holds signing/target credentials nor initiates transfer or install.
2. **Owner's Mac — prepare.** Use a fresh, clean full-history checkout and run the focused zsh verification gates on that SHA. Obtain the EPAM CPU and prior build baseline, then run `packaging/release.sh --commit <full-sha> --version <MAJOR.MINOR.PATCH> --previous-build <integer> --target-arch <arm64-or-x86_64> --output <new-private-dir>`. Sign with Q3; verify both binaries, their required architecture, bundle ID, Developer ID and designated requirement; validate D8. Require explicit Apple acceptance, staple, validate, then form the distributable ZIP. Assemble D7 only on success.
3. **GitHub Release — public source repository.** Only after successful preparation, the owner creates `git tag -a "v$version" "$qualified_sha" -m "Work Hours $version"` if the tag does not already exist, or verifies the existing tag resolves to that SHA. Verify the remote tag resolves to the same SHA and verify the actual bundle/manifest versions before publishing `dpalfery/work-hours` D7 assets under the exact tag, not `latest`. Review the allowlisted payload for disclosure (including embedded configuration), exclude local data and credentials, and record the source SHA/CI run and hashes. Compare the uploaded bytes to the local pins, then send the authenticated D9 handoff and advance cask metadata. Do not replace distributed assets or retag; publish a new version for corrections. Neither channel needs Tailscale or the signing Keychain at install time.
4. **Homebrew Cask — preferred.** The release owner creates and maintains `Casks/work-hours.rb` (`cask "work-hours"`) in `dpalfery/homebrew-work-hours`. It requires `version` (exact D8 version), fixed ZIP `sha256`, version-tagged `url` on source Releases, `name`, `desc`, `homepage` (public source page), `app "Work Hours.app"`, `depends_on macos: :sequoia`, D11's exact `zap`, and `livecheck` using GitHub Releases and matching stable `vMAJOR.MINOR.PATCH` releases. Owner test evidence is required before declaring the brew path available. No third-party tap registry, registration or Homebrew approval: `brew tap dpalfery/work-hours` clones `https://github.com/dpalfery/homebrew-work-hours`, then `brew install --cask work-hours`. Official Homebrew cask submission is not planned. Use `/Applications`, keep quarantine, require normal Gatekeeper acceptance, and do not place a curl copy over a brew-managed app.
5. **Curl — no Homebrew required.** After verifying the D9 sender and literal pins, use the reviewed copyable zsh recipe in T2, not code supplied by the GitHub download. Its first network request, with a private `$scratch` and validated version `$tag`, is:

   ```zsh
   /usr/bin/curl -q --silent --show-error --fail --proto '=https' \
     --output "$scratch/install-release.sh" --write-out '%{http_code}\n%{redirect_url}\n' \
     "https://github.com/dpalfery/work-hours/releases/download/$tag/install-release.sh"
   ```

   Do not auto-follow redirects. Accept a complete HTTP 200, or manually follow one 302 with HTTPS, exact host `release-assets.githubusercontent.com`, no credentials or non-default port, and final HTTP 200; fail closed otherwise. Do not echo signed redirect URLs. Compare `/usr/bin/shasum -a 256` against the authenticated bootstrap pin before running `zsh "$scratch/install-release.sh" --release-url "https://github.com/dpalfery/work-hours/releases/download/$tag" --zip-sha256 "$zip_sha" --installer-sha256 "$installer_sha"`. The bootstrap applies the same redirect policy and verifies the ZIP and installer hashes before extraction or invocation, then verifies layout, CPU, app/helper `codesign --verify --strict`, bundle ID, signing team and notarized assessment. It invokes only the verified `install.sh --first-release --source <extracted-app> --target /Applications --no-start`. No pipe-to-shell, removing quarantine, admin escalation, TCC changes, or second install channel.
6. **First launch and rollback.** See D10 and the owner checklist. Grant Full Disk Access fresh through the app prompt and System Settings (or approved management flow); stable bundle ID and signer establish continuity for later updates, not a pre-existing EPAM grant. For rollback quit, then run `brew uninstall --cask dpalfery/work-hours/work-hours` (no `--zap`) or remove only the confirmed curl-installed `/Applications/Work Hours.app`. Preserve all app data and credentials; the user may remove the unused Full Disk Access entry through System Settings. No previous version to restore.

## Test contract (development-mode: test-first)

| Task | Test project or file | Runner command | Observable behavior | RED evidence required | GREEN acceptance |
|---|---|---|---|---|---|
| T1 | `packaging/test-release.sh`: `publishes_only_stapled_artifact`, `refuses_unqualified_inputs`, `rejects_release_identity_mismatch`, `leaves_no_artifact_on_failure` | `zsh packaging/test-release.sh` | Per-file zsh syntax for T1 files. Scratch checkout and boundary doubles: valid flags (including equals forms), matching committed `VERSION`, exact SHA, required CPU and higher build yield D7 with recomputed hashes. Missing/invalid flags, dirty/shallow checkout, stale `VERSION`, wrong existing tag, bundle version mismatch, old commit/build at or below baseline, missing architecture, existing output, wrong signer, missing profile, rejected or failed submit, failed staple, failed validation and failed final archive exit nonzero with phase diagnostics. In each notarization failure preseed a stale final ZIP and assert no final ZIP, submission ZIP or publishable new output remains; include direct `notarize.sh` invocation. | Existing notarization can leave the pre-staple ZIP; release identity and readiness gate absent. | Same cases pass, without real signing/Apple services; success ZIP contains the stapled fixture app. |
| T2 | `packaging/test-install-release.sh`: `installs_verified_assets`, `rejects_untrusted_bootstrap`, `rejects_untrusted_downloads`, `rejects_invalid_bundle`, `refuses_existing_app`, `refuses_destination_created_during_publish`, `cleans_failed_first_install`, `preserves_legacy_install` | `zsh packaging/test-install-release.sh` | Per-file zsh syntax for T2 files. Execute the checked-in recipe and test the direct HTTPS or approved single redirect path, missing/malformed bootstrap pin (no request), bootstrap mismatch/unsafe redirect (no execution), extra hop, truncated response, installer/ZIP mismatch, invalid URL/ZIP/CPU/signature/ID/team/helper or failed notarized assessment (no destination mutation). Scratch install confirms existing app/dangling symlink and a concurrently created destination are neither overwritten, nested into nor deleted. Stage failure or prepublication interruption removes only attempt-owned scratch; postpublication verification failure reports the bundle for owner inspection. Legacy default and `--no-start` stay functional under doubles. | Recipe/downloader absent; legacy installer lacks exclusive first-release mode. | Same cases pass, including real native no-clobber integration and untouched synthetic app data. |
| T3 | `Tests/HoursAppTests/ExclusiveInstallRenameTests.swift`: `HoursAppTests.ExclusiveInstallRenameTests` | `swift test --filter HoursAppTests.ExclusiveInstallRenameTests` | Swift Testing, temporary sibling destination: `publishesBundleWhenAbsent`, `refusesExistingBundleAndDanglingSymlink`, `rejectsInvalidOperandsAndMissingSource`. Confirm `0/3/2/1` respectively for success, conflict, usage and OS failures; existing content/links and source survive conflicts, and no copies nest. | Internal rename handler is absent. | Same assertions pass on local macOS with no compiler or tooling needed at installation. |

## Tasks

Unapproved tasks; no source changes in this dispatch. First, after plan approval, write the failing zsh cases for rejected notarization/failed stapling in T1, then the release-asset verification cases as T2 starts, before changing their production scripts. T3's native operation can be developed alongside T1.

### T1: Produce a release from a qualified checkout

- **Objective:** Make a trusted local Keychain build yield one identifiable payload or no new published release.
- **Capabilities:** macOS zsh packaging, Developer ID signing and Apple notarization, shell regression checks.
- **Difficulty:** hard
- **Technology:** shell
- **Session:** `release-preparation`
- **Depends on:** none
- **Files:**
  - `packaging/release.sh`: new entry point with five required flags from flow step 2, including equals forms; validate D7/D8 without creating or moving tags or calling GitHub; reuse `build.sh` and `notarize.sh`, copy the installers and emit D7. T1 tests use stand-ins; focused integration after T2 uses the real script bytes and D7 layout from this entry point with Apple/GitHub doubles.
  - `packaging/notarize.sh`: submit/staple/publish sequence and profile-preflight guidance; keep existing CLI and successful standalone output filename.
  - `packaging/test-release.sh`: named Test contract cases as small zsh checks, scratch paths and boundary doubles only, no new framework.
- **Commands:**
  - `kyber-weave review gates . --agent dev-hard --task T1 --red`
  - `kyber-weave review gates . --agent dev-hard --task T1`
- **Failure mode:** Sharing an unstapled submit ZIP or a previous output after rejection mislabels it as a notarized release.
- **Mitigation:**
  - Require clean, non-shallow checkout at the expected SHA and committed `VERSION` equal to expected version; fail if the local tag exists at a different SHA. Check prior build baseline input before build and keep CI evidence outside the script (no CI token).
  - Reuse the build entry point; require matching bundle version, integer build number strictly above the supplied prior maximum, and target slice in both binaries. Verify Developer ID team, bundle ID, designated requirement and helper; verify signing before and after stapling.
  - Once the fixed `dist/WorkHours.zip` path is resolved, remove a stale final output before preflight, without following a symlink or deleting a directory. Use private same-volume scratch for the submission ZIP and final archive, trap catchable failures to clean scratch, require explicit Apple `Accepted`, staple and validate, then atomically rename the newly created archive to the final name as the last publish operation. Reject non-Developer-ID input; do not pass secrets to notary setup commands or logs.
  - Assemble the release in a private same-parent stage and publish to the new output directory only after all checks and digest generation. Use a fresh checkout and serialize preparation per checkout (the legacy build writes fixed paths in `dist/`). Never report partial output as releasable.
- **Acceptance:** D7 matches the actual ZIP, clean repeat builds preserve the designated requirement, and no negative path creates a consumable new release. A genuine signing/notary run is separate owner-operated evidence.

### T2: Verify GitHub Release assets and install a fresh copy

- **Objective:** Download, authenticate and install a fresh release without changing ordinary developer install behavior.
- **Capabilities:** macOS zsh, secure HTTPS downloads, signature/Gatekeeper checks and shell regression tests.
- **Difficulty:** hard
- **Technology:** shell
- **Session:** `release-installation`
- **Depends on:** T1, T3 (D7 producer and real `hoursctl` exclusive publication mode). The focused test runner includes a required cross-boundary case that runs the actual release entry point with packaged fixture binaries and Apple doubles, then feeds its original D7 file bytes through the real recipe/downloader/installer with transport and identity doubles.
- **Files:**
  - `packaging/curl-install-recipe.sh`: copyable zsh recipe shown and linked in the runbook, provided as reviewed instructions, not a Release asset; input is exactly four positional arguments `<tag> <bootstrap-sha256> <zip-sha256> <installer-sha256>`. Implement D9 and flow step 5; validate all pins as lowercase 64-hex before network access. Test the exact recipe, not a test-only copy.
  - `packaging/install-release.sh`: D7 release downloader; flags `--release-url`, `--zip-sha256`, `--installer-sha256`, required, with equals forms; implement the same strict redirect policy, require approved GitHub version-tag HTTPS URL and exact fixed asset names. Pins supplied by the verified caller; never source or execute `release.txt`.
  - `packaging/install.sh`: add `--first-release` mode to usage and parser; reuse `--source`, `--target`, `--no-start`, same-volume stage and strict verification; call staged `Contents/Helpers/hoursctl --packaging-exclusive-rename <source> <destination>` per D13. Fail closed on existing or dangling paths. Legacy behavior stays default.
  - `packaging/test-install-release.sh`: named Test contract cases with scratch target and external-tool doubles, not live apps or TCC manipulation. Source testable entry functions without automatically invoking them and replace only transport/OS call boundaries in the test subprocess; production entry points bind the system tools directly, with no environment-based command substitution, pin bypass, or alternate hosts. In the race case, insert a competing destination after the early check and immediately before the verified fixture's native rename; assert conflict evidence and preservation.
- **Commands:**
  - `kyber-weave review gates . --agent dev-hard --task T2 --red`
  - `kyber-weave review gates . --agent dev-hard --task T2`
- **Failure mode:** An unverified script can execute arbitrary code, or an interrupted first install can leave an unvalidated app in `/Applications`.
- **Mitigation:**
  - Verify bootstrap out of band, then pin the ZIP and installer script bytes before extracting/executing. Use private scratch, validate archive paths/layout before unpacking, accept only complete HTTPS downloads from approved GitHub hosts, and validate target architecture.
  - Require strict bundle/helper signature, `com.dpalfery.workhours`, Apple Developer ID Application team `J2UNNQ466J`, and accepted Notarized Developer ID assessment before installation and on the installed bundle; never disable Gatekeeper. Recheck staged app/helper strictly immediately before invoking the staged helper; do not execute it on any failed stage check.
  - Create unique mode-0700 staging beside the destination, verify before publication, and use an atomic no-clobber directory rename, never existence-check-plus-`mv`. Refuse an existing or ambiguous target; never stop or delete a prior copy. On failure or catchable interruption, clean only the attempt-owned scratch, never a path at the destination that may have been replaced. Report any postpublication failure for owner inspection and confirmed uninstall.
  - Preserve legacy options and behavior outside first-release mode; operational uninstall removes only the new bundle, not app data, credentials or TCC state.
- **Acceptance:** Trusted ZIP and installer only; no execution on either hash mismatch, and no installation on signature/identity/policy failure. Verified first release activates at `/Applications/Work Hours.app` without clobbering any prior path; legacy `~/Applications` default stays unchanged.

### T3: Add atomic no-clobber publication to the bundled helper

- **Objective:** Give the first-install shell a native exclusive directory rename without adding a shipped binary or endpoint tool requirement.
- **Capabilities:** Swift, Darwin filesystem operations, Swift Testing.
- **Difficulty:** hard
- **Technology:** swift
- **Session:** `exclusive-install-publication`
- **Depends on:** none
- **Files:**
  - `Sources/hoursctl/main.swift`: route the exact D13 internal flag before normal CLI setup/user-data handling; preserve all existing public commands and help.
  - `Sources/hoursctl/ExclusiveInstallRename.swift`: internal `ExclusiveInstallRename.run(_ operands: [String]) -> Int32`, validate exactly two absolute paths for `Work Hours.app` with source inside a private staging subdirectory of the destination parent; call `renamex_np` with `RENAME_EXCL` and map outcomes exactly as D13.
  - `Package.swift`: add the existing `hoursctl` executable as a test-only dependency of the existing `HoursAppTests` target (no new product, target or third-party dependency).
  - `Tests/HoursAppTests/ExclusiveInstallRenameTests.swift`: import Swift Testing and `@testable import hoursctl`; test D13 against real temporary disk paths.
- **Commands:**
  - `kyber-weave review gates . --agent dev-hard --task T3 --red`
  - `kyber-weave review gates . --agent dev-hard --task T3`
- **Failure mode:** A no-clobber check divorced from rename can overwrite a concurrently installed bundle; falling back on an unsupported volume reintroduces that race.
- **Mitigation:**
  - Use one kernel-exclusive rename with no copy, retry or check-then-rename fallback, even on `EXDEV` or `ENOTSUP`.
  - Pass only the two validated packaging paths; reject invalid operands and handle invocation before the normal CLI opens any state.
  - Do not remove anything in the helper. The shell owns its private staging directory and never erases an unverified destination.
- **Acceptance:** Exact D13 status contract, absence-only publication on supporting macOS volumes, and byte-for-byte preservation of conflicting fixture destinations. No toolchain on EPAM.

## Dependency graph

Plan approval → T1 and T3 in parallel → T2 (including automated D7 packaged-artifact verification) → review and docs closeout. The external Ruby cask has a named release-owner handoff in the Owner release acceptance checklist; it is a prerequisite for offering the brew channel, not an autonomous task in this checkout.

## Risks

- Managed security policy, missing write access/tooling or unsupported architecture → stop rather than escalate privileges, install a toolchain, or bypass Gatekeeper.
- Public releases are visible beyond EPAM → review the exact asset allowlist and embedded configuration before upload; keep the tap metadata-only.
- Notary outage or rejected result → publish nothing. Unexpected installed behavior → remove the new app using its install channel without zapping user data.

## Out-of-scope boundaries

- This dispatch is planning only: do not sign, transfer, deploy, probe, change settings/visibility, commit, or push.
- No GitHub-hosted signing credentials, self-hosted runner, source visibility changes, SSH enablement, firewall/MDM/Tailscale or sync-service changes, target build or source clone, or existing-install upgrade. Source hosting is already public; tap creation and publication are future owner operations, not tasks in this checkout.
- PR note: `.kyber-weave/kyber-weave.yml`, `.github/workflows/ci.yml` — existing Bash task parsing and multi-file zsh syntax limitations do not cover this feature; the mandatory local zsh gate below is authoritative for the release scripts. A change to host/CI gate configuration is not requested.
- PR note: `packaging/install.sh` legacy upgrade trap restores only into an absent destination and deletes the backup before launch — unchanged by greenfield mode; any upgrade repair is separate.
- PR note: Release owner performs real Apple signing/notarization, external tap work and macOS/EPAM smoke outside autonomous task or PR gates. Document evidence gaps, including that no real protected-source read is permitted by this plan.

## Verification gates

- Developer proof: task-gate RED/GREEN using the Test contract runners. The checkout's required local zsh gate (review evidence and owner preflight at the qualified release SHA) runs the following in zsh, with no signing, network, brew or GUI. CI Summary does not run these new checks and cannot substitute for this evidence.

  ```zsh
  set -euo pipefail
  for script in packaging/{build,notarize,release,test-release,curl-install-recipe,install-release,install,test-install-release}.sh; do
    /bin/zsh -n "$script"
  done
  /bin/zsh packaging/test-release.sh
  /bin/zsh packaging/test-install-release.sh
  ```

- At end of the implementation run, use the existing host review gate plus the focused local zsh gate and D7 cross-boundary check (local fixture output, no real credentials or Apple network). Preserve existing fixture checks for Full Disk Access: `swift test --filter MacUsageReaderTests.FullDiskAccessTests`; extend neither detection behavior nor access scope. Review uses repository-declared Swift/Python and shell checks; no CodeQL setting changes or assumed license.

## Owner release acceptance checklist (not autonomous verification)

- **Release operator:** Verify green existing `CI Summary` for the exact SHA; record run ID, target CPU and prior build baseline. Capture actual version/build, bundle ID, the stable designated requirement, Developer ID and architecture checks, Apple acceptance and validated staple. Confirm published tag-to-SHA parity and downloaded hashes before sending D9 pins. No credential values in evidence.
- **External tap handoff — release owner:** Create the approved public metadata-only tap and its `Casks/work-hours.rb` from D7/D8/D11. Record the tap commit and matching cask version/URL/hash; `brew audit --new --cask dpalfery/work-hours/work-hours`, `brew livecheck --cask dpalfery/work-hours/work-hours`, disposable `brew install --cask dpalfery/work-hours/work-hours` and corresponding no-zap uninstall must pass. Until then the brew channel is not available. Record unchanged synthetic data after uninstall; do not execute zap on real data.
- **Supported platforms — release owner:** For each claimed macOS 26/27 and CPU combination, exercise both channels on a clean synthetic-use account/fixture Mac. Verify Gatekeeper acceptance and strict app/helper codesign checks; smoke the menu bar, expected version and consent UI, and verify the fresh app entry in System Settings. Do not run collectors against or open real protected sources; if only a real-data check could supply missing evidence, stop and ask the owner instead. Missing/partial protected fixture results are UX diagnostics (D10), not proof of a full grant. Record pass/fail and any unavailable OS/arch/channel rather than calling it tested.
- **EPAM user:** Confirm consent in System Settings; run the GUI smoke only in the approved synthetic context above. No host probing, reader validation on real data or automatic permission changes. If an approved smoke cannot be done, mark EPAM acceptance unverified; no substitution with an indicator-only claim.

## Review

Review this Draft before approving implementation. For implementation review, follow root `AGENTS.md`: `kw-reviewer` under `kw-code-skeptic` guidance before a pull request; the automatic council is off. Ask review to challenge notarization success, trust of remote scripts and ZIP provenance, interrupted first install, and the limits of Full Disk Access evidence.

## Completion summary

All three implementation tasks completed and integrated on
`kyber-weave-onboarding` (HEAD `97f1df5`):

- [x] T1: Produce a release from a qualified checkout — `e9d01e6`, hardened in `69b65ce`
- [x] T2: Verify GitHub Release assets and install a fresh copy — `97f1df5`
- [x] T3: Add atomic no-clobber publication to the bundled helper — `c38aa5f`

Verified locally on 2026-12-31 (doubles only, no real signing or
Apple services): `zsh packaging/test-release.sh` (4/4),
`zsh packaging/test-install-release.sh` (8/8),
`swift test --filter HoursAppTests.ExclusiveInstallRenameTests` (3/3),
and the per-file `zsh -n` loop over all eight packaging scripts.
Documentation harvest: new Packaging runbook
(`docs/packaging-runbook.md`), shell standard refreshed in place
(still `draft`, no standards migration), catalog and docs-index
links, and root README distribution guidance refreshed. No code was
changed by this closeout.

Owner-operated items remain unverified and are not claimed by the
task gates:

- NOT VERIFIED: real signing/notarization — requires the release operator's Developer ID Keychain identity and Apple notary service; tests use boundary doubles.
- NOT VERIFIED: tap creation — `dpalfery/homebrew-work-hours` and `Casks/work-hours.rb` are not created in this checkout; `brew audit`/`brew livecheck`/disposable install remain owner handoff.
- NOT VERIFIED: macOS 26/27 smoke — no 26/27 target was exercised in this run; owner acceptance per OS/arch/channel is outstanding, as are the EPAM CPU and actual macOS version facts.
- NOT VERIFIED: EPAM GUI/FDA first launch — requires the EPAM user and a synthetic/fixture context; no remote probing and no real protected data were used.

Open PR notes carried forward, unchanged by this closeout: existing
CI/`shell-dev` gate configuration does not cover the new zsh checks
(the local per-file gate above is authoritative; no CI/host change
was requested), and the legacy `install.sh` upgrade trap behaviour
is unchanged by first-release mode. No ADR was created: every
decision below refines existing Packaging conventions, applies
established patterns, or is implementation detail that does not
warrant a new ADR (see the per-row ADR waivers in the Closeout
mapping); the durable behaviour is recorded in the canonical
documents named there.

## Closeout mapping

DH1–DH3 are the three Design harvest rows, in order: DH1 runbook
“Release eligibility and creation”, DH2 runbook “Brew, curl,
first-launch consent and removal”, DH3 coding-standard “Shell layout,
testing and commands”. Links are relative to this plan's folder.
Every decision is recorded in canonical documentation; none takes a
documentation waiver. The single documentation waiver is AP1, whose
approval provenance is transient and is already recorded in the
Decisions table.

| ID | Destination |
|---|---|
| D1 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) — no ADR — ADR waiver: existing packaging conventions, Keychain-only credentials and verify-before-swap pattern refined in place — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D2 | [Packaging and release runbook — Homebrew Cask](../../packaging-runbook.md#homebrew-cask) — no ADR — ADR waiver: macOS 15 floor already declared in `Package.swift`/`build.sh`; cask stanza choice only — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D3 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) — no ADR — ADR waiver: existing CI-qualifies / local-signs split, no hosted signing introduced — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D4 | [Packaging and release runbook — Homebrew Cask](../../packaging-runbook.md#homebrew-cask) and [Curl install](../../packaging-runbook.md#curl-install) — no ADR — ADR waiver: two consumers of one existing GitHub Releases artifact, established distribution pattern — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D5 | [Packaging and release runbook — Curl install](../../packaging-runbook.md#curl-install) and [First launch, Full Disk Access and removal](../../packaging-runbook.md#first-launch-full-disk-access-and-removal) — no ADR — ADR waiver: install-path alignment and fresh-grant procedure, no architecture change — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D6 | [Packaging and release runbook — First launch, Full Disk Access and removal](../../packaging-runbook.md#first-launch-full-disk-access-and-removal) — no ADR — ADR waiver: greenfield uninstall-only rollback, no prior version exists — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D7 | [Packaging and release runbook — Publishing a GitHub Release](../../packaging-runbook.md#publishing-a-github-release) — no ADR — ADR waiver: release payload and `release.txt` manifest format, implementation detail of the release entry point — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D8 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) — no ADR — ADR waiver: release-identity and monotonic-build enforcement on existing `VERSION`/`CFBundleVersion` rules — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D9 | [Packaging and release runbook — Curl install](../../packaging-runbook.md#curl-install) — no ADR — ADR waiver: out-of-band pin handoff reusing existing SHA-256 verification, no new signing service or credential — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D10 | [Packaging and release runbook — First launch, Full Disk Access and removal](../../packaging-runbook.md#first-launch-full-disk-access-and-removal) — no ADR — ADR waiver: consent-evidence procedure under the existing never-touch-real-user-data rule — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D11 | [Packaging and release runbook — Homebrew Cask](../../packaging-runbook.md#homebrew-cask) — no ADR — ADR waiver: single narrow `zap` stanza, cask metadata only — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D12 | [Packaging and release runbook — Local verification gate](../../packaging-runbook.md#local-verification-gate) and [shell coding standard — Testing](../../standards/shell/shell.standards.md#testing) — no ADR — ADR waiver: local per-file zsh evidence requirement, existing CI unchanged — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| D13 | [Packaging and release runbook — First-release publication](../../packaging-runbook.md#first-release-publication) — no ADR — ADR waiver: internal helper mode reusing the already-signed bundled `hoursctl`, no new shipped binary — documentation-impact: extends-component; impact-components: packaging, hoursctl; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Q1 | [Packaging and release runbook — intro and Publishing a GitHub Release](../../packaging-runbook.md#publishing-a-github-release) — no ADR — ADR waiver: Tailscale is a fallback only, not a distribution dependency — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Q2 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) and [Owner acceptance](../../packaging-runbook.md#owner-acceptance-not-automated-verification) — no ADR — ADR waiver: macOS 26/27 and CPU confirmation as release-eligibility facts — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Q3 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) — no ADR — ADR waiver: existing Developer ID identity, team and `notarytool` profile defaults, Keychain only — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Q4 | [Packaging and release runbook — First launch, Full Disk Access and removal](../../packaging-runbook.md#first-launch-full-disk-access-and-removal) — no ADR — ADR waiver: greenfield fresh-grant decision under the existing bundle-ID/signer stability rule — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Q5 | [Packaging and release runbook — Homebrew Cask](../../packaging-runbook.md#homebrew-cask) and [Publishing a GitHub Release](../../packaging-runbook.md#publishing-a-github-release) — no ADR — ADR waiver: repository hosting split and no third-party-tap registration, hosting detail only — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| AP1 | Documentation waiver — approval provenance only; recorded in this plan's Decisions table and the finalize commit, with no lasting behavioural record needed — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| DH1 | [Packaging and release runbook — Release eligibility and creation](../../packaging-runbook.md#release-eligibility-and-creation) — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| DH2 | [Packaging and release runbook — Homebrew Cask](../../packaging-runbook.md#homebrew-cask), [Curl install](../../packaging-runbook.md#curl-install), [First launch, Full Disk Access and removal](../../packaging-runbook.md#first-launch-full-disk-access-and-removal) — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| DH3 | [shell coding standard](../../standards/shell/shell.standards.md) — Naming and layout, Testing and Commands refreshed in place; no standards migration, no promotion from draft — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
| Packaging | [Packaging and release runbook](../../packaging-runbook.md) and [shell coding standard](../../standards/shell/shell.standards.md) — all three Design harvest rows for this component — documentation-impact: extends-component; impact-components: packaging; last-reviewed: 2026-12-31; status: harvested (plan Review required) |
