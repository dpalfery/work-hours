#!/bin/zsh
set -euo pipefail

# Regression checks for packaging/curl-install-recipe.sh,
# packaging/install-release.sh and packaging/install.sh --first-release.
# Usage: zsh packaging/test-install-release.sh
# Runs in scratch directories with transport, Apple-service and OS-tool doubles
# in PATH. It never touches a live app, real /Applications, real signing keys,
# Gatekeeper state or real user data.

ROOT="${0:A:h:h}"
TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"
TMP="$(mktemp -d "$TMP_BASE/workhours-install-release-tests.XXXXXX")"
trap 'rm -rf "${TMP:?}"' EXIT
trap 'exit 130' INT TERM HUP

BIN="$TMP/bin"
mkdir -p "$BIN"
SHARED="$TMP/shared"
SHARED_RELEASE="$SHARED/release"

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

assert_present() {
    local target="$1" message="$2"
    [[ -e "$target" ]] || fail "$message: expected present: $target"
}

assert_fails() {
    local desc="$1" rc="$2" output="$3"
    (( rc != 0 )) || fail "$desc: expected nonzero exit, got 0: $output"
}

assert_curl_flags_log() {
    local log="$1" desc="$2" call
    [[ -s "$log" ]] || fail "$desc: expected recorded curl invocations in $log"
    while IFS= read -r call; do
        assert_contains "$call" "--disable" "$desc: curl disables .curlrc"
        assert_contains "$call" "--proto =https" "$desc: curl restricts protocol to HTTPS"
        assert_contains "$call" "--proto-redir =https" "$desc: curl restricts redirects to HTTPS"
        assert_contains "$call" "--no-location" "$desc: curl does not follow redirects automatically"
        assert_contains "$call" "--max-redirs 0" "$desc: curl limits redirects to zero"
    done < "$log"
}

# ---- boundary doubles (test subprocesses only) ----------------------------

cat > "$BIN/curl" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail

if [[ -n "${FIXTURE_CURL_ARGS_LOG:-}" ]]; then
    print -r -- "$*" >> "$FIXTURE_CURL_ARGS_LOG"
fi

out=""
url=""
while (( $# > 0 )); do
    case "$1" in
        --output|-o)
            out="$2"
            shift 2
            ;;
        --url)
            url="$2"
            shift 2
            ;;
        --write-out)
            shift 2
            ;;
        --disable|--silent|--show-error|--no-location)
            shift
            ;;
        --proto|--proto-redir|--max-redirs|--connect-timeout|--max-time|--request)
            shift 2
            ;;
        *)
            shift
            ;;
    esac
done

if [[ -n "${FIXTURE_REQUEST_LOG:-}" ]]; then
    print -r -- "$url" >> "$FIXTURE_REQUEST_LOG"
fi

dir="${FIXTURE_TRANSPORT_DIR:-}"
scenario="${FIXTURE_CURL_SCENARIO:-direct}"
code="200"
redirect=""
rc=0

serve_asset() {
    local asset="$1"
    if [[ -n "$dir" && -f "$dir/$asset" && ! -L "$dir/$asset" ]]; then
        /bin/cp "$dir/$asset" "$out"
    else
        print -r -- "fixture: missing asset $asset" > "$out"
        code="404"
    fi
}

redirect_url() {
    local prefix="$1" asset="$2"
    print -r -- "${prefix}${asset}?X-Amz-Signature=fixture-signature"
}

if [[ "$url" == "https://github.com/dpalfery/work-hours/releases/download/"*/* ]]; then
    asset="${url##*/}"
    case "$scenario" in
        direct)
            serve_asset "$asset"
            ;;
        redirect)
            code="302"
            redirect="$(redirect_url "https://release-assets.githubusercontent.com/github-production-release-asset/" "$asset")"
            ;;
        unsafe-redirect-http)
            code="302"
            redirect="$(redirect_url "http://release-assets.githubusercontent.com/github-production-release-asset/" "$asset")"
            ;;
        unsafe-redirect-host)
            code="302"
            redirect="$(redirect_url "https://evil.example/github-production-release-asset/" "$asset")"
            ;;
        unsafe-redirect-credentials)
            code="302"
            redirect="$(redirect_url "https://user:password@release-assets.githubusercontent.com/github-production-release-asset/" "$asset")"
            ;;
        unsafe-redirect-port)
            code="302"
            redirect="$(redirect_url "https://release-assets.githubusercontent.com:8443/github-production-release-asset/" "$asset")"
            ;;
        extra-hop|second-redirect)
            code="302"
            redirect="$(redirect_url "https://release-assets.githubusercontent.com/github-production-release-asset/" "$asset")"
            ;;
        truncated)
            print -rn -- "partial-bootstrap" > "$out"
            rc=18
            ;;
        truncated-ok)
            serve_asset "$asset"
            print -rn -- "partial" > "$out"
            ;;
        not-found)
            print -r -- "not found" > "$out"
            code="404"
            ;;
        *)
            print -u2 -- "fixture: unknown curl scenario: $scenario"
            exit 2
            ;;
    esac
elif [[ "$url" == "https://release-assets.githubusercontent.com/"* ]]; then
    noquery="${url%%\?*}"
    asset="${noquery##*/}"
    case "$scenario" in
        redirect|unsafe-redirect-http|unsafe-redirect-host|unsafe-redirect-credentials|unsafe-redirect-port)
            serve_asset "$asset"
            ;;
        extra-hop|second-redirect)
            code="302"
            redirect="$(redirect_url "https://release-assets.githubusercontent.com/github-production-release-asset/" "$asset")"
            ;;
        truncated|truncated-final)
            print -rn -- "partial-signed-response" > "$out"
            rc=18
            ;;
        truncated-ok)
            serve_asset "$asset"
            print -rn -- "partial" > "$out"
            ;;
        not-found)
            print -r -- "not found" > "$out"
            code="404"
            ;;
        direct)
            serve_asset "$asset"
            ;;
        *)
            print -u2 -- "fixture: unknown curl scenario: $scenario"
            exit 2
            ;;
    esac
else
    print -r -- "unexpected URL request" > "$out"
    code="403"
fi

print -r -- "$code"
[[ -n "$redirect" ]] && print -r -- "$redirect"
exit $rc
DOUBLE

cat > "$BIN/codesign" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail

log_call() {
    if [[ -n "${FIXTURE_CODESIGN_LOG:-}" ]]; then
        print -r -- "$*" >> "$FIXTURE_CODESIGN_LOG"
    fi
}

