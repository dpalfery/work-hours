#!/bin/zsh
set -euo pipefail

# Regression checks for packaging/release.sh and packaging/notarize.sh.
# Usage: zsh packaging/test-release.sh
# Runs in scratch git checkouts with doubles for codesign, lipo, xcrun and ditto.
# It never uses a real signing identity, keychain profile or Apple service.

ROOT="${0:A:h:h}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/workhours-release-tests.XXXXXX")"
trap 'rm -rf "${TMP:?}"' EXIT
trap 'exit 130' INT TERM HUP

BIN="$TMP/bin"
mkdir -p "$BIN"

fail() {
    print -u2 -- "ASSERTION FAILED: $*"
    exit 1
}

assert_eq() {
    local got="$1" expected="$2" message="$3"
    [[ "$got" == "$expected" ]] || fail "$message: expected [$expected], got [$got]"
}

assert_contains() {
    local haystack="$1" needle="$2" message="$3"
    [[ "$haystack" == *"$needle"* ]] || fail "$message: expected to find [$needle] in: $haystack"
}

assert_not_contains() {
    local haystack="$1" needle="$2" message="$3"
    [[ "$haystack" != *"$needle"* ]] || fail "$message: did not expect [$needle] in: $haystack"
}

assert_absent() {
    local target="$1" message="$2"
    [[ ! -e "$target" && ! -L "$target" ]] || fail "$message: expected absent: $target"
}

manifest_get() {
    local file="$1" key="$2"
    sed -n "s/^${key}=//p" "$file"
}

reset_env() {
    unset FIXTURE_SIGNER FIXTURE_TEAM FIXTURE_REQ_TEAM FIXTURE_BUNDLE_ID \
        FIXTURE_BUNDLE_VERSION FIXTURE_BUILD_NUMBER FIXTURE_APP_ARCHS \
        FIXTURE_HELPER_ARCHS FIXTURE_PROFILE_MISSING FIXTURE_SUBMIT_MODE \
        FIXTURE_STAPLE_FAIL FIXTURE_VALIDATE_FAIL FIXTURE_DITTO_FAIL \
        FIXTURE_FAIL_VERIFY FIXTURE_FAIL_HELPER_VERIFY FIXTURE_BUILD_LOG \
        FIXTURE_CALL_LOG FIXTURE_MISSING_HELPER FIXTURE_EXTRA_BAD_REQ \
        FIXTURE_EXTRA_TEAM_DVV FIXTURE_RACE_OUTPUT 2>/dev/null || true
}

# ---- boundary doubles -----------------------------------------------------

cat > "$BIN/codesign" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail

if [[ "${1:-}" == "--verify" ]]; then
    app_path="${@: -1}"
    if [[ "${FIXTURE_FAIL_VERIFY:-}" == "all" ]]; then
        print -u2 -- "fixture: codesign verify failed"
        exit 1
    fi
    if [[ "${FIXTURE_FAIL_VERIFY:-}" == "after-staple" && -e "$app_path/Contents/_CodeSignature/stapled" ]]; then
        print -u2 -- "fixture: codesign verify failed after stapling"
        exit 1
    fi
    if [[ "${FIXTURE_FAIL_HELPER_VERIFY:-}" == "1" && "$app_path" == *"/Contents/Helpers/hoursctl" ]]; then
        print -u2 -- "fixture: helper codesign verify failed"
        exit 1
    fi
    exit 0
fi

is_helper="0"
app_path=""
if [[ "${1:-}" == "-dvv" ]]; then
    app_path="${2:-}"
elif [[ "${1:-}" == "-d" && "${2:-}" == "-r-" ]]; then
    app_path="${3:-}"
else
    print -u2 -- "fixture: unsupported codesign command: $*"
    exit 2
fi
[[ -n "$app_path" ]] || { print -u2 -- "fixture: codesign path missing"; exit 2; }
[[ "$app_path" == *"/Contents/Helpers/hoursctl" ]] && is_helper="1"
bundle_id="${FIXTURE_BUNDLE_ID:-com.dpalfery.workhours}"
team="${FIXTURE_TEAM:-J2UNNQ466J}"
req_team="${FIXTURE_REQ_TEAM:-$team}"
signer="${FIXTURE_SIGNER:-dev-id}"

if [[ "${1:-}" == "-dvv" ]]; then
    print -u2 -- "Executable=$app_path"
    if (( is_helper )); then
        print -u2 -- "Identifier=hoursctl"
    else
        print -u2 -- "Identifier=$bundle_id"
    fi
    if [[ "$signer" == "apple-dev" ]]; then
        print -u2 -- "Authority=Apple Development: DAVID RICH PALFERY (YYR79483FR)"
    else
        print -u2 -- "Authority=Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)"
    fi
    print -u2 -- "TeamIdentifier=$team"
    if [[ "${FIXTURE_EXTRA_TEAM_DVV:-0}" == "1" ]]; then
        print -u2 -- "TeamIdentifier=BADTEAM"
    fi
    exit 0
fi

print -u2 -- "Executable=$app_path"
if (( is_helper )); then
    ident="hoursctl"
