#!/bin/zsh
set -euo pipefail

# Installs "Work Hours.app" into ~/Applications (or --target). In the default
# legacy mode it replaces the old copy only after the new one passes
# codesign --verify --strict, then starts it. With --first-release it verifies
# the source and staged copy strictly and publishes through the staged
# Contents/Helpers/hoursctl --packaging-exclusive-rename helper without ever
# clobbering an existing or dangling destination. It never touches
# ~/Library/Application Support/WorkHours.
# Usage: packaging/install.sh [--target DIR] [--source APP] [--no-start] [--first-release]

ROOT="${0:A:h:h}"
APP_NAME="Work Hours"
BUNDLE_ID="com.dpalfery.workhours"
TEAM_ID="J2UNNQ466J"
TARGET_DIR="$HOME/Applications"
SOURCE_APP="$ROOT/dist/$APP_NAME.app"
START_APP=1
FIRST_RELEASE=0
STAGE_DIR_FOR_CLEANUP=""
VERIFY_INSTALLED=0
FIRST_RELEASE_DEST=""
FIRST_RELEASE_PUBLISHED=0
FIRST_RELEASE_REPORTED=0

usage() {
    cat <<EOF
usage: packaging/install.sh [--target DIR] [--source APP] [--no-start] [--first-release]

  --target DIR     Install into DIR (default: \$HOME/Applications)
  --source APP     App to install (default: dist/Work Hours.app)
  --no-start       Install and verify, but do not launch the app
  --first-release  Verify and publish a first release without clobbering an
                   existing or dangling destination (uses staged hoursctl)
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

cleanup_first_release() {
    local rc=$?
    if [[ -n "${STAGE_DIR_FOR_CLEANUP:-}" && -d "${STAGE_DIR_FOR_CLEANUP:-}" &&
          ! -L "${STAGE_DIR_FOR_CLEANUP:-}" ]]; then
        rm -rf "${STAGE_DIR_FOR_CLEANUP:?}" 2>/dev/null || true
    fi
    if (( rc != 0 )) && [[ "${FIRST_RELEASE_PUBLISHED:-0}" == "1" &&
          "${FIRST_RELEASE_REPORTED:-0}" == "0" ]]; then
        FIRST_RELEASE_REPORTED=1
        print -u2 -- "error: first-release: the published bundle at ${FIRST_RELEASE_DEST:-unknown} could not be confirmed after publication; it was left in place for owner inspection and confirmed uninstall"
    fi
    return $rc
}

die_verify() {
    local context="$1" message="$2"
    if [[ "${VERIFY_INSTALLED:-0}" == "1" ]]; then
        FIRST_RELEASE_REPORTED=1
        print -u2 -- "error: first-release: the installed bundle at ${FIRST_RELEASE_DEST:-$context} failed verification: $message; it was left in place for owner inspection and confirmed uninstall"
        exit 1
    fi
    die "verify: $context: $message"
}

verify_bundle_strict() {
    local app_path="$1" context="$2"
    local helper="$app_path/Contents/Helpers/hoursctl"
    local main_bin="$app_path/Contents/MacOS/WorkHoursApp"
    local plist="$app_path/Contents/Info.plist"
    local bundle_id_actual dvv count line req helper_dvv helper_req
    local host_arch app_arch_output helper_arch_output assessment

    [[ -d "$app_path" && ! -L "$app_path" ]] ||
        die_verify "$context" "not a plain app bundle directory: $app_path"
    [[ -f "$plist" && ! -L "$plist" ]] ||
        die_verify "$context" "missing Contents/Info.plist"
    [[ -f "$main_bin" && ! -L "$main_bin" && -x "$main_bin" ]] ||
        die_verify "$context" "missing or non-executable Contents/MacOS/WorkHoursApp"
    [[ -f "$helper" && ! -L "$helper" && -x "$helper" ]] ||
        die_verify "$context" "missing or non-executable Contents/Helpers/hoursctl"

    if ! bundle_id_actual="$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null)"; then
        die_verify "$context" "cannot read CFBundleIdentifier from Info.plist"
    fi
    [[ "$bundle_id_actual" == "$BUNDLE_ID" ]] ||
        die_verify "$context" "Info.plist bundle ID is $bundle_id_actual, expected $BUNDLE_ID"

    if ! codesign --verify --strict "$app_path" >/dev/null 2>&1; then
        die_verify "$context" "app fails codesign --verify --strict"
    fi
    if ! codesign --verify --strict "$helper" >/dev/null 2>&1; then
        die_verify "$context" "helper fails codesign --verify --strict"
    fi

    if ! dvv="$(codesign -dvv "$app_path" 2>&1)"; then
        die_verify "$context" "cannot inspect app signature"
    fi
    count="$(print -r -- "$dvv" | grep -c '^Authority=Developer ID Application:' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "app must have one Developer ID Application authority"
    count="$(print -r -- "$dvv" | grep -c '^TeamIdentifier=' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "app must have one Developer ID team line"
    print -r -- "$dvv" | grep -q "^TeamIdentifier=$TEAM_ID\$" ||
        die_verify "$context" "app Developer ID team is not $TEAM_ID"
    count="$(print -r -- "$dvv" | grep -c '^Identifier=' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "app must have one bundle ID line"
    print -r -- "$dvv" | grep -q "^Identifier=$BUNDLE_ID\$" ||
        die_verify "$context" "app bundle ID is not $BUNDLE_ID"

    if ! helper_dvv="$(codesign -dvv "$helper" 2>&1)"; then
        die_verify "$context" "cannot inspect helper signature"
    fi
    count="$(print -r -- "$helper_dvv" | grep -c '^Authority=Developer ID Application:' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "helper must have one Developer ID Application authority"
    count="$(print -r -- "$helper_dvv" | grep -c '^TeamIdentifier=' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "helper must have one Developer ID team line"
    print -r -- "$helper_dvv" | grep -q "^TeamIdentifier=$TEAM_ID\$" ||
        die_verify "$context" "helper Developer ID team is not $TEAM_ID"
    count="$(print -r -- "$helper_dvv" | grep -c '^Identifier=' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "helper must have one identifier line"
    print -r -- "$helper_dvv" | grep -q '^Identifier=hoursctl$' ||
        die_verify "$context" "helper identifier is not hoursctl"

    if ! req="$(codesign -d -r- "$app_path" 2>&1)"; then
        die_verify "$context" "cannot read app designated requirement"
    fi
    count="$(print -r -- "$req" | grep -c '^designated =>' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "app designated requirement must have one designated line"
    line="$(print -r -- "$req" | grep '^designated =>' || true)"
    print -r -- "$line" | grep -Fq "identifier \"$BUNDLE_ID\"" ||
        die_verify "$context" "app designated requirement has wrong identifier"
    print -r -- "$line" | grep -Fq 'anchor apple generic' ||
        die_verify "$context" "app designated requirement is not a Developer ID requirement"
    print -r -- "$line" | grep -Fq "certificate leaf[subject.OU] = $TEAM_ID" ||
        die_verify "$context" "app designated requirement has wrong team"

    if ! helper_req="$(codesign -d -r- "$helper" 2>&1)"; then
        die_verify "$context" "cannot read helper designated requirement"
    fi
    count="$(print -r -- "$helper_req" | grep -c '^designated =>' || true)"
    [[ "$count" == "1" ]] || die_verify "$context" "helper designated requirement must have one designated line"
    line="$(print -r -- "$helper_req" | grep '^designated =>' || true)"
    print -r -- "$line" | grep -Fq 'identifier hoursctl' ||
        die_verify "$context" "helper designated requirement has wrong identifier"
    print -r -- "$line" | grep -Fq 'anchor apple generic' ||
        die_verify "$context" "helper designated requirement is not a Developer ID requirement"
    print -r -- "$line" | grep -Fq "certificate leaf[subject.OU] = $TEAM_ID" ||
        die_verify "$context" "helper designated requirement has wrong team"

    if ! host_arch="$(uname -m 2>/dev/null)" || [[ -z "$host_arch" ]]; then
        die_verify "$context" "cannot determine host architecture"
    fi
    [[ "$host_arch" == "arm64" || "$host_arch" == "x86_64" ]] ||
        die_verify "$context" "unsupported host architecture $host_arch"
    if ! app_arch_output="$(lipo -archs "$main_bin" 2>/dev/null)" || [[ -z "$app_arch_output" ]]; then
        die_verify "$context" "cannot read WorkHoursApp Mach-O architectures"
    fi
    if ! helper_arch_output="$(lipo -archs "$helper" 2>/dev/null)" || [[ -z "$helper_arch_output" ]]; then
        die_verify "$context" "cannot read hoursctl Mach-O architectures"
    fi
    typeset -a APP_ARCHS HELPER_ARCHS
    APP_ARCHS=(${=app_arch_output})
    HELPER_ARCHS=(${=helper_arch_output})
    (( ${APP_ARCHS[(Ie)$host_arch]} > 0 )) ||
        die_verify "$context" "WorkHoursApp does not include host architecture $host_arch (found: $app_arch_output)"
    (( ${HELPER_ARCHS[(Ie)$host_arch]} > 0 )) ||
        die_verify "$context" "hoursctl does not include host architecture $host_arch (found: $helper_arch_output)"

    if ! assessment="$(spctl --assess --type execute --verbose=4 "$app_path" 2>&1)"; then
        die_verify "$context" "not accepted by the Gatekeeper notarized assessment"
    fi
    print -r -- "$assessment" | grep -Eq '(^|: )accepted$' ||
        die_verify "$context" "Gatekeeper assessment did not return accepted"
    print -r -- "$assessment" | grep -Fxq 'source=Notarized Developer ID' ||
        die_verify "$context" "Gatekeeper assessment is not source=Notarized Developer ID"
}

recheck_staged_strict() {
    local app_path="$1"
    local helper="$app_path/Contents/Helpers/hoursctl"
    if ! codesign --verify --strict "$app_path" >/dev/null 2>&1; then
        die "first-release: staged app failed the final codesign --verify --strict check; staged helper was not executed"
    fi
    if ! codesign --verify --strict "$helper" >/dev/null 2>&1; then
        die "first-release: staged helper failed the final codesign --verify --strict check; staged helper was not executed"
    fi
}

install_first_release() {
    local source_app="$SOURCE_APP"

    [[ -d "$source_app" && ! -L "$source_app" ]] ||
        die "first-release: source must be a real app bundle directory: $source_app"

    TARGET_DIR="${TARGET_DIR:a}"
    [[ "$TARGET_DIR" != "/" ]] || die "first-release: refusing to install into /"
    if [[ -L "$TARGET_DIR" ]]; then
        die "first-release: target directory is a symlink or ambiguous path: $TARGET_DIR"
    fi
    if [[ -e "$TARGET_DIR" && ! -d "$TARGET_DIR" ]]; then
        die "first-release: target is not a directory: $TARGET_DIR"
    fi

    local dest="$TARGET_DIR/$APP_NAME.app"
    if [[ -e "$dest" || -L "$dest" ]]; then
        die "first-release: destination already exists or is a dangling path: $dest; refusing to overwrite or stop a prior copy"
    fi

    verify_bundle_strict "$source_app" "source bundle"

    if ! mkdir -p "$TARGET_DIR"; then
        die "first-release: could not create target directory: $TARGET_DIR"
    fi

    trap cleanup_first_release EXIT
    trap 'exit 130' INT TERM HUP

    local stage_dir
    stage_dir="$(mktemp -d "$TARGET_DIR/.$APP_NAME.app.stage.XXXXXX")" ||
        die "first-release: could not create private stage beside the destination"
    STAGE_DIR_FOR_CLEANUP="$stage_dir"
    chmod 700 "$stage_dir" || die "first-release: could not secure the private stage"
    local staged_app="$stage_dir/$APP_NAME.app"

    if ! ditto "$source_app" "$staged_app"; then
        die "first-release: failed to stage the app beside the destination; destination left untouched"
    fi

    verify_bundle_strict "$staged_app" "staged copy"
    recheck_staged_strict "$staged_app"

    local helper="$staged_app/Contents/Helpers/hoursctl"
    local rename_status=0
    "$helper" --packaging-exclusive-rename "$staged_app" "$dest" || rename_status=$?
    if (( rename_status != 0 )); then
        case "$rename_status" in
            3)
                die "first-release: destination conflict (helper exit 3): $dest appeared before publication; the existing path was left untouched"
                ;;
            2)
                die "first-release: helper rejected the rename invocation (exit 2)"
                ;;
            *)
                die "first-release: helper could not publish the staged app (exit $rename_status)"
                ;;
        esac
    fi

    FIRST_RELEASE_PUBLISHED=1
    VERIFY_INSTALLED=1
    FIRST_RELEASE_DEST="$dest"
    verify_bundle_strict "$dest" "installed bundle"
    VERIFY_INSTALLED=0
    # Installation is now verified; a launch failure below is not a
    # verification failure and must not trigger the unconfirmed message.
    FIRST_RELEASE_REPORTED=1

    print -- "Installed $dest"
    if (( START_APP )); then
        if ! open "$dest"; then
            print -u2 -- "warning: first-release: bundle installed and verified at $dest, but could not be launched"
        else
            print -- "Started Work Hours"
        fi
    else
        print -- "Skipped starting Work Hours (--no-start)"
    fi
}