if [[ "${1:-}" == "--verify" ]]; then
    app_path="${@: -1}"
    log_call "verify $app_path"
    if [[ -n "${FIXTURE_FAIL_VERIFY_EXACT:-}" && "$app_path" == "$FIXTURE_FAIL_VERIFY_EXACT" ]]; then
        print -u2 -- "fixture: codesign verify failed at destination"
        exit 1
    fi
    if [[ -n "${FIXTURE_FAIL_VERIFY_CONTAINS:-}" && "$app_path" == *"$FIXTURE_FAIL_VERIFY_CONTAINS"* ]]; then
        print -u2 -- "fixture: codesign verify failed for matching path"
        exit 1
    fi
    case "${FIXTURE_FAIL_VERIFY:-}" in
        all)
            print -u2 -- "fixture: codesign verify failed"
            exit 1
            ;;
        app)
            if [[ "$app_path" != */Contents/Helpers/hoursctl ]]; then
                print -u2 -- "fixture: app codesign verify failed"
                exit 1
            fi
            ;;
        helper)
            if [[ "$app_path" == */Contents/Helpers/hoursctl ]]; then
                print -u2 -- "fixture: helper codesign verify failed"
                exit 1
            fi
            ;;
        staged)
            if [[ "$app_path" == *"/.Work Hours.app.stage."* ]]; then
                print -u2 -- "fixture: staged codesign verify failed"
                exit 1
            fi
            ;;
    esac
    if [[ -n "${FIXTURE_RACE_DEST:-}" && -n "${FIXTURE_RACE_MARKER:-}" &&
          -f "$FIXTURE_RACE_MARKER" && "$app_path" == *"/.Work Hours.app.stage."*"/Contents/Helpers/hoursctl" ]]; then
        if [[ ! -e "$FIXTURE_RACE_DEST" && ! -L "$FIXTURE_RACE_DEST" ]]; then
            /bin/mkdir -p "$FIXTURE_RACE_DEST/Contents"
            print -r -- "${FIXTURE_RACE_CONTENT:-competing-data}" > "$FIXTURE_RACE_DEST/Contents/competitor.txt"
        fi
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
log_call "$*"
bundle_id="${FIXTURE_BUNDLE_ID:-com.dpalfery.workhours}"
team="${FIXTURE_TEAM:-J2UNNQ466J}"
req_team="${FIXTURE_REQ_TEAM:-$team}"
helper_id="${FIXTURE_HELPER_ID:-hoursctl}"
signer="${FIXTURE_SIGNER:-dev-id}"

if [[ "${1:-}" == "-dvv" ]]; then
    print -u2 -- "Executable=$app_path"
    if (( is_helper )); then
        print -u2 -- "Identifier=$helper_id"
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
    ident="$helper_id"
else
    ident="\"$bundle_id\""
fi
if [[ "$signer" == "apple-dev" ]]; then
    print -u2 -- "designated => identifier $ident and anchor apple generic and certificate leaf[subject.CN] = \"Apple Development: DAVID RICH PALFERY (YYR79483FR)\""
else
    print -u2 -- "designated => identifier $ident and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] /* exists */ and certificate leaf[subject.OU] = $req_team"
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
if [[ "${FIXTURE_FAIL_LIPO:-}" == "1" ]]; then
    print -u2 -- "fixture: lipo failed"
    exit 1
fi
bin_path="$2"
if [[ "$bin_path" == *"/Contents/Helpers/hoursctl" ]]; then
    print -- "${FIXTURE_HELPER_ARCHS:-arm64 x86_64}"
else
    print -- "${FIXTURE_APP_ARCHS:-arm64 x86_64}"
fi
DOUBLE

cat > "$BIN/uname" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail
if [[ "${1:-}" == "-m" ]]; then
    print -- "${FIXTURE_UNAME_M:-arm64}"
else
    exec /usr/bin/uname "$@"
fi
DOUBLE

cat > "$BIN/spctl" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail

app_path="${@: -1}"
if [[ -n "${FIXTURE_RACE_MARKER:-}" && "$app_path" == *"/.Work Hours.app.stage."* ]]; then
    : > "$FIXTURE_RACE_MARKER"
fi
if [[ "${FIXTURE_INTERRUPT_ON_SPCTL:-}" == "1" ]]; then
    kill -TERM "$PPID" 2>/dev/null || true
    exit 0
fi
case "${FIXTURE_FAIL_SPCTL:-}" in
    1|nonzero)
        print -- "$app_path: rejected"
        print -- "source=Unnotarized Developer ID"
        exit 3
        ;;
    rejected-zero)
        print -- "$app_path: rejected"
        print -- "source=Notarized Developer ID"
        exit 0
        ;;
esac
print -- "$app_path: accepted"
print -- "source=${FIXTURE_SPCTL_SOURCE:-Notarized Developer ID}"
print -- "origin=Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)"
exit 0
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
        [[ -f "$zip" ]] || { print -u2 -- "fixture: submit archive missing: $zip"; exit 1; }
        print -- "Conducting pre-submission checks..."
        print -- "Current status: Accepted"
        exit 0
    fi
    print -u2 -- "fixture: unsupported notarytool command: $sub"
    exit 2
fi
if [[ "$tool" == "stapler" ]]; then
    sub="${1:-}"
    shift || true
    app="${1:-}"
    if [[ "$sub" == "staple" ]]; then
        /bin/mkdir -p "$app/Contents/_CodeSignature"
        print -- "stapled" > "$app/Contents/_CodeSignature/stapled"
        exit 0
    fi
    if [[ "$sub" == "validate" ]]; then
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
if [[ "${FIXTURE_DITTO_FAIL_STAGE:-}" == "1" && "$dest" == *"/.Work Hours.app.stage."*"/Work Hours.app" ]]; then
    /bin/mkdir -p "$dest/Contents"
    print -- "partial-stage" > "$dest/Contents/partial.txt"
    exit 1
fi
if [[ "${FIXTURE_INTERRUPT_STAGE:-}" == "1" && "$dest" == *"/.Work Hours.app.stage."*"/Work Hours.app" ]]; then
    /bin/mkdir -p "$dest/Contents"
    print -- "partial-stage" > "$dest/Contents/partial.txt"
    kill -TERM "$PPID" 2>/dev/null || true
    exit 1
fi
exec /usr/bin/ditto "$@"
DOUBLE

cat > "$BIN/zsh" <<'DOUBLE'
#!/bin/zsh
set -euo pipefail
if [[ -n "${FIXTURE_ZSH_LOG:-}" ]]; then
    print -r -- "zsh $*" >> "$FIXTURE_ZSH_LOG"