else
    ident="\"$bundle_id\""
fi
if [[ "$signer" == "apple-dev" ]]; then
    print -u2 -- "designated => identifier $ident and anchor apple generic and certificate leaf[subject.CN] = \"Apple Development: DAVID RICH PALFERY (YYR79483FR)\" and certificate 1[field.1.2.840.113635.100.6.2.1] /* exists */"
else
    print -u2 -- "designated => identifier $ident and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[field.1.2.840.113635.100.6.1.13] /* exists */ and certificate leaf[subject.OU] = $req_team"
fi
if [[ "${FIXTURE_EXTRA_BAD_REQ:-0}" == "1" ]]; then
    print -u2 -- "designated => identifier \"com.evil.workhours\" and anchor apple generic and certificate leaf[subject.OU] = BADTEAM"
fi
exit 0
DOUBLE

cat > "$BIN/lipo" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail
if [[ "${1:-}" != "-archs" || -z "${2:-}" ]]; then
    print -u2 -- "fixture: unsupported lipo command: $*"
    exit 2
fi
bin_path="$2"
if [[ "$bin_path" == *"/Contents/Helpers/hoursctl" ]]; then
    print -- "${FIXTURE_HELPER_ARCHS:-arm64}"
else
    print -- "${FIXTURE_APP_ARCHS:-arm64}"
fi
DOUBLE

cat > "$BIN/xcrun" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail

tool="${1:-}"
shift || true
if [[ "$tool" == "notarytool" ]]; then
    sub="${1:-}"
    shift || true
    if [[ "$sub" == "history" ]]; then
        if [[ "${FIXTURE_PROFILE_MISSING:-0}" == "1" ]]; then
            print -u2 -- "fixture: notarytool keychain profile was not found"
            exit 1
        fi
        exit 0
    fi
    if [[ "$sub" == "submit" ]]; then
        zip="${1:-}"
        if [[ -n "${FIXTURE_CALL_LOG:-}" ]]; then
            print -- "notarytool submit $*" >> "$FIXTURE_CALL_LOG"
        fi
        [[ -f "$zip" ]] || { print -u2 -- "fixture: submit archive missing: $zip"; exit 1; }
        case "${FIXTURE_SUBMIT_MODE:-accepted}" in
            accepted)
                print -- "Conducting pre-submission checks..."
                print -- "Current status: Accepted"
                exit 0
                ;;
            json-accepted)
                print -- '{"status":"Accepted"}'
                exit 0
                ;;
            rejected)
                print -- "Current status: Invalid"
                exit 0
                ;;
            contradictory)
                print -- "Current status: Accepted"
                print -- "Current status: Invalid"
                exit 0
                ;;
            failed)
                print -u2 -- "fixture: notarytool submit failed"
                exit 1
                ;;
            *)
                print -u2 -- "fixture: unknown submit mode"
                exit 2
                ;;
        esac
    fi
    print -u2 -- "fixture: unsupported notarytool command: $sub"
    exit 2
fi
if [[ "$tool" == "stapler" ]]; then
    sub="${1:-}"
    shift || true
    app="${1:-}"
    if [[ "$sub" == "staple" ]]; then
        if [[ "${FIXTURE_STAPLE_FAIL:-0}" == "1" ]]; then
            print -u2 -- "fixture: stapler staple failed"
            exit 1
        fi
        mkdir -p "$app/Contents/_CodeSignature"
        print -- "stapled" > "$app/Contents/_CodeSignature/stapled"
        exit 0
    fi
    if [[ "$sub" == "validate" ]]; then
        if [[ "${FIXTURE_VALIDATE_FAIL:-0}" == "1" ]]; then
            print -u2 -- "fixture: stapler validate failed"
            exit 1
        fi
        [[ -f "$app/Contents/_CodeSignature/stapled" ]] || {
            print -u2 -- "fixture: app has no stapled marker"
            exit 1
        }
        exit 0
    fi
    print -u2 -- "fixture: unsupported stapler command: $sub"
    exit 2
fi
print -u2 -- "fixture: unsupported xcrun tool: $tool"
exit 2
DOUBLE

cat > "$BIN/ditto" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail
dest="${@: -1}"
base="${dest:t}"
mode="${FIXTURE_DITTO_FAIL:-}"
if [[ "$mode" == "submit" && "$base" == "submit.zip" ]]; then
    print -u2 -- "fixture: ditto submit archive failed"
    exit 1
fi
if [[ "$mode" == "final" && "$base" == "WorkHours.zip" ]]; then
    print -u2 -- "fixture: ditto final archive failed"
    exit 1
fi
exec /usr/bin/ditto "$@"
DOUBLE

cat > "$BIN/mv" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail
if [[ -n "${FIXTURE_RACE_OUTPUT:-}" && "${1:-}" == "-n" && ! -e "$FIXTURE_RACE_OUTPUT" ]]; then
    mkdir -p "$FIXTURE_RACE_OUTPUT"
    print -- "keep" > "$FIXTURE_RACE_OUTPUT/sentinel"
