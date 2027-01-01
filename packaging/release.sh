#!/bin/zsh
set -euo pipefail

# Prepares one qualified release payload from a clean full-history checkout.
# Usage:
#   packaging/release.sh --commit <full-sha> --version <MAJOR.MINOR.PATCH> \
#       --previous-build <integer> --target-arch <arm64|x86_64> \
#       --output <new-private-dir>
#
# It validates the committed release identity (D8), builds and signs with
# packaging/build.sh, notarizes and staples with packaging/notarize.sh, and
# assembles the D7 payload in a private stage before publishing the new output
# directory. It never creates, moves or pushes tags and never calls GitHub.
# The output directory must not exist. A failing run removes its stage, the
# fixed dist/WorkHours.zip publish path, and leaves no partial release output.

ROOT="${0:A:h:h}"
CALLER_PWD="$PWD"
cd "$ROOT"

APP_NAME="Work Hours"
BUNDLE_ID="com.dpalfery.workhours"
TEAM_ID="J2UNNQ466J"
APP="$ROOT/dist/$APP_NAME.app"
PLIST="$APP/Contents/Info.plist"
MAIN_BIN="$APP/Contents/MacOS/WorkHoursApp"
HELPER_BIN="$APP/Contents/Helpers/hoursctl"
FINAL_ZIP="$ROOT/dist/WorkHours.zip"

COMMIT=""
VERSION=""
PREVIOUS_BUILD=""
TARGET_ARCH=""
OUTPUT=""
STAGE=""
LOCK_DIR=""