fi
script_path="${1:-}"
if [[ "${script_path:t}" == "install.sh" && "${2:-}" == "--first-release" && -n "${FIXTURE_INSTALL_TARGET:-}" ]]; then
    args=("$@")
    local_i=1
    while (( local_i <= ${#args} )); do
        if [[ "${args[$local_i]}" == "--target" && $((local_i + 1)) -le ${#args} && "${args[$((local_i + 1))]}" == "/Applications" ]]; then
            args[$((local_i + 1))]="$FIXTURE_INSTALL_TARGET"
        elif [[ "${args[$local_i]}" == "--target=/Applications" ]]; then
            args[$local_i]="--target=$FIXTURE_INSTALL_TARGET"
        fi
        local_i=$((local_i + 1))
    done
    exec /bin/zsh "${args[@]}"
fi
exec /bin/zsh "$@"
DOUBLE

cat > "$BIN/pgrep" <<'DOUBLE'
#!/bin/zsh
exit 1
DOUBLE

cat > "$BIN/pkill" <<'DOUBLE'
#!/bin/zsh
exit 0
DOUBLE

cat > "$BIN/open" <<'DOUBLE'
#!/bin/zsh
if [[ -n "${FIXTURE_OPEN_LOG:-}" ]]; then
    print -r -- "$*" >> "$FIXTURE_OPEN_LOG"
fi
exit 0
DOUBLE

chmod +x "$BIN/curl" "$BIN/codesign" "$BIN/lipo" "$BIN/uname" "$BIN/spctl" \
    "$BIN/xcrun" "$BIN/ditto" "$BIN/zsh" "$BIN/pgrep" "$BIN/pkill" "$BIN/open"

# ---- fixtures -------------------------------------------------------------

REAL_HELPER=""

ensure_real_helper() {
    if [[ -n "$REAL_HELPER" && -x "$REAL_HELPER" ]]; then
        return 0
    fi
    command -v swiftc >/dev/null 2>&1 || fail "swiftc is required to compile the fixture helper from ExclusiveInstallRename.swift"
    local helper_dir="$TMP/fixture-helper"
    mkdir -p "$helper_dir"
    cat > "$helper_dir/main.swift" <<'SWIFT'
import Foundation

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--packaging-exclusive-rename" {
    exit(ExclusiveInstallRename.run(Array(args.dropFirst())))
}
exit(2)
SWIFT
    local output
    output="$(swiftc -O "$ROOT/Sources/hoursctl/ExclusiveInstallRename.swift" "$helper_dir/main.swift" -o "$TMP/fixture-hoursctl" 2>&1)" ||
        fail "could not compile fixture helper from Sources/hoursctl/ExclusiveInstallRename.swift: $output"
    [[ -x "$TMP/fixture-hoursctl" ]] || fail "fixture helper was not produced"
    REAL_HELPER="$TMP/fixture-hoursctl"
}

make_fixture_app() {
    local app="$1"
    local marker="${2:-synthetic-app-data-v1}"
    ensure_real_helper
    /bin/rm -rf "${app:?}"
    /bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers" "$app/Contents/_CodeSignature"
    cat > "$app/Contents/MacOS/WorkHoursApp" <<'APP'
#!/bin/zsh
exit 0
APP
    chmod +x "$app/Contents/MacOS/WorkHoursApp"
    /bin/cp "$REAL_HELPER" "$app/Contents/Helpers/hoursctl"
    chmod +x "$app/Contents/Helpers/hoursctl"
    print -r -- "$marker" > "$app/Contents/Resources/fixture-data"
    print -- "stapled" > "$app/Contents/_CodeSignature/stapled"
    cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>WorkHoursApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.dpalfery.workhours</string>
    <key>CFBundleName</key>
    <string>Work Hours</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleVersion</key>
    <string>101</string>
</dict>
</plist>
PLIST
}

create_release_checkout() {
    local repo="$1"
    mkdir -p "$repo/packaging"
    /bin/cp "$ROOT/packaging/release.sh" "$repo/packaging/release.sh"
    /bin/cp "$ROOT/packaging/notarize.sh" "$repo/packaging/notarize.sh"
    /bin/cp "$ROOT/packaging/install.sh" "$repo/packaging/install.sh"
    /bin/cp "$ROOT/packaging/install-release.sh" "$repo/packaging/install-release.sh"
    chmod +x "$repo/packaging/release.sh" "$repo/packaging/notarize.sh" \
        "$repo/packaging/install.sh" "$repo/packaging/install-release.sh"

    print -- "0.2.0" > "$repo/VERSION"
    cat > "$repo/.gitignore" <<'EOF'
dist/
.build/
.agent_scratchpad/
EOF
    cat > "$repo/packaging/build.sh" <<'BUILD'
#!/bin/zsh
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$ROOT/dist/Work Hours.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
BUILD_NUMBER="$(( $(git -C "$ROOT" rev-list --count HEAD) + 100 ))"
rm -rf "${APP:?}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers" "$APP/Contents/_CodeSignature"
cat > "$APP/Contents/MacOS/WorkHoursApp" <<'APP'
#!/bin/zsh
exit 0
APP
chmod +x "$APP/Contents/MacOS/WorkHoursApp"
cp "${FIXTURE_REAL_HELPER:?}" "$APP/Contents/Helpers/hoursctl"
chmod +x "$APP/Contents/Helpers/hoursctl"
print -r -- "synthetic-app-data-v1" > "$APP/Contents/Resources/fixture-data"
print -- "stapled" > "$APP/Contents/_CodeSignature/stapled"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>WorkHoursApp</string>
    <key>CFBundleIdentifier</key>
    <string>com.dpalfery.workhours</string>
    <key>CFBundleName</key>
    <string>Work Hours</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
</dict>
</plist>
PLIST
BUILD
    chmod +x "$repo/packaging/build.sh"

    git -C "$repo" init -q
    git -C "$repo" config user.email "fixture@example.com"
    git -C "$repo" config user.name "Fixture"
    git -C "$repo" config commit.gpgsign false
    git -C "$repo" add -A
    git -C "$repo" commit -q -m "fixture release checkout"
}

ensure_shared_release() {
    [[ -f "$ROOT/packaging/curl-install-recipe.sh" ]] || fail "packaging/curl-install-recipe.sh is absent"
    [[ -f "$ROOT/packaging/install-release.sh" ]] || fail "packaging/install-release.sh is absent"
    if [[ -f "$SHARED_RELEASE/release.txt" ]]; then
        return 0
    fi
    ensure_real_helper
    mkdir -p "$SHARED" "$TMP/shared-checkouts"
    local repo="$SHARED/repo"
    /bin/rm -rf "$repo"
    create_release_checkout "$repo"
    local sha="$(git -C "$repo" rev-parse HEAD)"
    local output rc=0
    output="$( cd "$repo" && env PATH="$BIN:$PATH" FIXTURE_REAL_HELPER="$REAL_HELPER" \
        FIXTURE_APP_ARCHS="x86_64 arm64" FIXTURE_HELPER_ARCHS="arm64 x86_64" \
        /bin/zsh packaging/release.sh --commit "$sha" --version 0.2.0 \
        --previous-build 100 --target-arch arm64 --output "$SHARED_RELEASE" \
        2>&1)" || rc=$?
    (( rc == 0 )) || fail "shared release preparation failed (rc=$rc): $output"
    local listing
    listing="$(find "$SHARED_RELEASE" -mindepth 1 -maxdepth 1 -print | sed 's|.*/||' | LC_ALL=C sort | tr '\n' ' ')"
    assert_eq "$listing" "WorkHours.zip install-release.sh install.sh release.txt " "D7 release output assets"
}

manifest_get() {
    local file="$1" key="$2"
    sed -n "s/^${key}=//p" "$file"
}

shared_pins() {
    local manifest="$SHARED_RELEASE/release.txt"
    ZIP_SHA="$(manifest_get "$manifest" sha256)"
    BOOTSTRAP_SHA="$(manifest_get "$manifest" install_release_sha256)"
    INSTALLER_SHA="$(manifest_get "$manifest" install_sha256)"
    [[ "$ZIP_SHA" =~ '^[0-9a-f]{64}$' ]] || fail "shared manifest sha256 is invalid: $ZIP_SHA"
    [[ "$BOOTSTRAP_SHA" =~ '^[0-9a-f]{64}$' ]] || fail "shared manifest install_release_sha256 is invalid: $BOOTSTRAP_SHA"
    [[ "$INSTALLER_SHA" =~ '^[0-9a-f]{64}$' ]] || fail "shared manifest install_sha256 is invalid: $INSTALLER_SHA"
}

# ---- Test contract cases --------------------------------------------------

installs_verified_assets() {
    ensure_shared_release
    shared_pins
    local release_url="https://github.com/dpalfery/work-hours/releases/download/v0.2.0"

    # The pins come from the independently qualified local output, and match bytes.
    assert_eq "$ZIP_SHA" "$(shasum -a 256 "$SHARED_RELEASE/WorkHours.zip" | awk '{print $1}')" "manifest ZIP pin"
    assert_eq "$BOOTSTRAP_SHA" "$(shasum -a 256 "$SHARED_RELEASE/install-release.sh" | awk '{print $1}')" "manifest bootstrap pin"
    assert_eq "$INSTALLER_SHA" "$(shasum -a 256 "$SHARED_RELEASE/install.sh" | awk '{print $1}')" "manifest installer pin"

    local home="$TMP/cross/home"
    mkdir -p "$home/Library/Application Support/WorkHours"
    print -- "keep-app-data" > "$home/Library/Application Support/WorkHours/state"
    local before_app_data
    before_app_data="$(cat "$home/Library/Application Support/WorkHours/state")"

    # Direct HTTPS path through the checked-in recipe, then the downloaded
    # downloader and installer subprocesses.
    local target="$TMP/cross/target"
    local reqlog="$TMP/cross/requests-direct.log"
    local arglog="$TMP/cross/curl-args-direct.log"
    local zshlog="$TMP/cross/zsh-direct.log"
    mkdir -p "$target"
    local output rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" FIXTURE_CURL_SCENARIO="direct" \
        FIXTURE_REQUEST_LOG="$reqlog" FIXTURE_CURL_ARGS_LOG="$arglog" FIXTURE_ZSH_LOG="$zshlog" \
        FIXTURE_INSTALL_TARGET="$target" \
        /bin/zsh "$ROOT/packaging/curl-install-recipe.sh" \
        "v0.2.0" "$BOOTSTRAP_SHA" "$ZIP_SHA" "$INSTALLER_SHA" 2>&1)" || rc=$?
    (( rc == 0 )) || fail "direct recipe install failed (rc=$rc): $output"
    assert_eq "$(cat "$target/Work Hours.app/Contents/Resources/fixture-data")" "synthetic-app-data-v1" \
        "installed app payload from original D7 ZIP bytes"
    assert_present "$target/Work Hours.app/Contents/Helpers/hoursctl" "installed helper"
    [[ -x "$target/Work Hours.app/Contents/Helpers/hoursctl" ]] || fail "installed helper is not executable"
    assert_absent "$target/Work Hours.app/Work Hours.app" "no nested app after first release"
    assert_eq "$(cat "$home/Library/Application Support/WorkHours/state")" \
        "$before_app_data" "synthetic app data untouched"
    assert_contains "$(cat "$reqlog")" "/v0.2.0/install-release.sh" "recipe requested bootstrap asset"
    assert_contains "$(cat "$reqlog")" "/v0.2.0/WorkHours.zip" "downloader requested ZIP asset"
    assert_contains "$(cat "$reqlog")" "/v0.2.0/install.sh" "downloader requested installer asset"
    assert_not_contains "$(cat "$reqlog")" "release.txt" "release.txt is never downloaded"
    assert_curl_flags_log "$arglog" "direct recipe"
    local zlog
    zlog="$(cat "$zshlog")"
    assert_contains "$zlog" "--first-release" "downloader invoked installer in first-release mode"
    assert_contains "$zlog" "--source" "downloader passed verified source"
    assert_contains "$zlog" "--target /Applications" "downloader target is /Applications"
    assert_contains "$zlog" "--no-start" "downloader installs without launching"

    # Approved single redirect path and equals-form flags on the downloaded
    # downloader byte-for-byte.
    local target_redirect="$TMP/cross/target-redirect"
    local reqlog_redirect="$TMP/cross/requests-redirect.log"
    local arglog_redirect="$TMP/cross/curl-args-redirect.log"
    mkdir -p "$target_redirect"
    rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" FIXTURE_CURL_SCENARIO="redirect" \
        FIXTURE_REQUEST_LOG="$reqlog_redirect" FIXTURE_CURL_ARGS_LOG="$arglog_redirect" \
        FIXTURE_ZSH_LOG="$zshlog" \
        FIXTURE_INSTALL_TARGET="$target_redirect" \
        /bin/zsh "$SHARED_RELEASE/install-release.sh" \
        "--release-url=$release_url" \
        "--zip-sha256=$ZIP_SHA" \
        "--installer-sha256=$INSTALLER_SHA" 2>&1)" || rc=$?
    (( rc == 0 )) || fail "equals-form redirect install failed (rc=$rc): $output"
    assert_eq "$(cat "$target_redirect/Work Hours.app/Contents/Resources/fixture-data")" "synthetic-app-data-v1" \
        "redirect-path installed app payload"
    assert_eq "$(grep -c '^https://release-assets.githubusercontent.com/' "$reqlog_redirect")" \
        "2" "one approved redirect hop per downloaded asset"
    assert_curl_flags_log "$arglog_redirect" "redirect install-release"

    # Recipe itself also accepts the approved one-hop redirect for the bootstrap.
    local target_recipe_redirect="$TMP/cross/target-recipe-redirect"
    mkdir -p "$target_recipe_redirect"
    rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" FIXTURE_CURL_SCENARIO="redirect" \
        FIXTURE_ZSH_LOG="$zshlog" FIXTURE_INSTALL_TARGET="$target_recipe_redirect" \
        /bin/zsh "$ROOT/packaging/curl-install-recipe.sh" \
        "v0.2.0" "$BOOTSTRAP_SHA" "$ZIP_SHA" "$INSTALLER_SHA" 2>&1)" || rc=$?
    (( rc == 0 )) || fail "redirect recipe install failed (rc=$rc): $output"
    assert_eq "$(cat "$target_recipe_redirect/Work Hours.app/Contents/Resources/fixture-data")" \
        "synthetic-app-data-v1" "redirect recipe app payload"
    assert_eq "$(cat "$home/Library/Application Support/WorkHours/state")" "$before_app_data" \
        "synthetic app data untouched after both installs"
}

rejects_untrusted_bootstrap() {
    ensure_shared_release
    shared_pins
    local dir="$TMP/untrusted-bootstrap"
    mkdir -p "$dir"

    # Missing and malformed pins fail before any network request.
    local log="$dir/no-request.log"
    local rc output
    local cases=(
        ""
        "v0.2.0"
        "v0.2.0|$BOOTSTRAP_SHA|$ZIP_SHA"
        "v0.2.0|abc|$ZIP_SHA|$INSTALLER_SHA"
        "v0.2.0|${BOOTSTRAP_SHA:u}|$ZIP_SHA|$INSTALLER_SHA"
        "v0.2.0|${BOOTSTRAP_SHA[1,63]}|$ZIP_SHA|$INSTALLER_SHA"
        "v0.2.0|${BOOTSTRAP_SHA}0|$ZIP_SHA|$INSTALLER_SHA"
        "v0.2.0|$BOOTSTRAP_SHA|abc|$INSTALLER_SHA"
        "v0.2.0|$BOOTSTRAP_SHA|$ZIP_SHA|${INSTALLER_SHA:u}"
        "bogus|$BOOTSTRAP_SHA|$ZIP_SHA|$INSTALLER_SHA"
    )
    local encoded
    for encoded in "${cases[@]}"; do
        local args=()
        if [[ -n "$encoded" ]]; then
            args=("${(@s:|:)encoded}")
        fi
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" \
            FIXTURE_REQUEST_LOG="$log" \
            /bin/zsh "$ROOT/packaging/curl-install-recipe.sh" "${args[@]}" 2>&1)" || rc=$?
        assert_fails "recipe bad arguments [$encoded]" "$rc" "$output"
        if [[ -e "$log" ]]; then
            assert_eq "$(wc -l < "$log" | tr -d ' ')" "0" "bad arguments must make no request [$encoded]"
        fi
    done

    # Bootstrap mismatch: downloaded bytes have a valid-looking script that
    # writes a marker if executed, but the authenticated pin is for other bytes.
    local transport="$dir/mismatch"
    mkdir -p "$transport"
    local marker="$dir/mismatch-executed.marker"
    cat > "$transport/install-release.sh" <<SCRIPT
#!/bin/zsh
print -- pwned > "$marker"
SCRIPT
    local wrong_pin
    wrong_pin="$(print -- "different bootstrap bytes" | shasum -a 256 | awk '{print $1}')"
    local target="$dir/mismatch-target"
    mkdir -p "$target"
    rc=0
    output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$transport" \
        FIXTURE_CURL_SCENARIO="direct" FIXTURE_INSTALL_TARGET="$target" \
        /bin/zsh "$ROOT/packaging/curl-install-recipe.sh" \
        "v0.2.0" "$wrong_pin" "$ZIP_SHA" "$INSTALLER_SHA" 2>&1)" || rc=$?
    assert_fails "bootstrap hash mismatch" "$rc" "$output"
    assert_absent "$marker" "bootstrap was not executed on hash mismatch"
    assert_eq "$(find "$target" -mindepth 1 -print)" "" "bootstrap mismatch left target untouched"

    # Unsafe redirects, extra hops and truncated responses never execute.
    local scenario bootstrap_pin
    for scenario in unsafe-redirect-http unsafe-redirect-host unsafe-redirect-credentials \
        unsafe-redirect-port extra-hop truncated; do
        local sdir="$dir/$scenario"
        mkdir -p "$sdir"
        marker="$dir/$scenario-executed.marker"
        cat > "$sdir/install-release.sh" <<SCRIPT
#!/bin/zsh
print -- pwned > "$marker"
SCRIPT
        bootstrap_pin="$(shasum -a 256 "$sdir/install-release.sh" | awk '{print $1}')"
        local starget="$dir/$scenario-target"
        mkdir -p "$starget"
        local slog="$dir/$scenario.log"
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$sdir" \
            FIXTURE_CURL_SCENARIO="$scenario" FIXTURE_REQUEST_LOG="$slog" \
            FIXTURE_INSTALL_TARGET="$starget" \
            /bin/zsh "$ROOT/packaging/curl-install-recipe.sh" \
            "v0.2.0" "$bootstrap_pin" "$ZIP_SHA" "$INSTALLER_SHA" 2>&1)" || rc=$?
        assert_fails "recipe $scenario" "$rc" "$output"
        assert_absent "$marker" "$scenario bootstrap was not executed"
        assert_eq "$(find "$starget" -mindepth 1 -print)" "" "$scenario left target untouched"
        if [[ "$scenario" == "extra-hop" ]]; then
            assert_eq "$(grep -c '^https://github.com/dpalfery/work-hours/releases/download/' "$slog")" \
                "1" "extra-hop stopped after initial request"
            assert_eq "$(grep -c '^https://release-assets.githubusercontent.com/' "$slog")" \
                "1" "extra-hop stopped after first redirect"
        fi
    done
}

rejects_untrusted_downloads() {
    ensure_shared_release
    shared_pins
    local release_url="https://github.com/dpalfery/work-hours/releases/download/v0.2.0"
    local dir="$TMP/untrusted-downloads"
    mkdir -p "$dir"

    # Invalid URLs and malformed/missing pins fail before network access.
    local target="$dir/no-request-target"
    mkdir -p "$target"
    local log="$dir/no-request.log"
    local rc output
    local url_cases=(
        "http://github.com/dpalfery/work-hours/releases/download/v0.2.0"
        "https://evil.example/dpalfery/work-hours/releases/download/v0.2.0"
        "https://github.com/dpalfery/other/releases/download/v0.2.0"
        "https://github.com/dpalfery/work-hours/releases/download/0.2.0"
        "https://github.com/dpalfery/work-hours/releases/download/v0.2.0/"
        "https://user@github.com/dpalfery/work-hours/releases/download/v0.2.0"
        "https://github.com:8443/dpalfery/work-hours/releases/download/v0.2.0"
        "https://github.com/dpalfery/work-hours/releases/download/v0.2.0?x=1"
    )
    local urlspec
    for urlspec in "${url_cases[@]}"; do
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" \
            FIXTURE_REQUEST_LOG="$log" FIXTURE_INSTALL_TARGET="$target" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" \
            --release-url "$urlspec" --zip-sha256 "$ZIP_SHA" \
            --installer-sha256 "$INSTALLER_SHA" 2>&1)" || rc=$?
        assert_fails "install-release invalid URL $urlspec" "$rc" "$output"
        [[ -e "$log" ]] && assert_eq "$(wc -l < "$log" | tr -d ' ')" "0" "invalid URL made no request: $urlspec"
    done

    local flag_cases=(
        "--release-url|$release_url|--zip-sha256|$ZIP_SHA"
        "--release-url|$release_url|--installer-sha256|$INSTALLER_SHA"
        "--zip-sha256|$ZIP_SHA|--installer-sha256|$INSTALLER_SHA"
        "--release-url|$release_url|--zip-sha256|$ZIP_SHA|--installer-sha256|abc"
        "--release-url|$release_url|--zip-sha256|${ZIP_SHA:u}|--installer-sha256|$INSTALLER_SHA"
        "--release-url|$release_url|--zip-sha256|$ZIP_SHA|--installer-sha256|$INSTALLER_SHA|--bogus"
        "--release-url=|--zip-sha256|$ZIP_SHA|--installer-sha256|$INSTALLER_SHA"
    )
    local encoded
    for encoded in "${flag_cases[@]}"; do
        local args=("${(@s:|:)encoded}")
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" \
            FIXTURE_REQUEST_LOG="$log" FIXTURE_INSTALL_TARGET="$target" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" "${args[@]}" 2>&1)" || rc=$?
        assert_fails "install-release bad flags $encoded" "$rc" "$output"
        [[ -e "$log" ]] && assert_eq "$(wc -l < "$log" | tr -d ' ')" "0" "bad flags made no request: $encoded"
    done
    assert_eq "$(find "$target" -mindepth 1 -print)" "" "invalid inputs left target untouched"

    # Unsafe redirects, extra hop and truncated response.
    local scenario
    for scenario in unsafe-redirect-http unsafe-redirect-host unsafe-redirect-credentials \
        unsafe-redirect-port extra-hop truncated; do
        local starget="$dir/$scenario-target"
        mkdir -p "$starget"
        local slog="$dir/$scenario.log"
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE" \
            FIXTURE_CURL_SCENARIO="$scenario" FIXTURE_REQUEST_LOG="$slog" \
            FIXTURE_INSTALL_TARGET="$starget" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" \
            --release-url "$release_url" --zip-sha256 "$ZIP_SHA" \
            --installer-sha256 "$INSTALLER_SHA" 2>&1)" || rc=$?
        assert_fails "install-release $scenario" "$rc" "$output"
        assert_eq "$(find "$starget" -mindepth 1 -print)" "" "$scenario left target untouched"
        if [[ "$scenario" == "extra-hop" ]]; then
            assert_eq "$(grep -c '^https://github.com/dpalfery/work-hours/releases/download/' "$slog")" \
                "1" "install-release extra-hop stopped after initial request"
            assert_eq "$(grep -c '^https://release-assets.githubusercontent.com/' "$slog")" \
                "1" "install-release extra-hop stopped after first redirect"
        fi
    done

    # Installer and ZIP pin mismatches: neither extracts nor executes installer.
    local transport="$dir/mismatch"
    mkdir -p "$transport"
    /bin/cp "$SHARED_RELEASE/WorkHours.zip" "$transport/WorkHours.zip"
    /bin/cp "$SHARED_RELEASE/install-release.sh" "$transport/install-release.sh"
    local marker="$dir/installer-executed.marker"
    cat > "$transport/install.sh" <<SCRIPT
#!/bin/zsh
print -- pwned > "$marker"
SCRIPT
    local wrong_installer
    wrong_installer="$(print -- "different installer bytes" | shasum -a 256 | awk '{print $1}')"
    local wrong_zip
    wrong_zip="$(print -- "different zip bytes" | shasum -a 256 | awk '{print $1}')"

    for spec in "zip-mismatch|$wrong_zip|$INSTALLER_SHA" \
        "installer-mismatch|$ZIP_SHA|$wrong_installer"; do
        local name="${spec%%|*}"
        local rest="${spec#*|}"
        local zip_pin="${rest%%|*}"
        local installer_pin="${rest#*|}"
        local mtarget="$dir/$name-target"
        mkdir -p "$mtarget"
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$transport" \
            FIXTURE_INSTALL_TARGET="$mtarget" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" \
            --release-url "$release_url" --zip-sha256 "$zip_pin" \
            --installer-sha256 "$installer_pin" 2>&1)" || rc=$?
        assert_fails "$name" "$rc" "$output"
        assert_absent "$marker" "$name did not execute installer"
        assert_eq "$(find "$mtarget" -mindepth 1 -print)" "" "$name left target untouched"
    done

    # release.txt is metadata only: never requested, sourced or executed.
    local meta_transport="$dir/release-txt"
    mkdir -p "$meta_transport"
    /bin/cp "$SHARED_RELEASE/WorkHours.zip" "$meta_transport/WorkHours.zip"
    /bin/cp "$SHARED_RELEASE/install-release.sh" "$meta_transport/install-release.sh"
    /bin/cp "$SHARED_RELEASE/install.sh" "$meta_transport/install.sh"
    cat > "$meta_transport/release.txt" <<SCRIPT
#!/bin/zsh
print -- pwned > "$marker"
SCRIPT
    local metatarget="$dir/release-txt-target"
    local metalog="$dir/release-txt.log"
    mkdir -p "$metatarget"
    rc=0
    output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$meta_transport" \
        FIXTURE_REQUEST_LOG="$metalog" FIXTURE_INSTALL_TARGET="$metatarget" \
        /bin/zsh "$SHARED_RELEASE/install-release.sh" \
        --release-url "$release_url" --zip-sha256 "$ZIP_SHA" \
        --installer-sha256 "$INSTALLER_SHA" 2>&1)" || rc=$?
    (( rc == 0 )) || fail "install-release with malicious release.txt failed unexpectedly: $output"
    assert_absent "$marker" "release.txt was not sourced or executed"
    assert_not_contains "$(cat "$metalog")" "release.txt" "release.txt was not requested"
}

rejects_invalid_bundle() {
    ensure_shared_release
    shared_pins
    local release_url="https://github.com/dpalfery/work-hours/releases/download/v0.2.0"
    local dir="$TMP/invalid-bundle"
    mkdir -p "$dir"
    local rc output

    # Through install-release: invalid ZIP layouts and bundle properties.
    local zip_case
    for zip_case in missing-helper extra-root only-other-root unsafe-path symlink; do
        local tdir="$dir/zip-$zip_case"
        mkdir -p "$tdir"
        /bin/cp "$SHARED_RELEASE/WorkHours.zip" "$tdir/WorkHours.zip"
        /bin/cp "$SHARED_RELEASE/install-release.sh" "$tdir/install-release.sh"
        /bin/cp "$SHARED_RELEASE/install.sh" "$tdir/install.sh"
        case "$zip_case" in
            missing-helper)
                /usr/bin/zip -q -d "$tdir/WorkHours.zip" "Work Hours.app/Contents/Helpers/hoursctl"
                ;;
            extra-root)
                print -- "extra" > "$tdir/extra.txt"
                ( cd "$tdir" && /usr/bin/zip -q "WorkHours.zip" "extra.txt" )
                ;;
            only-other-root)
                local rebuild="$dir/rebuild-other-root"
                /bin/rm -rf "$rebuild"
                mkdir -p "$rebuild/Other.app/Contents/MacOS" "$rebuild/Other.app/Contents/Helpers"
                print -- x > "$rebuild/Other.app/Contents/MacOS/WorkHoursApp"
                print -- x > "$rebuild/Other.app/Contents/Helpers/hoursctl"
                print -- x > "$rebuild/Other.app/Contents/Info.plist"
                chmod +x "$rebuild/Other.app/Contents/MacOS/WorkHoursApp" "$rebuild/Other.app/Contents/Helpers/hoursctl"
                /bin/rm -f "$tdir/WorkHours.zip"
                ( cd "$rebuild" && /usr/bin/ditto -c -k --keepParent "Other.app" "$tdir/WorkHours.zip" )
                ;;
            unsafe-path)
                # Keep the valid shared ZIP, then append a `../` entry.
                # /usr/bin/zip drops `../` names, so python zipfile is
                # required for the unsafe-path check to be exercised.
                python3 - "$tdir/WorkHours.zip" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "a") as z:
    z.writestr("../evil.txt", "evil\n")
