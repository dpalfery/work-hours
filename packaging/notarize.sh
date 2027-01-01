#!/bin/zsh
set -euo pipefail

# Notarizes dist/Work Hours.app with a named notarytool keychain profile,
# requires an explicit Apple Accepted result, staples and validates the ticket,
# and publishes dist/WorkHours.zip only after the stapled archive is ready.
# Run after packaging/build.sh. Credentials live only in the keychain; this
# script never stores or prints them. Usage: packaging/notarize.sh [--profile NAME] [--app APP]

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Work Hours"
TEAM_ID="J2UNNQ466J"
PROFILE="${NOTARYTOOL_PROFILE:-workhours-notary}"
APP="$ROOT/dist/$APP_NAME.app"
ZIP="$ROOT/dist/WorkHours.zip"
SCRATCH=""

usage() {
    cat <<EOF
usage: packaging/notarize.sh [--profile NAME] [--app APP]

  --profile NAME   notarytool keychain profile (default: $PROFILE)
  --app APP        app bundle to notarize (default: dist/Work Hours.app)
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

cleanup() {
    local rc=$?
    if [[ -n "${SCRATCH:-}" && -d "${SCRATCH:-}" ]]; then
        rm -rf "${SCRATCH:?}" 2>/dev/null || true
    fi
    return $rc
}

while (( $# > 0 )); do
    case "$1" in
        --profile)
            (( $# >= 2 )) || die "notarize: --profile needs a name"
            PROFILE="$2"
            shift 2
            ;;
        --profile=*)
            PROFILE="${1#--profile=}"
            shift
            ;;
        --app)
            (( $# >= 2 )) || die "notarize: --app needs a path"
            APP="$2"
            shift 2
            ;;
        --app=*)
            APP="${1#--app=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            die "notarize: unknown option: $1"
            ;;
    esac
done

[[ -n "$PROFILE" ]] || die "notarize: profile name is empty"

# Remove a stale final archive before preflight, without following a symlink
# or deleting a directory at the fixed final path.
if [[ -L "$ZIP" ]]; then
    die "notarize: refusing to remove symlink at $ZIP"
fi
if [[ -d "$ZIP" ]]; then
    die "notarize: refusing to remove directory at $ZIP"
fi
if [[ -e "$ZIP" ]]; then
    rm -f -- "$ZIP" || die "notarize: could not remove stale $ZIP"
fi

trap cleanup EXIT
trap 'exit 130' INT TERM HUP

verify_developer_id() {
    local app_path="$1" context="$2"
    if ! codesign --verify --strict "$app_path" >/dev/null 2>&1; then
        die "notarize: $context at $app_path does not pass codesign --verify --strict"
    fi
    local dvv
    if ! dvv="$(codesign -dvv "$app_path" 2>&1)"; then
        die "notarize: could not read the signature of $context at $app_path"
    fi
    if ! print -r -- "$dvv" | grep -q '^Authority=Developer ID Application:'; then
        die "notarize: $context is not signed with a Developer ID certificate, which Apple requires (rebuild with packaging/build.sh)"
    fi
}

[[ -d "$APP" ]] || die "notarize: app not found at $APP (run packaging/build.sh first)"
[[ "$APP" == *.app ]] || die "notarize: not an app bundle: $APP"
verify_developer_id "$APP" "the app"

# notarytool fails locally when the named keychain profile is missing.
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    cat -u >&2 <<EOF
error: notarize: notarytool keychain profile "$PROFILE" was not found (or could not be used).

Create it once on this Mac with an app-specific password from
https://account.apple.com (Sign-In and Security > App-Specific Passwords).
Run:

  xcrun notarytool store-credentials "$PROFILE" --team-id "$TEAM_ID"

Enter your Apple ID and the app-specific password at the interactive prompts.
notarytool stores the credentials in your keychain; never put a password on
the command line, in a file, or in this repository.
Then run: packaging/notarize.sh --profile "$PROFILE"
EOF
    exit 1
fi

mkdir -p "${ZIP:h}"
SCRATCH="$(mktemp -d "${ZIP:h}/.notarize.XXXXXX")" ||
    die "notarize: could not create private scratch directory beside $ZIP"

SUBMIT_ZIP="$SCRATCH/submit.zip"
FINAL_ARCHIVE="$SCRATCH/WorkHours.zip"

print -- "Creating submission archive..."
if ! ditto -c -k --keepParent "$APP" "$SUBMIT_ZIP"; then
    die "notarize: failed to create the submission archive"
fi
[[ -f "$SUBMIT_ZIP" ]] || die "notarize: failed to create the submission archive"

print -- "Submitting to Apple notary service (profile: $PROFILE)..."
if ! notary_output="$(xcrun notarytool submit "$SUBMIT_ZIP" --keychain-profile "$PROFILE" --wait 2>&1)"; then
    [[ -n "$notary_output" ]] && print -u2 -- "$notary_output"
    die "notarize: Apple notary submission failed"
fi
[[ -n "$notary_output" ]] && print -- "$notary_output"
typeset -a NOTARY_STATUSES
NOTARY_STATUSES=()
while IFS= read -r status_line; do
    [[ -n "$status_line" ]] && NOTARY_STATUSES+=("$status_line")
done < <(print -r -- "$notary_output" |
    sed -nE 's/.*status"?[[:space:]]*:[[:space:]]*"?([A-Za-z]+).*/\1/p')
if [[ "${NOTARY_STATUSES[-1]:-}" != "Accepted" ]]; then
    die "notarize: Apple did not return a final Accepted status for this submission"
fi

print -- "Stapling the ticket..."
if ! xcrun stapler staple "$APP"; then
    die "notarize: stapling the ticket failed"
fi
if ! xcrun stapler validate "$APP"; then
    die "notarize: validating the stapled ticket failed"
fi
verify_developer_id "$APP" "the stapled app"

# Form the distributable archive in scratch after stapling so the pre-staple
# submission ZIP is never published under the final filename.
print -- "Creating final archive..."
if ! ditto -c -k --keepParent "$APP" "$FINAL_ARCHIVE"; then
    die "notarize: failed to create the final stapled archive"
fi
[[ -f "$FINAL_ARCHIVE" ]] || die "notarize: failed to create the final stapled archive"

if [[ -L "$ZIP" ]]; then
    die "notarize: refusing to publish over symlink at $ZIP"
fi
if [[ -d "$ZIP" ]]; then
    die "notarize: refusing to publish over directory at $ZIP"
fi
if ! mv -f "$FINAL_ARCHIVE" "$ZIP"; then
    die "notarize: failed to publish final archive to $ZIP"
fi

print -- "Notarized and stapled: $APP"
print -- "Zip: $ZIP"
