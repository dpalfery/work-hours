#!/bin/zsh
set -euo pipefail

# Installs "Work Hours.app" into ~/Applications (or --target), replacing the old
# copy only after the new one passes codesign --verify --strict, then starts it.
# It never touches ~/Library/Application Support/WorkHours.
# Usage: packaging/install.sh [--target DIR] [--source APP] [--no-start]

ROOT="${0:A:h:h}"
APP_NAME="Work Hours"
TARGET_DIR="$HOME/Applications"
SOURCE_APP="$ROOT/dist/$APP_NAME.app"
START_APP=1

usage() {
    cat <<EOF
usage: packaging/install.sh [--target DIR] [--source APP] [--no-start]

  --target DIR   Install into DIR (default: \$HOME/Applications)
  --source APP   App to install (default: dist/Work Hours.app)
  --no-start     Install and verify, but do not launch the app
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

while (( $# > 0 )); do
    case "$1" in
        --target)
            (( $# >= 2 )) || die "--target needs a folder"
            TARGET_DIR="$2"
            shift 2
            ;;
        --target=*)
            TARGET_DIR="${1#--target=}"
            shift
            ;;
        --source)
            (( $# >= 2 )) || die "--source needs a path"
            SOURCE_APP="$2"
            shift 2
            ;;
        --source=*)
            SOURCE_APP="${1#--source=}"
            shift
            ;;
        --no-start)
            START_APP=0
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

[[ -n "$TARGET_DIR" ]] || die "target folder is empty"
[[ -d "$SOURCE_APP" ]] || die "app not found at $SOURCE_APP (run packaging/build.sh first)"

# Refuse to install a copy that is already broken.
codesign --verify --strict "$SOURCE_APP" || die "the app at $SOURCE_APP does not pass codesign --verify --strict"

DEST="$TARGET_DIR/$APP_NAME.app"
STAGE="$TARGET_DIR/.$APP_NAME.app.new"
BACKUP="$TARGET_DIR/.$APP_NAME.app.old"
mkdir -p "$TARGET_DIR"

# Stage the new copy next to the destination so the swap is a same-volume rename.
rm -rf "${STAGE:?}"
ditto "$SOURCE_APP" "$STAGE"
if ! codesign --verify --strict "$STAGE"; then
    rm -rf "${STAGE:?}"
    die "the staged copy failed codesign --verify --strict; the installed app was left untouched"
fi

# Quit the running copy and wait for it to exit.
if pgrep -x "WorkHoursApp" >/dev/null 2>&1; then
    print -- "Quitting the running Work Hours..."
    pkill -TERM -x "WorkHoursApp" 2>/dev/null || true
    for _ in {1..50}; do
        pgrep -x "WorkHoursApp" >/dev/null 2>&1 || break
        sleep 0.2
    done
    if pgrep -x "WorkHoursApp" >/dev/null 2>&1; then
        rm -rf "${STAGE:?}"
        die "Work Hours is still running; quit it and run install.sh again"
    fi
fi

# Replace in one step, keeping the old copy until the new one verifies.
rm -rf "${BACKUP:?}"
trap '[[ -e "$DEST" || ! -e "$BACKUP" ]] || mv "$BACKUP" "$DEST"' EXIT
trap 'exit 130' INT TERM HUP
if [[ -e "$DEST" ]]; then
    mv "$DEST" "$BACKUP"
fi
if ! mv "$STAGE" "$DEST"; then
    if [[ -e "$BACKUP" ]]; then
        mv "$BACKUP" "$DEST"
    fi
    die "could not move the new app into place"
fi
if ! codesign --verify --strict "$DEST"; then
    rm -rf "${DEST:?}"
    if [[ -e "$BACKUP" ]]; then
        mv "$BACKUP" "$DEST"
    fi
    die "the installed copy failed codesign --verify --strict; the old copy was restored"
fi
rm -rf "${BACKUP:?}"

print -- "Installed $DEST"

if (( START_APP )); then
    open "$DEST"
    print -- "Started Work Hours"
else
    print -- "Skipped starting Work Hours (--no-start)"
fi