PY
                ;;
            symlink)
                # Append a symlink entry with Unix symlink mode bits.
                python3 - "$tdir/WorkHours.zip" <<'PY'
import stat, sys, zipfile
with zipfile.ZipFile(sys.argv[1], "a") as z:
    info = zipfile.ZipInfo("Work Hours.app/Contents/evil-link")
    info.external_attr = (stat.S_IFLNK | 0o777) << 16
    z.writestr(info, "/etc/passwd")
PY
                ;;
        esac
        local tzip_sha
        tzip_sha="$(shasum -a 256 "$tdir/WorkHours.zip" | awk '{print $1}')"
        local tinstaller_sha
        tinstaller_sha="$(shasum -a 256 "$tdir/install.sh" | awk '{print $1}')"
        local mtarget="$dir/zip-$zip_case-target"
        mkdir -p "$mtarget"
        rc=0
        output="$(env PATH="$BIN:$PATH" FIXTURE_TRANSPORT_DIR="$tdir" \
            FIXTURE_INSTALL_TARGET="$mtarget" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" \
            --release-url "$release_url" --zip-sha256 "$tzip_sha" \
            --installer-sha256 "$tinstaller_sha" 2>&1)" || rc=$?
        assert_fails "invalid ZIP $zip_case" "$rc" "$output"
        if [[ "$zip_case" == "unsafe-path" ]]; then
            assert_contains "$output" "unsafe path" "unsafe-path case fails on the unsafe-path check, not a missing entry"
        fi
        if [[ "$zip_case" == "symlink" ]]; then
            assert_contains "$output" "symbolic link" "symlink case fails before extraction on entry type"
        fi
        assert_eq "$(find "$mtarget" -mindepth 1 -print)" "" "invalid ZIP $zip_case left destination untouched"
    done

    local property_case
    for property_case in app-verify helper-verify signer team req-team plist-id helper-id app-arch helper-arch spctl-rejected spctl-unnotarized spctl-rejected-zero; do
        local envs=(
            PATH="$BIN:$PATH"
            FIXTURE_TRANSPORT_DIR="$SHARED_RELEASE"
            FIXTURE_INSTALL_TARGET="$dir/$property_case-target"
        )
        mkdir -p "$dir/$property_case-target"
        case "$property_case" in
            app-verify) envs+=(FIXTURE_FAIL_VERIFY=app) ;;
            helper-verify) envs+=(FIXTURE_FAIL_VERIFY=helper) ;;
            signer) envs+=(FIXTURE_SIGNER=apple-dev) ;;
            team) envs+=(FIXTURE_TEAM=BADTEAM) ;;
            req-team) envs+=(FIXTURE_REQ_TEAM=BADREQ) ;;
            plist-id) envs+=(FIXTURE_BUNDLE_ID=com.evil.workhours) ;;
            helper-id) envs+=(FIXTURE_HELPER_ID=evilhelper) ;;
            app-arch) envs+=(FIXTURE_APP_ARCHS=x86_64) ;;
            helper-arch) envs+=(FIXTURE_HELPER_ARCHS=x86_64) ;;
            spctl-rejected) envs+=(FIXTURE_FAIL_SPCTL=1) ;;
            spctl-unnotarized) envs+=(FIXTURE_SPCTL_SOURCE="Developer ID") ;;
            spctl-rejected-zero) envs+=(FIXTURE_FAIL_SPCTL=rejected-zero) ;;
        esac
        rc=0
        output="$(env "${envs[@]}" \
            /bin/zsh "$SHARED_RELEASE/install-release.sh" \
            --release-url "$release_url" --zip-sha256 "$ZIP_SHA" \
            --installer-sha256 "$INSTALLER_SHA" 2>&1)" || rc=$?
        assert_fails "install-release invalid bundle $property_case" "$rc" "$output"
        assert_eq "$(find "$dir/$property_case-target" -mindepth 1 -print)" "" \
            "invalid bundle $property_case left destination untouched"
    done

    # Direct install.sh --first-release also rechecks the staged bundle and
    # refuses every invalid identity/policy case without touching the target.
    local source="$dir/source-valid"
    make_fixture_app "$source" "direct-invalid-source"
    local direct_case
    for direct_case in signer team req-team plist-id helper-id app-arch helper-arch spctl-rejected spctl-unnotarized missing-helper; do
        local dsource="$source"
        if [[ "$direct_case" == "missing-helper" ]]; then
            dsource="$dir/source-missing-helper"
            /bin/cp -R "$source" "$dsource"
            /bin/rm -f "$dsource/Contents/Helpers/hoursctl"
        fi
        local dtarget="$dir/direct-$direct_case-target"
        mkdir -p "$dtarget"
        local denvs=(PATH="$BIN:$PATH")
        case "$direct_case" in
            signer) denvs+=(FIXTURE_SIGNER=apple-dev) ;;
            team) denvs+=(FIXTURE_TEAM=BADTEAM) ;;
            req-team) denvs+=(FIXTURE_REQ_TEAM=BADREQ) ;;
            plist-id) denvs+=(FIXTURE_BUNDLE_ID=com.evil.workhours) ;;
            helper-id) denvs+=(FIXTURE_HELPER_ID=evilhelper) ;;
            app-arch) denvs+=(FIXTURE_APP_ARCHS=x86_64) ;;
            helper-arch) denvs+=(FIXTURE_HELPER_ARCHS=x86_64) ;;
            spctl-rejected) denvs+=(FIXTURE_FAIL_SPCTL=1) ;;
            spctl-unnotarized) denvs+=(FIXTURE_SPCTL_SOURCE="Developer ID") ;;
        esac
        rc=0
        output="$(env "${denvs[@]}" \
            /bin/zsh "$ROOT/packaging/install.sh" --first-release \
            --source "$dsource" --target "$dtarget" --no-start 2>&1)" || rc=$?
        assert_fails "install.sh first-release invalid $direct_case" "$rc" "$output"
        assert_eq "$(find "$dtarget" -mindepth 1 -print)" "" \
            "install.sh invalid $direct_case left destination untouched"
    done
}