fi
exec /bin/mv "$@"
DOUBLE

chmod +x "$BIN/codesign" "$BIN/lipo" "$BIN/xcrun" "$BIN/ditto" "$BIN/mv"

# ---- scratch checkout -----------------------------------------------------

create_checkout() {
    local dir="$1" version="$2"
    mkdir -p "$dir/packaging"
    cp "$ROOT/packaging/release.sh" "$dir/packaging/release.sh"
    cp "$ROOT/packaging/notarize.sh" "$dir/packaging/notarize.sh"
    cp "$ROOT/packaging/install.sh" "$dir/packaging/install.sh"
    chmod +x "$dir/packaging/release.sh" "$dir/packaging/notarize.sh" "$dir/packaging/install.sh"

    print -- "$version" > "$dir/VERSION"
    cat > "$dir/.gitignore" <<'EOF'
dist/
.build/
.agent_scratchpad/
EOF
    cat > "$dir/packaging/install-release.sh" <<'EOF'
#!/bin/zsh
print -- "fixture install-release.sh"
EOF
    cat > "$dir/packaging/build.sh" <<'EOF'
#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$ROOT/dist/Work Hours.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUNDLE_VERSION="${FIXTURE_BUNDLE_VERSION:-$VERSION}"
BUILD_NUMBER="${FIXTURE_BUILD_NUMBER:-$(( $(git -C "$ROOT" rev-list --count HEAD) + 100 ))}"
BUNDLE_ID="${FIXTURE_BUNDLE_ID:-com.dpalfery.workhours}"
if [[ -n "${FIXTURE_BUILD_LOG:-}" ]]; then
    print -- "build $BUNDLE_VERSION $BUILD_NUMBER $BUNDLE_ID" >> "$FIXTURE_BUILD_LOG"
fi
rm -rf "${APP:?}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/_CodeSignature"
print -- "fixture app" > "$APP/Contents/MacOS/WorkHoursApp"
chmod +x "$APP/Contents/MacOS/WorkHoursApp"
if [[ "${FIXTURE_MISSING_HELPER:-0}" != "1" ]]; then
    mkdir -p "$APP/Contents/Helpers"
    print -- "fixture helper" > "$APP/Contents/Helpers/hoursctl"
    chmod +x "$APP/Contents/Helpers/hoursctl"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>WorkHoursApp</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>Work Hours</string>
    <key>CFBundleShortVersionString</key>
    <string>$BUNDLE_VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
</dict>
</plist>
PLIST
EOF
    chmod +x "$dir/packaging/install-release.sh" "$dir/packaging/build.sh"

    git -C "$dir" init -q
    git -C "$dir" config user.email "fixture@example.com"
    git -C "$dir" config user.name "Fixture"
    git -C "$dir" config commit.gpgsign false
    git -C "$dir" add -A
    git -C "$dir" commit -q -m "fixture checkout"
}

run_release_capture() {
    local repo="$1"
    shift
    ( cd "$repo" && PATH="$BIN:$PATH" zsh packaging/release.sh "$@" ) 2>&1
}

run_notarize_capture() {
    local repo="$1"
    shift
    ( cd "$repo" && PATH="$BIN:$PATH" zsh packaging/notarize.sh "$@" ) 2>&1
}

expect_fail() {
    local desc="$1" expected_phase="$2" output="$3" rc="$4"
    (( rc != 0 )) || fail "$desc: expected nonzero exit, got 0: $output"
    assert_contains "$output" "error: $expected_phase:" "$desc"
}

assert_no_publishable_failure_artifacts() {
    local repo="$1" out="$2" parent="$3" desc="$4"
    assert_absent "$repo/dist/WorkHours.zip" "$desc final ZIP"
    assert_absent "$out" "$desc output directory"
    local leftovers
    leftovers="$(find "$repo" \( -name '*.zip' -o -name 'submit.zip' -o -name '.notarize.*' \) -print 2>/dev/null)"
    assert_eq "$leftovers" "" "$desc submission/scratch files"
    leftovers="$(find "$parent" -maxdepth 1 -name '.release*.stage.*' -print 2>/dev/null)"
    assert_eq "$leftovers" "" "$desc release stage"
}

# ---- Test contract cases --------------------------------------------------