install_legacy() {
    # Refuse to install a copy that is already broken.
    codesign --verify --strict "$SOURCE_APP" || die "the app at $SOURCE_APP does not pass codesign --verify --strict"

    # These remain global so the legacy EXIT trap can still see them after
    # install_legacy returns.
    dest="$TARGET_DIR/$APP_NAME.app"
    stage="$TARGET_DIR/.$APP_NAME.app.new"
    backup="$TARGET_DIR/.$APP_NAME.app.old"
    mkdir -p "$TARGET_DIR"

    # Stage the new copy next to the destination so the swap is a same-volume rename.
    rm -rf "${stage:?}"
    ditto "$SOURCE_APP" "$stage"
    if ! codesign --verify --strict "$stage"; then
        rm -rf "${stage:?}"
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
            rm -rf "${stage:?}"
            die "Work Hours is still running; quit it and run install.sh again"
        fi
    fi

    # Replace in one step, keeping the old copy until the new one verifies.
    rm -rf "${backup:?}"
    trap '[[ -e "$dest" || ! -e "$backup" ]] || mv "$backup" "$dest"' EXIT
    trap 'exit 130' INT TERM HUP
    if [[ -e "$dest" ]]; then
        mv "$dest" "$backup"
    fi
    if ! mv "$stage" "$dest"; then
        if [[ -e "$backup" ]]; then
            mv "$backup" "$dest"
        fi
        die "could not move the new app into place"
    fi
    if ! codesign --verify --strict "$dest"; then
        rm -rf "${dest:?}"
        if [[ -e "$backup" ]]; then
            mv "$backup" "$dest"
        fi
        die "the installed copy failed codesign --verify --strict; the old copy was restored"
    fi
    rm -rf "${backup:?}"

    print -- "Installed $dest"

    if (( START_APP )); then
        open "$dest"
        print -- "Started Work Hours"
    else
        print -- "Skipped starting Work Hours (--no-start)"
    fi
}

main() {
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
            --first-release)
                FIRST_RELEASE=1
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

    if (( FIRST_RELEASE )); then
        install_first_release
    else
        install_legacy
    fi
}

if [[ "${ZSH_EVAL_CONTEXT:-}" == "toplevel" ]]; then
    main "$@"
fi