refuses_existing_app() {
    ensure_real_helper
    local dir="$TMP/refuses-existing"
    mkdir -p "$dir"
    local source="$dir/source"
    make_fixture_app "$source" "new-release-payload"
    local home="$dir/home"
    mkdir -p "$home/Library/Application Support/WorkHours"
    print -- "keep-data" > "$home/Library/Application Support/WorkHours/state"

    # Existing app directory is refuted and never overwritten, nested into or deleted.
    local target="$dir/target-existing"
    local existing="$target/Work Hours.app"
    mkdir -p "$existing/Contents"
    print -- "prior-app-payload" > "$existing/Contents/prior.txt"
    local output rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        /bin/zsh "$ROOT/packaging/install.sh" --first-release \
        --source "$source" --target "$target" --no-start 2>&1)" || rc=$?
    assert_fails "existing destination refused" "$rc" "$output"
    assert_contains "$output" "refus" "existing destination diagnosis"
    assert_eq "$(cat "$existing/Contents/prior.txt")" "prior-app-payload" "existing app preserved"
    assert_absent "$existing/Contents/Resources/fixture-data" "existing app not overwritten"
    assert_absent "$existing/Work Hours.app" "did not nest a new app inside existing app"
    assert_eq "$(find "$target" -mindepth 1 -maxdepth 1 -print | wc -l | tr -d ' ')" "1" \
        "only existing app remains in target"
    assert_eq "$(cat "$home/Library/Application Support/WorkHours/state")" "keep-data" "app data preserved"

    # Dangling symlink at destination is refused and left exactly as it was.
    local link_target="$dir/target-link"
    mkdir -p "$link_target"
    local dangling="$link_target/Work Hours.app"
    ln -s "$link_target/missing-target" "$dangling"
    rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        /bin/zsh "$ROOT/packaging/install.sh" --first-release \
        --source "$source" --target "$link_target" --no-start 2>&1)" || rc=$?
    assert_fails "dangling destination symlink refused" "$rc" "$output"
    assert_contains "$output" "refus" "dangling symlink diagnosis"
    [[ -L "$dangling" ]] || fail "dangling symlink was removed"
    assert_eq "$(readlink "$dangling")" "$link_target/missing-target" "dangling symlink target preserved"
    assert_absent "$link_target/missing-target" "dangling symlink target not created"
    assert_absent "$dangling/Work Hours.app" "did not follow or nest into dangling symlink"
    assert_eq "$(find "$link_target" -mindepth 1 -maxdepth 1 -print | wc -l | tr -d ' ')" "1" \
        "only dangling symlink remains in target"
}