publishes_only_stapled_artifact() {
    reset_env
    local repo="$TMP/checkouts/publish"
    create_checkout "$repo" "0.2.0"
    local sha="$(git -C "$repo" rev-parse HEAD)"
    local parent="$TMP/out-publish"
    mkdir -p "$parent"
    local out1="$parent/release-1"
    local calllog="$TMP/publish-calls.log"
    local buildlog="$TMP/publish-build.log"
    export FIXTURE_APP_ARCHS="x86_64 arm64"
    export FIXTURE_HELPER_ARCHS="arm64 x86_64"
    export FIXTURE_CALL_LOG="$calllog"
    export FIXTURE_BUILD_LOG="$buildlog"

    local output rc=0
    output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out1")" || rc=$?
    (( rc == 0 )) || fail "valid release failed (rc=$rc): $output"

    local listing
    listing="$(find "$out1" -mindepth 1 -maxdepth 1 -print | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' ')"
    assert_eq "$listing" "WorkHours.zip install-release.sh install.sh release.txt " "release output assets"
    assert_eq "$(stat -f '%Lp' "$out1")" "700" "release output directory is private"
    assert_eq "$(head -1 "$buildlog")" "build 0.2.0 101 com.dpalfery.workhours" "build entry point ran once with committed identity"

    local manifest="$out1/release.txt"
    local expected_build="$(( $(git -C "$repo" rev-list --count HEAD) + 100 ))"
    assert_eq "$(manifest_get "$manifest" commit)" "$sha" "manifest commit"
    assert_eq "$(manifest_get "$manifest" version)" "0.2.0" "manifest version"
    assert_eq "$(manifest_get "$manifest" build)" "$expected_build" "manifest build"
    assert_eq "$(manifest_get "$manifest" architectures)" "arm64 x86_64" "manifest architectures"
    local zip_sha install_release_sha install_sha
    zip_sha="$(shasum -a 256 "$out1/WorkHours.zip" | awk '{print $1}')"
    install_release_sha="$(shasum -a 256 "$out1/install-release.sh" | awk '{print $1}')"
    install_sha="$(shasum -a 256 "$out1/install.sh" | awk '{print $1}')"
    assert_eq "$(manifest_get "$manifest" sha256)" "$zip_sha" "manifest zip hash"
    assert_eq "$(manifest_get "$manifest" install_release_sha256)" "$install_release_sha" "manifest install-release hash"
    assert_eq "$(manifest_get "$manifest" install_sha256)" "$install_sha" "manifest install hash"
    print -r -- "$zip_sha" | grep -Eq '^[0-9a-f]{64}$' || fail "zip hash is lowercase 64 hex"
    assert_eq "$(cut -d= -f1 "$manifest" | tr '\n' ' ')" \
        "commit version build architectures sha256 install_release_sha256 install_sha256 " "manifest fields"
    cmp -s "$repo/packaging/install.sh" "$out1/install.sh" || fail "install.sh copied unchanged"
    cmp -s "$repo/packaging/install-release.sh" "$out1/install-release.sh" || fail "install-release.sh copied unchanged"

    local entries tops
    entries="$(unzip -Z1 "$out1/WorkHours.zip")"
    tops="$(print -r -- "$entries" | cut -d/ -f1 | LC_ALL=C sort -u)"
    assert_eq "$tops" "Work Hours.app" "ZIP has one root app"
    assert_contains "$entries" "Work Hours.app/Contents/Info.plist" "ZIP contains app plist"
    assert_contains "$entries" "Work Hours.app/Contents/_CodeSignature/stapled" "ZIP contains stapled app"
    local submit_line
    submit_line="$(grep 'notarytool submit' "$calllog" | head -1)"
    assert_contains "$submit_line" "submit.zip" "notary submit uses scratch submission ZIP"
    assert_not_contains "$submit_line" "dist/WorkHours.zip" "notary submit never uses final ZIP path"
    local leftovers
    leftovers="$(find "$repo/dist" -maxdepth 1 \( -name '.notarize.*' -o -name 'submit.zip' \) -print)"
    assert_eq "$leftovers" "" "notarize scratch cleaned after success"
    leftovers="$(find "$parent" -maxdepth 1 -name '.release*.stage.*' -print)"
    assert_eq "$leftovers" "" "release stage cleaned after success"

    # Equal-sign flag forms yield the same qualified manifest.
    rc=0
    local out2="$parent/release-2"
    output="$(run_release_capture "$repo" "--commit=$sha" "--version=0.2.0" "--previous-build=100" "--target-arch=arm64" "--output=$out2")" || rc=$?
    (( rc == 0 )) || fail "equals-form release failed (rc=$rc): $output"
    assert_eq "$(manifest_get "$out2/release.txt" commit)" "$sha" "equals-form manifest commit"
    assert_eq "$(manifest_get "$out2/release.txt" version)" "0.2.0" "equals-form manifest version"
    assert_eq "$(manifest_get "$out2/release.txt" sha256)" \
        "$(shasum -a 256 "$out2/WorkHours.zip" | awk '{print $1}')" "equals-form manifest hash"

    # Direct notarize.sh keeps its CLI and standalone output filename.
    print -- "stale zip" > "$repo/dist/WorkHours.zip"
    rc=0
    output="$(run_notarize_capture "$repo" --profile test-profile --app "dist/Work Hours.app")" || rc=$?
    (( rc == 0 )) || fail "direct notarize failed (rc=$rc): $output"
    assert_contains "$output" "Notarized and stapled:" "direct notarize output"
    assert_contains "$output" "Zip: " "direct notarize final filename"
    assert_contains "$output" "dist/WorkHours.zip" "direct notarize final filename suffix"
    entries="$(unzip -Z1 "$repo/dist/WorkHours.zip")"
    assert_contains "$entries" "Work Hours.app/Contents/_CodeSignature/stapled" "standalone ZIP is stapled"
    assert_eq "$(print -r -- "$entries" | cut -d/ -f1 | LC_ALL=C sort -u)" "Work Hours.app" "standalone ZIP root"
    leftovers="$(find "$repo/dist" -maxdepth 1 \( -name '.notarize.*' -o -name 'submit.zip' \) -print)"
    assert_eq "$leftovers" "" "standalone notarize scratch cleaned"
}