usage() {
    cat <<EOF
usage: packaging/release.sh --commit SHA --version X.Y.Z \\
           --previous-build N --target-arch arm64|x86_64 --output DIR

  --commit SHA          exact full git commit SHA of this clean checkout
  --version X.Y.Z       release version; must match committed VERSION
  --previous-build N    highest previously distributed CFBundleVersion
  --target-arch ARCH    required Mach-O slice: arm64 or x86_64
  --output DIR          new directory that will receive the D7 payload

Produces DIR/WorkHours.zip, DIR/install-release.sh, DIR/install.sh and
DIR/release.txt. DIR must not already exist.
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

cleanup() {
    local rc=$?
    if [[ -n "${STAGE:-}" && -d "${STAGE:-}" ]]; then
        rm -rf "${STAGE:?}" 2>/dev/null || true
    fi
    if [[ -n "${LOCK_DIR:-}" && -d "${LOCK_DIR:-}" ]]; then
        rmdir "${LOCK_DIR:?}" 2>/dev/null || true
    fi
    if (( rc != 0 )) && [[ -n "${LOCK_DIR:-}" ]]; then
        if [[ -L "$FINAL_ZIP" || -d "$FINAL_ZIP" ]]; then
            :
        elif [[ -e "$FINAL_ZIP" ]]; then
            rm -f -- "$FINAL_ZIP" 2>/dev/null || true
        fi
    fi
    return $rc
}

while (( $# > 0 )); do
    case "$1" in
        --commit)
            (( $# >= 2 )) || die "options: --commit needs a full SHA"
            COMMIT="$2"
            shift 2
            ;;
        --commit=*)
            COMMIT="${1#--commit=}"
            shift
            ;;
        --version)
            (( $# >= 2 )) || die "options: --version needs a MAJOR.MINOR.PATCH value"
            VERSION="$2"
            shift 2
            ;;
        --version=*)
            VERSION="${1#--version=}"
            shift
            ;;
        --previous-build)
            (( $# >= 2 )) || die "options: --previous-build needs an integer"
            PREVIOUS_BUILD="$2"
            shift 2
            ;;
        --previous-build=*)
            PREVIOUS_BUILD="${1#--previous-build=}"
            shift
            ;;
        --target-arch)
            (( $# >= 2 )) || die "options: --target-arch needs arm64 or x86_64"
            TARGET_ARCH="$2"
            shift 2
            ;;
        --target-arch=*)
            TARGET_ARCH="${1#--target-arch=}"
            shift
            ;;
        --output)
            (( $# >= 2 )) || die "options: --output needs a new directory path"
            OUTPUT="$2"
            shift 2
            ;;
        --output=*)
            OUTPUT="${1#--output=}"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            die "options: unknown option: $1"
            ;;
    esac
done

[[ -n "$COMMIT" ]] || die "options: --commit is required"
[[ "$COMMIT" =~ '^[0-9a-f]{40}$' ]] || die "options: --commit must be a full 40-character lowercase SHA"
[[ -n "$VERSION" ]] || die "options: --version is required"
[[ "$VERSION" =~ '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' ]] ||
    die "options: --version must be MAJOR.MINOR.PATCH without leading zeros"
[[ -n "$PREVIOUS_BUILD" ]] || die "options: --previous-build is required"
[[ "$PREVIOUS_BUILD" =~ '^(0|[1-9][0-9]{0,17})$' ]] ||
    die "options: --previous-build must be a non-negative integer (at most 18 digits, no leading zeros)"
[[ -n "$TARGET_ARCH" ]] || die "options: --target-arch is required"
[[ "$TARGET_ARCH" == "arm64" || "$TARGET_ARCH" == "x86_64" ]] ||
    die "options: --target-arch must be arm64 or x86_64"
[[ -n "$OUTPUT" ]] || die "options: --output is required"

case "$OUTPUT" in
    /*) ;;
    *) OUTPUT="$CALLER_PWD/$OUTPUT" ;;
esac
OUTPUT="${OUTPUT%/}"
[[ "$OUTPUT" != "/" && -n "$OUTPUT" ]] || die "options: --output must name a new directory"
OUTPUT_PARENT="${OUTPUT:h}"
OUTPUT_NAME="${OUTPUT:t}"

trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# ---- preflight ------------------------------------------------------------

if ! git rev-parse --git-dir >/dev/null 2>&1; then
    die "preflight: not a git checkout: $ROOT"
fi

if ! STATUS="$(git status --porcelain --untracked-files=all)"; then
    die "preflight: could not read git status"
fi
[[ -z "$STATUS" ]] ||
    die "preflight: checkout is not clean; commit or remove local changes before releasing"

if ! HEAD_SHA="$(git rev-parse HEAD 2>/dev/null)"; then
    die "preflight: could not determine checkout HEAD"
fi
[[ "$HEAD_SHA" == "$COMMIT" ]] ||
    die "preflight: checkout HEAD $HEAD_SHA does not match --commit $COMMIT"

if ! SHALLOW="$(git rev-parse --is-shallow-repository 2>/dev/null)"; then
    die "preflight: could not determine whether checkout is shallow"
fi
[[ "$SHALLOW" == "false" ]] ||
    die "preflight: shallow clone is not allowed; use a full-history checkout"

for required in packaging/build.sh packaging/notarize.sh packaging/install.sh packaging/install-release.sh; do
    [[ -f "$ROOT/$required" ]] || die "preflight: missing required file $required"
    [[ -x "$ROOT/$required" ]] || die "preflight: required script is not executable: $required"
done

if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
    die "preflight: output already exists: $OUTPUT"
fi
[[ -d "$OUTPUT_PARENT" ]] || die "preflight: output parent directory does not exist: $OUTPUT_PARENT"
[[ -w "$OUTPUT_PARENT" ]] || die "preflight: output parent directory is not writable: $OUTPUT_PARENT"

# ---- identity (D8) --------------------------------------------------------

if ! COMMITTED_VERSION="$(git show "$COMMIT:VERSION" 2>/dev/null)"; then
    die "identity: committed VERSION is missing at $COMMIT"
fi
COMMITTED_VERSION="$(print -r -- "$COMMITTED_VERSION" | tr -d '[:space:]')"
[[ "$COMMITTED_VERSION" == "$VERSION" ]] ||
    die "identity: committed VERSION ($COMMITTED_VERSION) does not match --version ($VERSION)"

TAG_REF="refs/tags/v$VERSION"
if git rev-parse -q --verify "$TAG_REF" >/dev/null 2>&1; then
    if ! TAG_COMMIT="$(git rev-parse -q --verify "${TAG_REF}^{commit}" 2>/dev/null)"; then
        die "identity: cannot resolve local tag v$VERSION to a commit"
    fi
    [[ "$TAG_COMMIT" == "$COMMIT" ]] ||
        die "identity: local tag v$VERSION points to $TAG_COMMIT, expected $COMMIT"
fi

if ! COMMIT_COUNT="$(git rev-list --count HEAD 2>/dev/null)"; then
    die "identity: could not count commits for the release build number"
fi
[[ "$COMMIT_COUNT" =~ '^[0-9]{1,18}$' ]] || die "identity: commit count is not a supported integer"
EXPECTED_BUILD="$(( COMMIT_COUNT + 100 ))"
if (( EXPECTED_BUILD <= PREVIOUS_BUILD )); then
    die "identity: build $EXPECTED_BUILD for $COMMIT does not exceed --previous-build $PREVIOUS_BUILD; old commit or baseline"
fi

# Serialize preparation per checkout because the legacy build writes fixed dist paths.
mkdir -p "$ROOT/.build"
lock_candidate="$ROOT/.build/release-prepare.lock"
if ! mkdir "$lock_candidate" 2>/dev/null; then
    die "preflight: another release preparation is already running in this checkout"
fi
LOCK_DIR="$lock_candidate"

# ---- build and checks -----------------------------------------------------

print -- "Building qualified checkout $COMMIT..."
if ! zsh "$ROOT/packaging/build.sh"; then
    die "build: packaging/build.sh failed"
fi

[[ -d "$APP" ]] || die "build: build did not produce $APP"
[[ -x "$MAIN_BIN" ]] || die "build: WorkHoursApp binary is missing or not executable"
[[ -x "$HELPER_BIN" ]] || die "build: hoursctl helper is missing or not executable"
[[ -f "$PLIST" ]] || die "build: Info.plist is missing"

if ! BUNDLE_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST" 2>/dev/null)"; then
    die "build: cannot read CFBundleShortVersionString"
fi
if ! BUILT_BUILD="$(plutil -extract CFBundleVersion raw -o - "$PLIST" 2>/dev/null)"; then
    die "build: cannot read CFBundleVersion"
fi
if ! BUNDLE_ID_ACTUAL="$(plutil -extract CFBundleIdentifier raw -o - "$PLIST" 2>/dev/null)"; then
    die "signing: cannot read CFBundleIdentifier"
fi

[[ "$BUNDLE_VERSION" == "$VERSION" ]] ||
    die "build: CFBundleShortVersionString ($BUNDLE_VERSION) does not match --version ($VERSION)"
[[ "$BUILT_BUILD" =~ '^(0|[1-9][0-9]{0,17})$' ]] ||
    die "build: CFBundleVersion is not a supported integer: $BUILT_BUILD"
(( BUILT_BUILD > PREVIOUS_BUILD )) ||
    die "build: CFBundleVersion $BUILT_BUILD does not exceed --previous-build $PREVIOUS_BUILD"

if ! APP_ARCH_OUTPUT="$(lipo -archs "$MAIN_BIN" 2>/dev/null)" || [[ -z "$APP_ARCH_OUTPUT" ]]; then
    die "build: cannot read WorkHoursApp Mach-O architectures"
fi
if ! HELPER_ARCH_OUTPUT="$(lipo -archs "$HELPER_BIN" 2>/dev/null)" || [[ -z "$HELPER_ARCH_OUTPUT" ]]; then
    die "build: cannot read hoursctl Mach-O architectures"
fi
typeset -a APP_ARCHS HELPER_ARCHS COMMON_ARCHS
APP_ARCHS=(${=APP_ARCH_OUTPUT})
HELPER_ARCHS=(${=HELPER_ARCH_OUTPUT})
(( ${APP_ARCHS[(Ie)$TARGET_ARCH]} > 0 )) ||
    die "build: WorkHoursApp lacks required target architecture $TARGET_ARCH (found: $APP_ARCH_OUTPUT)"
(( ${HELPER_ARCHS[(Ie)$TARGET_ARCH]} > 0 )) ||
    die "build: hoursctl lacks required target architecture $TARGET_ARCH (found: $HELPER_ARCH_OUTPUT)"
COMMON_ARCHS=()
for arch in ${(ou)APP_ARCHS}; do
    if (( ${HELPER_ARCHS[(Ie)$arch]} > 0 )); then
        COMMON_ARCHS+=("$arch")
    fi
done
(( ${#COMMON_ARCHS[@]} > 0 )) || die "build: app and helper share no Mach-O architectures"
ARCHITECTURES="${(j: :)COMMON_ARCHS}"

# ---- signature checks -----------------------------------------------------

[[ "$BUNDLE_ID_ACTUAL" == "$BUNDLE_ID" ]] ||
    die "signing: bundle ID is $BUNDLE_ID_ACTUAL, expected $BUNDLE_ID"

verify_developer_id() {
    local context="$1"
    local dvv req helper_dvv helper_req
    local count line
    if ! codesign --verify --strict "$APP" >/dev/null 2>&1; then
        die "signing: app fails codesign --verify --strict ($context)"
    fi
    if ! codesign --verify --strict "$HELPER_BIN" >/dev/null 2>&1; then
        die "signing: helper fails codesign --verify --strict ($context)"
    fi
    if ! dvv="$(codesign -dvv "$APP" 2>&1)"; then
        die "signing: cannot inspect app signature ($context)"
    fi
    count="$(print -r -- "$dvv" | grep -c '^Authority=Developer ID Application:' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: app must have one Developer ID Application authority ($context)"
    count="$(print -r -- "$dvv" | grep -c '^TeamIdentifier=' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: app must have one Developer ID team line ($context)"
    print -r -- "$dvv" | grep -q "^TeamIdentifier=$TEAM_ID\$" ||
        die "signing: app Developer ID team is not $TEAM_ID ($context)"
    count="$(print -r -- "$dvv" | grep -c '^Identifier=' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: app must have one bundle ID line ($context)"
    print -r -- "$dvv" | grep -q "^Identifier=$BUNDLE_ID\$" ||
        die "signing: app bundle ID is not $BUNDLE_ID ($context)"
    if ! helper_dvv="$(codesign -dvv "$HELPER_BIN" 2>&1)"; then
        die "signing: cannot inspect helper signature ($context)"
    fi
    count="$(print -r -- "$helper_dvv" | grep -c '^Authority=Developer ID Application:' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: helper must have one Developer ID Application authority ($context)"
    count="$(print -r -- "$helper_dvv" | grep -c '^TeamIdentifier=' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: helper must have one Developer ID team line ($context)"
    print -r -- "$helper_dvv" | grep -q "^TeamIdentifier=$TEAM_ID\$" ||
        die "signing: helper Developer ID team is not $TEAM_ID ($context)"
    count="$(print -r -- "$helper_dvv" | grep -c '^Identifier=' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: helper must have one identifier line ($context)"
    print -r -- "$helper_dvv" | grep -q '^Identifier=hoursctl$' ||
        die "signing: helper identifier is not hoursctl ($context)"
    if ! req="$(codesign -d -r- "$APP" 2>&1)"; then
        die "signing: cannot read app designated requirement ($context)"
    fi
    count="$(print -r -- "$req" | grep -c '^designated =>' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: app designated requirement must have one designated line ($context)"
    line="$(print -r -- "$req" | grep '^designated =>' || true)"
    print -r -- "$line" | grep -Fq "identifier \"$BUNDLE_ID\"" ||
        die "signing: app designated requirement has wrong identifier ($context)"
    print -r -- "$line" | grep -Fq 'anchor apple generic' ||
        die "signing: app designated requirement is not a Developer ID requirement ($context)"
    print -r -- "$line" | grep -Fq "certificate leaf[subject.OU] = $TEAM_ID" ||
        die "signing: app designated requirement has wrong team ($context)"
    if ! helper_req="$(codesign -d -r- "$HELPER_BIN" 2>&1)"; then
        die "signing: cannot read helper designated requirement ($context)"
    fi
    count="$(print -r -- "$helper_req" | grep -c '^designated =>' || true)"
    [[ "$count" == "1" ]] ||
        die "signing: helper designated requirement must have one designated line ($context)"
    line="$(print -r -- "$helper_req" | grep '^designated =>' || true)"
    print -r -- "$line" | grep -Fq 'identifier hoursctl' ||
        die "signing: helper designated requirement has wrong identifier ($context)"
    print -r -- "$line" | grep -Fq 'anchor apple generic' ||
        die "signing: helper designated requirement is not a Developer ID requirement ($context)"
    print -r -- "$line" | grep -Fq "certificate leaf[subject.OU] = $TEAM_ID" ||
        die "signing: helper designated requirement has wrong team ($context)"
}

verify_developer_id "before stapling"

# ---- notarize and staple --------------------------------------------------

print -- "Notarizing qualified app..."
if ! zsh "$ROOT/packaging/notarize.sh" --app "$APP"; then
    die "notarize: packaging/notarize.sh failed"
fi

[[ -f "$FINAL_ZIP" && ! -L "$FINAL_ZIP" ]] ||
    die "notarize: final ZIP is missing or not a regular file at $FINAL_ZIP"
[[ -s "$FINAL_ZIP" ]] || die "notarize: final ZIP is empty"
if ! ZIP_ENTRIES="$(unzip -Z1 "$FINAL_ZIP" 2>/dev/null)"; then
    die "notarize: cannot read final ZIP"
fi
print -r -- "$ZIP_ENTRIES" | grep -Eq '(^|/)\.\.(/|$)' &&
    die "notarize: final ZIP contains an unsafe path"
TOP_LEVELS="$(print -r -- "$ZIP_ENTRIES" | cut -d/ -f1 | LC_ALL=C sort -u)"
[[ "$TOP_LEVELS" == "$APP_NAME.app" ]] ||
    die "notarize: final ZIP must contain one root $APP_NAME.app (found: $TOP_LEVELS)"

verify_developer_id "after stapling"

# ---- assemble and publish D7 ---------------------------------------------

sha256_of() {
    local target="$1" line
    line="$(shasum -a 256 "$target" 2>/dev/null)" || return 1
    line="${line%% *}"
    [[ "$line" =~ '^[0-9a-f]{64}$' ]] || return 1
    print -r -- "$line"
}

STAGE="$(mktemp -d "$OUTPUT_PARENT/.$OUTPUT_NAME.stage.XXXXXX")" ||
    die "publish: could not create private stage beside $OUTPUT"

if ! cp "$FINAL_ZIP" "$STAGE/WorkHours.zip"; then
    die "publish: failed to copy WorkHours.zip to stage"
fi
if ! cp -p "$ROOT/packaging/install-release.sh" "$STAGE/install-release.sh"; then
    die "publish: failed to copy install-release.sh to stage"
fi
if ! cp -p "$ROOT/packaging/install.sh" "$STAGE/install.sh"; then
    die "publish: failed to copy install.sh to stage"
fi

if ! ZIP_SHA="$(sha256_of "$STAGE/WorkHours.zip")"; then
    die "publish: could not compute sha256 for WorkHours.zip"
fi
if ! INSTALL_RELEASE_SHA="$(sha256_of "$STAGE/install-release.sh")"; then
    die "publish: could not compute sha256 for install-release.sh"
fi
if ! INSTALL_SHA="$(sha256_of "$STAGE/install.sh")"; then
    die "publish: could not compute sha256 for install.sh"
fi

{
    print -r -- "commit=$COMMIT"
    print -r -- "version=$VERSION"
    print -r -- "build=$BUILT_BUILD"
    print -r -- "architectures=$ARCHITECTURES"
    print -r -- "sha256=$ZIP_SHA"
    print -r -- "install_release_sha256=$INSTALL_RELEASE_SHA"
    print -r -- "install_sha256=$INSTALL_SHA"
} > "$STAGE/release.txt" || die "publish: could not write release.txt"

if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
    die "publish: output appeared before publish: $OUTPUT"
fi
if ! mv -n "$STAGE" "$OUTPUT"; then
    die "publish: failed to publish output directory $OUTPUT"
fi
if [[ -e "$STAGE" || -L "$STAGE" ]]; then
    die "publish: output appeared before publish: $OUTPUT"
fi
# If a directory appeared at $OUTPUT after the pre-check, mv can move the
# stage inside it. Verify the manifest landed at the output root and clean
# up our own stage if it was nested.
if [[ ! -f "$OUTPUT/release.txt" || -L "$OUTPUT/release.txt" ]]; then
    nested="$OUTPUT/${STAGE:t}"
    if [[ -d "$nested" && ! -L "$nested" ]]; then
        rm -rf "${nested:?}" 2>/dev/null || true
    fi
    die "publish: output appeared before publish: $OUTPUT"
fi
STAGE=""

print -- "Released $VERSION ($BUILT_BUILD) to $OUTPUT"
print -- "Manifest: $OUTPUT/release.txt"