refuses_destination_created_during_publish() {
    ensure_real_helper
    local dir="$TMP/race"
    mkdir -p "$dir"
    local source="$dir/source"
    make_fixture_app "$source" "staged-release"
    local target="$dir/target"
    mkdir -p "$target"
    local marker="$dir/spctl-called"
    local race_dest="$target/Work Hours.app"
    local output rc=0
    output="$(env PATH="$BIN:$PATH" \
        FIXTURE_RACE_DEST="$race_dest" FIXTURE_RACE_MARKER="$marker" \
        FIXTURE_RACE_CONTENT="competing-destination-data" \
        /bin/zsh "$ROOT/packaging/install.sh" --first-release \
        --source "$source" --target "$target" --no-start 2>&1)" || rc=$?
    assert_fails "concurrently created destination refused" "$rc" "$output"
    assert_contains "$output" "conflict" "race reports conflict evidence"
    assert_contains "$output" "left untouched" "race report says existing path left untouched"
    [[ -f "$marker" ]] || fail "race fixture did not reach the pre-rename verification"
    assert_eq "$(cat "$race_dest/Contents/competitor.txt")" "competing-destination-data" \
        "competing destination preserved byte-for-byte"
    assert_absent "$race_dest/Contents/Resources/fixture-data" "competing destination not overwritten"
    assert_absent "$race_dest/Work Hours.app" "staged app not nested into competing destination"
    assert_eq "$(find "$target" -mindepth 1 -maxdepth 1 -name '.Work Hours.app.stage.*' -print)" "" \
        "attempt-owned staging removed after conflict"
    assert_eq "$(find "$target" -mindepth 1 -maxdepth 1 ! -name 'Work Hours.app' -print)" "" \
        "only competing destination remains in target"
}