refuses_unqualified_inputs() {
    reset_env
    local repo="$TMP/checkouts/unqualified"
    create_checkout "$repo" "0.2.0"
    local sha="$(git -C "$repo" rev-parse HEAD)"
    local parent="$TMP/out-unqualified"
    mkdir -p "$parent"
    local out="$parent/release"
    local buildlog="$TMP/unqualified-build.log"
    export FIXTURE_BUILD_LOG="$buildlog"

    local output rc

    # Missing required flag and missing/empty/invalid values.
    local cases=(
        "--commit|$sha|--version|0.2.0|--previous-build|100|--target-arch|arm64"
        "--commit|$sha|--version|0.2.0|--previous-build|100|--target-arch|arm64|--output"
        "--commit|abc|--version|0.2.0|--previous-build|100|--target-arch|arm64|--output|$out"
        "--commit=|--version|0.2.0|--previous-build|100|--target-arch|arm64|--output|$out"
        "--commit|$sha|--version|0.2|--previous-build|100|--target-arch|arm64|--output|$out"
        "--commit|$sha|--version|0.2.0|--previous-build|-1|--target-arch|arm64|--output|$out"
        "--commit|$sha|--version|0.2.0|--previous-build|9223372036854775808|--target-arch|arm64|--output|$out"
        "--commit|$sha|--version|0.2.0|--previous-build|abc|--target-arch|arm64|--output|$out"
        "--commit|$sha|--version|0.2.0|--previous-build|100|--target-arch|ppc64|--output|$out"
        "--commit|$sha|--version|0.2.0|--previous-build|100|--target-arch|arm64|--output|$out|--bogus"
    )
    local encoded
    for encoded in "${cases[@]}"; do
        local args=("${(@s:|:)encoded}")
        rc=0
        output="$(run_release_capture "$repo" "${args[@]}")" || rc=$?
        expect_fail "invalid flags ($encoded)" "options" "$output" "$rc"
        assert_absent "$out" "invalid flags output"
    done
    [[ ! -e "$buildlog" ]] || fail "invalid flags must fail before build"

    # Dirty checkout.
    print -- "dirty" > "$repo/untracked.txt"
    rc=0
    output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "dirty checkout" "preflight" "$output" "$rc"
    assert_contains "$output" "clean" "dirty checkout diagnosis"
    assert_absent "$out" "dirty checkout output"
    [[ ! -e "$buildlog" ]] || fail "dirty checkout must fail before build"
    rm -f "$repo/untracked.txt"

    # Shallow checkout.
    local shallow="$TMP/checkouts/shallow"
    git clone -q --depth 1 "file://$repo" "$shallow"
    assert_eq "$(git -C "$shallow" rev-parse --is-shallow-repository)" "true" "shallow fixture is shallow"
    rc=0
    output="$(run_release_capture "$shallow" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "shallow checkout" "preflight" "$output" "$rc"
    assert_contains "$output" "shallow" "shallow checkout diagnosis"
    assert_absent "$out" "shallow checkout output"
    [[ ! -e "$buildlog" ]] || fail "shallow checkout must fail before build"

    # Existing output directory is neither overwritten nor removed.
    mkdir -p "$out"
    print -- "keep" > "$out/sentinel"
    rc=0
    output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "existing output" "preflight" "$output" "$rc"
    assert_eq "$(cat "$out/sentinel")" "keep" "existing output sentinel"
    assert_eq "$(find "$out" -mindepth 1 -maxdepth 1 -print | wc -l | tr -d ' ')" "1" "existing output untouched"
    [[ ! -e "$buildlog" ]] || fail "existing output must fail before build"
    rm -rf "$out"

    # Missing architecture slice in either binary.
    local arch_out="$parent/release-arch"
    rc=0
    output="$(FIXTURE_APP_ARCHS="x86_64" FIXTURE_HELPER_ARCHS="arm64" run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$arch_out")" || rc=$?
    expect_fail "missing app architecture" "build" "$output" "$rc"
    assert_contains "$output" "architecture" "missing app architecture diagnosis"
    assert_absent "$arch_out" "missing app architecture output"

    rc=0
    output="$(FIXTURE_APP_ARCHS="arm64" FIXTURE_HELPER_ARCHS="x86_64" run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$arch_out")" || rc=$?
    expect_fail "missing helper architecture" "build" "$output" "$rc"
    assert_contains "$output" "architecture" "missing helper architecture diagnosis"
    assert_absent "$arch_out" "missing helper architecture output"

    # Missing helper binary.
    rc=0
    output="$(FIXTURE_MISSING_HELPER=1 run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$arch_out")" || rc=$?
    expect_fail "missing helper" "build" "$output" "$rc"
    assert_absent "$arch_out" "missing helper output"
}

