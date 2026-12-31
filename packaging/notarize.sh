#!/bin/zsh
set -euo pipefail

# Notarizes dist/Work Hours.app with a named notarytool keychain profile,
# staples the ticket and writes dist/WorkHours.zip. Run after packaging/build.sh.
# Credentials live only in the keychain; this script never stores or prints them.
# Usage: packaging/notarize.sh [--profile NAME] [--app APP]

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Work Hours"
TEAM_ID="J2UNNQ466J"
PROFILE="${NOTARYTOOL_PROFILE:-workhours-notary}"
APP="$ROOT/dist/$APP_NAME.app"
ZIP="$ROOT/dist/WorkHours.zip"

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

while (( $# > 0 )); do
    case "$1" in
        --profile)
            (( $# >= 2 )) || die "--profile needs a name"
            PROFILE="$2"
            shift 2
            ;;
        --profile=*)
            PROFILE="${1#--profile=}"
            shift
            ;;
        --app)
            (( $# >= 2 )) || die "--app needs a path"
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
            die "unknown option: $1"
            ;;
    esac
done

[[ -n "$PROFILE" ]] || die "profile name is empty"
[[ -d "$APP" ]] || die "app not found at $APP (run packaging/build.sh first)"
[[ "$APP" == *.app ]] || die "not an app bundle: $APP"
codesign --verify --strict "$APP" || die "the app at $APP does not pass codesign --verify --strict"
codesign -dvv "$APP" 2>&1 | grep -q '^Authority=Developer ID Application:' ||
    die "the app is not signed with a Developer ID certificate, which Apple requires (rebuild with packaging/build.sh)"

# notarytool fails locally when the named keychain profile is missing.
if ! xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
    cat -u >&2 <<EOF
error: notarytool keychain profile "$PROFILE" was not found (or could not be used).

Create it once on this Mac with an app-specific password from
https://account.apple.com (Sign-In and Security > App-Specific Passwords):

  xcrun notarytool store-credentials "$PROFILE" \\
      --apple-id "<your Apple ID>" \\
      --team-id "$TEAM_ID" \\
      --password "<app-specific password>"

notarytool stores the password in your keychain. Never put it in a file or this repository.
Then run: packaging/notarize.sh --profile "$PROFILE"
EOF
    exit 1
fi

mkdir -p "$(dirname "$ZIP")"
rm -f "$ZIP"
print -- "Creating $ZIP..."
ditto -c -k --keepParent "$APP" "$ZIP"

print -- "Submitting to Apple notary service (profile: $PROFILE)..."
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait

print -- "Stapling the ticket..."
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"

# Re-create the zip after stapling so the distributed archive carries the ticket.
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

print -- "Notarized and stapled: $APP"
print -- "Zip: $ZIP"