cleans_failed_first_install() {
    ensure_real_helper
    local dir="$TMP/failed-install"
    mkdir -p "$dir"
    local source="$dir/source"
    make_fixture_app "$source" "source-payload"
    local source_hash
    source_hash="$(find "$source" -type f -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256 | awk '{print $1}')"

    # Stage copy failure cleans only the attempt-owned scratch.
    local stage_fail_target="$dir/stage-fail-target"
    mkdir -p "$stage_fail_target"
    print -- "sentinel" > "$stage_fail_target/sentinel.txt"
    local output rc=0
    output="$(env PATH="$BIN:$PATH" FIXTURE_DITTO_FAIL_STAGE=1 \
        /bin/zsh "$ROOT/packaging/install.sh" --first-release \
        --source "$source" --target "$stage_fail_target" --no-start 2>&1)" || rc=$?
    assert_fails "stage copy failure" "$rc" "$output"
    assert_absent "$stage_fail_target/Work Hours.app" "stage failure published nothing"
    assert_eq "$(find "$stage_fail_target" -mindepth 1 -maxdepth 1 -name '.Work Hours.app.stage.*' -print)" "" \
        "stage failure removed attempt-owned scratch"
    assert_eq "$(cat "$stage_fail_target/sentinel.txt")" "sentinel" "stage failure left sibling data untouched"

    # Prepublication interruption during staging and during verification
    # removes only the attempt-owned scratch.
    local interrupt_case
    for interrupt_case in stage verify; do
        local itarget="$dir/interrupt-$interrupt_case-target"
        mkdir -p "$itarget"
        print -- "sentinel-$interrupt_case" > "$itarget/sentinel.txt"
        local ienvs=(PATH="$BIN:$PATH")
        if [[ "$interrupt_case" == "stage" ]]; then
            ienvs+=(FIXTURE_INTERRUPT_STAGE=1)
        else
            ienvs+=(FIXTURE_INTERRUPT_ON_SPCTL=1)
        fi
        rc=0
        output="$(env "${ienvs[@]}" \
            /bin/zsh "$ROOT/packaging/install.sh" --first-release \
            --source "$source" --target "$itarget" --no-start 2>&1)" || rc=$?
        assert_fails "prepublication interruption ($interrupt_case)" "$rc" "$output"
        assert_absent "$itarget/Work Hours.app" "interruption ($interrupt_case) published nothing"
        assert_eq "$(find "$itarget" -mindepth 1 -maxdepth 1 -name '.Work Hours.app.stage.*' -print)" "" \
            "interruption ($interrupt_case) removed attempt-owned scratch"
        assert_eq "$(cat "$itarget/sentinel.txt")" "sentinel-$interrupt_case" \
            "interruption ($interrupt_case) left sibling data untouched"
    done

    # Postpublication verification failure reports the installed bundle for
    # owner inspection and does not delete a destination that may have been replaced.
    local publish_target="$dir/publish-fail-target"
    mkdir -p "$publish_target"
    print -- "sentinel-publish" > "$publish_target/sentinel.txt"
    local dest="$publish_target/Work Hours.app"
    rc=0
    output="$(env PATH="$BIN:$PATH" FIXTURE_FAIL_VERIFY_EXACT="$dest" \
        /bin/zsh "$ROOT/packaging/install.sh" --first-release \
        --source "$source" --target "$publish_target" --no-start 2>&1)" || rc=$?
    assert_fails "postpublication verification failure" "$rc" "$output"
    assert_contains "$output" "$dest" "postpublication failure reports the published path"
    assert_contains "$output" "owner inspection" "postpublication failure asks for owner inspection"
    assert_contains "$output" "uninstall" "postpublication failure mentions confirmed uninstall"
    assert_present "$dest" "postpublication failure leaves published bundle in place"
    assert_eq "$(cat "$dest/Contents/Resources/fixture-data")" "source-payload" \
        "postpublication failure did not delete or mutate installed bundle"
    assert_eq "$(find "$publish_target" -mindepth 1 -maxdepth 1 -name '.Work Hours.app.stage.*' -print)" "" \
        "postpublication failure removed attempt-owned scratch"
    assert_eq "$(cat "$publish_target/sentinel.txt")" "sentinel-publish" \
        "postpublication failure left sibling data untouched"

    assert_eq "$(find "$source" -type f -exec shasum -a 256 {} + | LC_ALL=C sort | shasum -a 256 | awk '{print $1}')" \
        "$source_hash" "failed attempts left source untouched"
}