rejects_release_identity_mismatch() {
    reset_env
    local parent="$TMP/out-identity"
    mkdir -p "$parent"
    local buildlog="$TMP/identity-build.log"
    export FIXTURE_BUILD_LOG="$buildlog"

    # Expected SHA does not match the checkout.
    local repo="$TMP/checkouts/identity"
    create_checkout "$repo" "0.2.0"
    git -C "$repo" commit -q --allow-empty -m "second commit"
    local sha_old="$(git -C "$repo" rev-parse HEAD^)"
    local sha_head="$(git -C "$repo" rev-parse HEAD)"
    local out="$parent/sha"
    local output rc=0
    output="$(run_release_capture "$repo" --commit "$sha_old" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "expected SHA mismatch" "preflight" "$output" "$rc"
    assert_absent "$out" "SHA mismatch output"
    [[ ! -e "$buildlog" ]] || fail "SHA mismatch must fail before build"

    # Local tag exists at a different SHA; release does not move it.
    git -C "$repo" tag -a v0.2.0 "$sha_old" -m "wrong tag"
    rc=0
    output="$(run_release_capture "$repo" --commit "$sha_head" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "wrong existing tag" "identity" "$output" "$rc"
    assert_contains "$output" "tag" "wrong tag diagnosis"
    assert_eq "$(git -C "$repo" rev-parse "refs/tags/v0.2.0^{commit}")" "$sha_old" "wrong tag was not moved"
    assert_absent "$out" "wrong tag output"
    [[ ! -e "$buildlog" ]] || fail "wrong tag must fail before build"
    git -C "$repo" tag -d v0.2.0 >/dev/null

    # Committed VERSION differs from expected version.
    local ver_repo="$TMP/checkouts/stale-version"
    create_checkout "$ver_repo" "0.1.9"
    local ver_sha="$(git -C "$ver_repo" rev-parse HEAD)"
    rc=0
    output="$(run_release_capture "$ver_repo" --commit "$ver_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "stale VERSION" "identity" "$output" "$rc"
    assert_contains "$output" "VERSION" "stale VERSION diagnosis"
    assert_absent "$out" "stale VERSION output"
    [[ ! -e "$buildlog" ]] || fail "stale VERSION must fail before build"

    # Build baseline: pre-build computed build and post-build CFBundleVersion.
    local base_repo="$TMP/checkouts/baseline"
    create_checkout "$base_repo" "0.2.0"
    local base_sha="$(git -C "$base_repo" rev-parse HEAD)"
    local expected_build="$(( $(git -C "$base_repo" rev-list --count HEAD) + 100 ))"
    rc=0
    output="$(run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build "$expected_build" --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "old commit build at baseline" "identity" "$output" "$rc"
    assert_contains "$output" "build" "old commit build diagnosis"
    assert_absent "$out" "old commit build output"
    [[ ! -e "$buildlog" ]] || fail "baseline precheck must fail before build"

    rc=0
    output="$(FIXTURE_BUILD_NUMBER="$(( expected_build - 1 ))" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build "$(( expected_build - 1 ))" --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "built CFBundleVersion at or below baseline" "build" "$output" "$rc"
    assert_contains "$output" "build" "built baseline diagnosis"
    assert_absent "$out" "built baseline output"

    rc=0
    output="$(FIXTURE_BUILD_NUMBER="not-a-number" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "non-integer CFBundleVersion" "build" "$output" "$rc"
    assert_absent "$out" "non-integer build output"

    # Bundle short version mismatch.
    rc=0
    output="$(FIXTURE_BUNDLE_VERSION="9.9.9" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "bundle version mismatch" "build" "$output" "$rc"
    assert_contains "$output" "CFBundleShortVersionString" "bundle version mismatch diagnosis"
    assert_absent "$out" "bundle version mismatch output"

    # Bundle identifier mismatch.
    rc=0
    output="$(FIXTURE_BUNDLE_ID="com.evil.workhours" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "bundle identifier mismatch" "signing" "$output" "$rc"
    assert_contains "$output" "bundle ID" "bundle identifier diagnosis"
    assert_absent "$out" "bundle identifier mismatch output"

    # Wrong signer, team and designated requirement.
    rc=0
    output="$(FIXTURE_SIGNER="apple-dev" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "wrong signer" "signing" "$output" "$rc"
    assert_contains "$output" "Developer ID" "wrong signer diagnosis"
    assert_absent "$out" "wrong signer output"

    rc=0
    output="$(FIXTURE_TEAM="BADTEAM" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "wrong team" "signing" "$output" "$rc"
    assert_absent "$out" "wrong team output"

    rc=0
    output="$(FIXTURE_REQ_TEAM="BADREQ" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "wrong designated requirement" "signing" "$output" "$rc"
    assert_contains "$output" "designated requirement" "designated requirement diagnosis"
    assert_absent "$out" "wrong designated requirement output"

    rc=0
    output="$(FIXTURE_EXTRA_BAD_REQ=1 run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "contradictory designated requirement" "signing" "$output" "$rc"
    assert_absent "$out" "contradictory designated requirement output"

    rc=0
    output="$(FIXTURE_EXTRA_TEAM_DVV=1 run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "contradictory team lines" "signing" "$output" "$rc"
    assert_absent "$out" "contradictory team lines output"

    rc=0
    output="$(FIXTURE_FAIL_HELPER_VERIFY=1 run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "helper verify failure" "signing" "$output" "$rc"
    assert_absent "$out" "helper verify failure output"

    # Wrong signer before notarization leaves no stale final ZIP.
    mkdir -p "$base_repo/dist"
    print -- "stale" > "$base_repo/dist/WorkHours.zip"
    rc=0
    output="$(FIXTURE_SIGNER="apple-dev" run_release_capture "$base_repo" --commit "$base_sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    expect_fail "release pre-notarize signer failure" "signing" "$output" "$rc"
    assert_absent "$base_repo/dist/WorkHours.zip" "stale final ZIP after signer failure"
}

