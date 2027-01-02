#!/bin/zsh
set -euo pipefail

# Builds, bundles and signs "Work Hours.app" into dist/.
# Usage: packaging/build.sh
# WORKHOURS_SIGN_IDENTITY picks another identity, such as an Apple Development certificate's hash.
# Changing identity makes macOS ask for Full Disk Access again.

ROOT="${0:A:h:h}"
cd "$ROOT"

APP_NAME="Work Hours"
APP="$ROOT/dist/$APP_NAME.app"
BUNDLE_ID="com.dpalfery.workhours"
SIGN_IDENTITY="${WORKHOURS_SIGN_IDENTITY:-Developer ID Application: DAVID RICH PALFERY (J2UNNQ466J)}"
VERSION_FILE="$ROOT/VERSION"
PACKAGING_BUILD="$ROOT/.build/packaging"

die() {
    print -u2 -- "error: $1"
    exit 1
}

# Version comes from VERSION when present, otherwise git describe.
if [[ -f "$VERSION_FILE" ]]; then
    VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
else
    VERSION="$(git describe --tags --always --dirty 2>/dev/null || print 0.1.0)"
fi
[[ -n "$VERSION" ]] || die "could not determine a version"

if command -v git >/dev/null 2>&1 && git rev-parse --git-dir >/dev/null 2>&1; then
    # The history was restarted after build 91, and build numbers must keep going up.
    BUILD_NUMBER="$(( $(git rev-list --count HEAD 2>/dev/null || print 1) + 100 ))"
else
    BUILD_NUMBER="1"
fi
[[ "$BUILD_NUMBER" =~ ^[0-9]+$ ]] || BUILD_NUMBER="1"

if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq -- "$SIGN_IDENTITY"; then
    die "signing identity not found in the keychain: $SIGN_IDENTITY"
fi

print -- "Building WorkHoursApp and hoursctl (release)..."
swift build -c release --force-resolved-versions --product WorkHoursApp
swift build -c release --force-resolved-versions --product hoursctl

BIN_DIR="$(swift build -c release --force-resolved-versions --show-bin-path)"
[[ -x "$BIN_DIR/WorkHoursApp" ]] || die "release binary not found at $BIN_DIR/WorkHoursApp"
[[ -x "$BIN_DIR/hoursctl" ]] || die "release helper not found at $BIN_DIR/hoursctl"

# SwiftPM keeps remote package checkouts under the scratch directory that
# holds BIN_DIR; find it rather than assuming the default .build location.
CHECKOUTS_DIR="${BIN_DIR:A}"
while [[ "$CHECKOUTS_DIR" != "/" && ! -d "$CHECKOUTS_DIR/checkouts" ]]; do
    CHECKOUTS_DIR="${CHECKOUTS_DIR:h}"
done
[[ -d "$CHECKOUTS_DIR/checkouts" ]] || die "SwiftPM checkouts directory not found above $BIN_DIR"
PACKAGES=(swift-app-usage swift-sqlite-reader)
for package in "${PACKAGES[@]}"; do
    [[ -f "$CHECKOUTS_DIR/checkouts/$package/LICENSE" ]] || die "license not found for $package in $CHECKOUTS_DIR/checkouts/$package"
done

print -- "Drawing the app icon..."
mkdir -p "$PACKAGING_BUILD"
swift "$ROOT/packaging/make-icon.swift" --appearance light --output "$PACKAGING_BUILD/AppIcon.icns"

print -- "Assembling $APP..."
rm -rf "${APP:?}"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Helpers"

cp "$BIN_DIR/WorkHoursApp" "$APP/Contents/MacOS/WorkHoursApp"
chmod +x "$APP/Contents/MacOS/WorkHoursApp"

cp "$BIN_DIR/hoursctl" "$APP/Contents/Helpers/hoursctl"
chmod +x "$APP/Contents/Helpers/hoursctl"

cp "$PACKAGING_BUILD/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
for package in "${PACKAGES[@]}"; do
    cp "$CHECKOUTS_DIR/checkouts/$package/LICENSE" "$APP/Contents/Resources/$package-LICENSE.txt"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>WorkHoursApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" >/dev/null || die "Info.plist is malformed"

print -- "Signing with hardened runtime and timestamp..."
print -- "If this waits, macOS is asking to use the signing key: enter your password and choose Always Allow."
codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP/Contents/Helpers/hoursctl"
codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=2 "$APP"

print -- "Built $APP"
print -- "Version: $VERSION ($BUILD_NUMBER)"
codesign -d -r- "$APP" 2>&1