preserves_legacy_install() {
    ensure_real_helper
    local dir="$TMP/legacy"
    local home="$dir/home"
    mkdir -p "$home/Library/Application Support/WorkHours"
    print -- "legacy-app-data" > "$home/Library/Application Support/WorkHours/state"
    local source="$dir/source"
    make_fixture_app "$source" "legacy-payload-v1"
    local source2="$dir/source2"
    make_fixture_app "$source2" "legacy-payload-v2"

    # Legacy default target (~/Applications) with --no-start under doubles.
    local openlog="$dir/open.log"
    local output rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" FIXTURE_OPEN_LOG="$openlog" \
        /bin/zsh "$ROOT/packaging/install.sh" --source "$source" --no-start 2>&1)" || rc=$?
    (( rc == 0 )) || fail "legacy default install failed (rc=$rc): $output"
    local default_dest="$home/Applications/Work Hours.app"
    assert_eq "$(cat "$default_dest/Contents/Resources/fixture-data")" "legacy-payload-v1" \
        "legacy default installed into ~/Applications"
    if [[ -f "$openlog" ]]; then
        assert_eq "$(cat "$openlog")" "" "--no-start did not launch legacy app"
    fi
    assert_eq "$(cat "$home/Library/Application Support/WorkHours/state")" "legacy-app-data" \
        "legacy install left app data untouched"

    # Legacy explicit target replaces an earlier copy, and default launch still works.
    local target="$dir/target"
    mkdir -p "$target"
    local openlog2="$dir/open2.log"
    rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" FIXTURE_OPEN_LOG="$openlog2" \
        /bin/zsh "$ROOT/packaging/install.sh" --source "$source2" --target "$target" 2>&1)" || rc=$?
    (( rc == 0 )) || fail "legacy explicit target install failed (rc=$rc): $output"
    local dest="$target/Work Hours.app"
    assert_eq "$(cat "$dest/Contents/Resources/fixture-data")" "legacy-payload-v2" \
        "legacy installed explicit target"
    assert_contains "$(cat "$openlog2")" "$dest" "legacy default starts installed app"
    assert_eq "$(find "$target" -mindepth 1 -maxdepth 1 -name '.Work Hours.app.*' -print)" "" \
        "legacy install left no stage or backup"

    # Legacy replacement of an existing copy still works.
    rc=0
    output="$(env PATH="$BIN:$PATH" HOME="$home" \
        /bin/zsh "$ROOT/packaging/install.sh" --source "$source" --target "$target" --no-start 2>&1)" || rc=$?
    (( rc == 0 )) || fail "legacy replacement failed (rc=$rc): $output"
    assert_eq "$(cat "$dest/Contents/Resources/fixture-data")" "legacy-payload-v1" \
        "legacy replacement installed the new copy"
}

# ---- runner ---------------------------------------------------------------

syntax_ok=1
for script in "$ROOT/packaging/curl-install-recipe.sh" \
    "$ROOT/packaging/install-release.sh" \
    "$ROOT/packaging/install.sh" \
    "$ROOT/packaging/test-install-release.sh"; do
    if [[ -f "$script" ]] && zsh -n "$script"; then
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

run_case installs_verified_assets
run_case rejects_untrusted_bootstrap
run_case rejects_untrusted_downloads
run_case rejects_invalid_bundle
run_case refuses_existing_app
run_case refuses_destination_created_during_publish
run_case cleans_failed_first_install
run_case preserves_legacy_install

TOTAL_CASES=8
print -- "Tests: $FAILED failed, $TOTAL_CASES total"
if (( FAILED > 0 || syntax_ok == 0 )); then
    print -u2 -- "FAILED: $FAILED test case(s); zsh syntax ok=$syntax_ok"
    exit 1
fi
print -- "all install-release regression checks passed"