leaves_no_artifact_on_failure() {
    reset_env
    local parent="$TMP/out-leaves"
    mkdir -p "$parent"

    local cases=(profile submit-rejected submit-contradictory submit-failed staple-failed validate-failed final-archive-failed submit-archive-failed wrong-signer post-staple-verify)
    local case_name

    for case_name in "${cases[@]}"; do
        reset_env
        local repo="$TMP/checkouts/notarize-$case_name"
        create_checkout "$repo" "0.2.0"
        ( cd "$repo" && zsh packaging/build.sh ) >/dev/null 2>&1
        print -- "stale zip" > "$repo/dist/WorkHours.zip"

        case "$case_name" in
            profile) export FIXTURE_PROFILE_MISSING=1 ;;
            submit-rejected) export FIXTURE_SUBMIT_MODE=rejected ;;
            submit-contradictory) export FIXTURE_SUBMIT_MODE=contradictory ;;
            submit-failed) export FIXTURE_SUBMIT_MODE=failed ;;
            staple-failed) export FIXTURE_STAPLE_FAIL=1 ;;
            validate-failed) export FIXTURE_VALIDATE_FAIL=1 ;;
            final-archive-failed) export FIXTURE_DITTO_FAIL=final ;;
            submit-archive-failed) export FIXTURE_DITTO_FAIL=submit ;;
            wrong-signer) export FIXTURE_SIGNER=apple-dev ;;
            post-staple-verify) export FIXTURE_FAIL_VERIFY=after-staple ;;
        esac

        local output rc=0
        output="$(run_notarize_capture "$repo" --profile test-profile --app "dist/Work Hours.app")" || rc=$?
        expect_fail "direct notarize $case_name" "notarize" "$output" "$rc"
        if [[ "$case_name" == "profile" ]]; then
            assert_contains "$output" "store-credentials" "missing profile guidance"
            assert_not_contains "$output" "--password" "profile guidance has no password argument"
        fi
        assert_no_publishable_failure_artifacts "$repo" "$parent/none-$case_name" "$parent" "direct notarize $case_name"
    done

    # Direct notarize refuses a symlink or directory at the final ZIP path.
    reset_env
    local link_repo="$TMP/checkouts/notarize-link"
    create_checkout "$link_repo" "0.2.0"
    ( cd "$link_repo" && zsh packaging/build.sh ) >/dev/null 2>&1
    mkdir -p "$link_repo/dist"
    print -- "victim" > "$TMP/victim.zip"
    ln -s "$TMP/victim.zip" "$link_repo/dist/WorkHours.zip"
    local output rc=0
    output="$(run_notarize_capture "$link_repo" --profile test-profile --app "dist/Work Hours.app")" || rc=$?
    expect_fail "direct notarize symlink final zip" "notarize" "$output" "$rc"
    assert_contains "$output" "symlink" "symlink refusal diagnosis"
    [[ -L "$link_repo/dist/WorkHours.zip" ]] || fail "symlink final ZIP was removed"
    assert_eq "$(cat "$TMP/victim.zip")" "victim" "symlink target untouched"

    local dir_repo="$TMP/checkouts/notarize-dir"
    create_checkout "$dir_repo" "0.2.0"
    ( cd "$dir_repo" && zsh packaging/build.sh ) >/dev/null 2>&1
    mkdir -p "$dir_repo/dist/WorkHours.zip"
    rc=0
    output="$(run_notarize_capture "$dir_repo" --profile test-profile --app "dist/Work Hours.app")" || rc=$?
    expect_fail "direct notarize directory final zip" "notarize" "$output" "$rc"
    assert_contains "$output" "directory" "directory refusal diagnosis"
    [[ -d "$dir_repo/dist/WorkHours.zip" ]] || fail "directory final ZIP was removed"

    # Release failures during notarization leave no final, submission or release output.
    local release_cases=(profile submit-rejected submit-contradictory submit-failed staple-failed validate-failed final-archive-failed wrong-signer post-staple-verify)
    for case_name in "${release_cases[@]}"; do
        reset_env
        local repo="$TMP/checkouts/release-$case_name"
        create_checkout "$repo" "0.2.0"
        local sha="$(git -C "$repo" rev-parse HEAD)"
        mkdir -p "$repo/dist"
        print -- "stale zip" > "$repo/dist/WorkHours.zip"
        local out="$parent/release-$case_name"

        case "$case_name" in
            profile) export FIXTURE_PROFILE_MISSING=1 ;;
            submit-rejected) export FIXTURE_SUBMIT_MODE=rejected ;;
            submit-contradictory) export FIXTURE_SUBMIT_MODE=contradictory ;;
            submit-failed) export FIXTURE_SUBMIT_MODE=failed ;;
            staple-failed) export FIXTURE_STAPLE_FAIL=1 ;;
            validate-failed) export FIXTURE_VALIDATE_FAIL=1 ;;
            final-archive-failed) export FIXTURE_DITTO_FAIL=final ;;
            wrong-signer) export FIXTURE_SIGNER=apple-dev ;;
            post-staple-verify) export FIXTURE_FAIL_VERIFY=after-staple ;;
        esac

        rc=0
        output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
        local expected_phase="notarize"
        [[ "$case_name" == "wrong-signer" ]] && expected_phase="signing"
        expect_fail "release $case_name" "$expected_phase" "$output" "$rc"
        if [[ "$case_name" == "profile" ]]; then
            assert_contains "$output" "store-credentials" "release missing profile guidance"
            assert_not_contains "$output" "--password" "release profile guidance has no password"
        fi
        assert_no_publishable_failure_artifacts "$repo" "$out" "$parent" "release $case_name"
    done
}

publish_lock_and_race_guards() {
    reset_env
    local repo="$TMP/checkouts/guards"
    create_checkout "$repo" "0.2.0"
    local sha="$(git -C "$repo" rev-parse HEAD)"
    local parent="$TMP/out-guards"
    mkdir -p "$parent"

    # A contender that cannot take the lock leaves the holder's lock and its
    # already published zip untouched.
    mkdir -p "$repo/.build/release-prepare.lock" "$repo/dist"
    print -- "holder zip" > "$repo/dist/WorkHours.zip"
    local rc=0 output
    output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$parent/release-locked")" || rc=$?
    expect_fail "release lock contention" "preflight" "$output" "$rc"
    [[ -d "$repo/.build/release-prepare.lock" ]] || fail "contender removed holder lock"
    assert_eq "$(cat "$repo/dist/WorkHours.zip")" "holder zip" "contender removed holder published zip"
    rmdir "$repo/.build/release-prepare.lock"
    rm -f "$repo/dist/WorkHours.zip"

    # A directory appearing at $OUTPUT between the pre-check and the move is
    # detected; the existing output stays untouched and our stage is cleaned.
    local out="$parent/release-race"
    export FIXTURE_RACE_OUTPUT="$out"
    rc=0
    output="$(run_release_capture "$repo" --commit "$sha" --version 0.2.0 --previous-build 100 --target-arch arm64 --output "$out")" || rc=$?
    unset FIXTURE_RACE_OUTPUT
    expect_fail "release publish race" "publish" "$output" "$rc"
    assert_eq "$(cat "$out/sentinel")" "keep" "race-created output sentinel"
    assert_absent "$out/release.txt" "race-created output did not receive manifest"
    assert_eq "$(find "$out" -mindepth 1 -maxdepth 1 -print | wc -l | tr -d ' ')" "1" "race-created output untouched"
    local leftovers
    leftovers="$(find "$out" -maxdepth 1 -name '.release*.stage.*' -print)"
    assert_eq "$leftovers" "" "nested stage cleaned after publish race"
}

# ---- runner ---------------------------------------------------------------

syntax_ok=1
for script in "$ROOT/packaging/release.sh" "$ROOT/packaging/notarize.sh" "$ROOT/packaging/test-release.sh"; do
    if zsh -n "$script"; then
        :
    else
        print -u2 -- "not ok - zsh -n $script"
        syntax_ok=0
    fi
done
FAILED=0
if (( syntax_ok )); then
    print -- "ok - zsh-syntax"
else
    print -- "not ok - zsh-syntax"
fi

run_case() {
    local name="$1"
    local log="$TMP/$name.log"
    if ( set -euo pipefail; "$name" ) >"$log" 2>&1; then
        print -- "ok - $name"
    else
        print -- "not ok - $name"
        cat "$log" >&2
        FAILED=$(( FAILED + 1 ))
    fi
}

run_case publishes_only_stapled_artifact
run_case refuses_unqualified_inputs
run_case rejects_release_identity_mismatch
run_case leaves_no_artifact_on_failure
run_case publish_lock_and_race_guards

TOTAL_CASES=5
print -- "Tests: $FAILED failed, $TOTAL_CASES total"
if (( FAILED > 0 || syntax_ok == 0 )); then
    print -u2 -- "FAILED: $FAILED test case(s); zsh syntax ok=$syntax_ok"
    exit 1
fi
print -- "all release regression checks passed"
