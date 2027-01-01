#!/bin/zsh
set -euo pipefail

# Downloads and verifies a qualified D7 GitHub Release payload, then invokes
# only the verified install.sh --first-release entry point.
# Usage: packaging/install-release.sh --release-url URL --zip-sha256 SHA --installer-sha256 SHA
#
# The caller supplies the release URL and both pins from the authenticated
# bootstrap. The downloader accepts only the approved GitHub version-tag HTTPS
# release URL, exact fixed asset names, complete HTTPS downloads and at most one
# manual redirect to release-assets.githubusercontent.com. It never downloads,
# sources or executes release.txt.

APP_NAME="Work Hours"
BUNDLE_ID="com.dpalfery.workhours"
TEAM_ID="J2UNNQ466J"
RELEASE_URL_PATTERN='^https://github\.com/dpalfery/work-hours/releases/download/v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
REDIRECT_HOST_PATTERN='^release-assets\.githubusercontent\.com(:443)?$'
SCRATCH=""
RELEASE_URL=""
ZIP_SHA256=""
INSTALLER_SHA256=""
SEEN_RELEASE_URL=0
SEEN_ZIP_SHA=0
SEEN_INSTALLER_SHA=0

usage() {
    cat <<EOF
usage: packaging/install-release.sh --release-url URL --zip-sha256 SHA --installer-sha256 SHA

  --release-url URL      approved GitHub release URL for vMAJOR.MINOR.PATCH
  --zip-sha256 SHA       lowercase 64-hex SHA-256 of the release WorkHours.zip
  --installer-sha256 SHA lowercase 64-hex SHA-256 of the release install.sh

Both --flag value and --flag=value forms are accepted. All values are required.
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

cleanup() {
    local rc=$?
    if [[ -n "${SCRATCH:-}" && -d "${SCRATCH:-}" && ! -L "${SCRATCH:-}" ]]; then
        rm -rf "${SCRATCH:?}" 2>/dev/null || true
    fi
    return $rc
}

validate_pin() {
    local name="$1" value="$2"
    [[ "$value" =~ '^[0-9a-f]{64}$' ]] ||
        die "options: $name must be a lowercase 64-character SHA-256"
}

validate_release_url() {
    local url="$1"
    [[ "$url" =~ "$RELEASE_URL_PATTERN" ]] ||
        die "options: --release-url must be the approved GitHub release URL for a vMAJOR.MINOR.PATCH tag"
}

validate_redirect_url() {
    local url="$1"
    [[ "$url" != *[[:space:]]* ]] || return 1
    [[ "$url" == https://* ]] || return 1
    local rest="${url#https://}"
    [[ "$rest" == */* ]] || return 1
    local authority="${rest%%/*}"
    local path="${rest#*/}"
    [[ -n "$path" ]] || return 1
    [[ "$authority" =~ "$REDIRECT_HOST_PATTERN" ]] || return 1
    [[ "$url" != *"#"* ]] || return 1
    return 0
}

sha256_of() {
    local target="$1" line
    line="$(shasum -a 256 "$target" 2>/dev/null)" || return 1
    line="${line%% *}"
    [[ "$line" =~ '^[0-9a-f]{64}$' ]] || return 1
    print -r -- "$line"
}

download_https_asset() {
    local asset_url="$1" output="$2"
    local response code redirect

    if ! response="$(curl --disable --silent --show-error \
        --proto '=https' --proto-redir '=https' --max-redirs 0 \
        --no-location --connect-timeout 15 --max-time 300 \
        --request GET --output "$output" \
        --write-out '%{http_code}\n%{redirect_url}' --url "$asset_url" 2>/dev/null)"; then
        return 1
    fi

    code="${response%%$'\n'*}"
    redirect=""
    if [[ "$response" == *$'\n'* ]]; then
        redirect="${response#*$'\n'}"
    fi
    [[ "$code" =~ '^[0-9]{3}$' ]] || return 1

    if [[ "$code" == "302" ]]; then
        [[ -n "$redirect" ]] || return 1
        validate_redirect_url "$redirect" || return 1
        if ! response="$(curl --disable --silent --show-error \
            --proto '=https' --proto-redir '=https' --max-redirs 0 \
            --no-location --connect-timeout 15 --max-time 300 \
            --request GET --output "$output" \
            --write-out '%{http_code}\n%{redirect_url}' --url "$redirect" 2>/dev/null)"; then
            return 1
        fi
        code="${response%%$'\n'*}"
        [[ "$code" == "200" ]] || return 1
    elif [[ "$code" != "200" ]]; then
        return 1
    fi

    [[ -f "$output" && ! -L "$output" && -s "$output" ]] || return 1
    return 0
}

validate_zip_paths() {
    local zip_path="$1"
    local entries entry trimmed rest component required
    if ! entries="$(unzip -Z1 "$zip_path" 2>/dev/null)"; then
        die "archive: cannot read WorkHours.zip entry list"
    fi
    [[ -n "$entries" ]] || die "archive: WorkHours.zip is empty"

    typeset -a ENTRY_LINES
    ENTRY_LINES=("${(@f)entries}")
    for entry in "${ENTRY_LINES[@]}"; do
        [[ -n "$entry" ]] || continue
        [[ "$entry" != /* ]] || die "archive: WorkHours.zip contains an absolute path"
        [[ "$entry" != *'\'* ]] || die "archive: WorkHours.zip contains a backslash path"
        trimmed="$entry"
        while [[ "$trimmed" == */ ]]; do
            trimmed="${trimmed%/}"
        done
        [[ -n "$trimmed" ]] || die "archive: WorkHours.zip contains an empty entry"
        rest="$trimmed"
        while [[ -n "$rest" ]]; do
            component="${rest%%/*}"
            [[ -n "$component" && "$component" != "." && "$component" != ".." ]] ||
                die "archive: WorkHours.zip contains an unsafe path"
            if [[ "$rest" == */* ]]; then
                rest="${rest#*/}"
            else
                rest=""
            fi
        done
        [[ "$trimmed" == "$APP_NAME.app" || "$trimmed" == "$APP_NAME.app/"* ]] ||
            die "archive: WorkHours.zip must contain one root $APP_NAME.app"
    done

    # Inspect Unix entry types before extraction: only regular files and
    # directories are allowed, so a symlink entry cannot be materialized or
    # traversed by the extractor.
    local listing line
    if ! listing="$(unzip -Z "$zip_path" 2>/dev/null)"; then
        die "archive: cannot read WorkHours.zip entry types"
    fi
    typeset -a ENTRY_TYPE_LINES
    ENTRY_TYPE_LINES=("${(@f)listing}")
    for line in "${ENTRY_TYPE_LINES[@]}"; do
        [[ -n "$line" ]] || continue
        [[ "$line" == Archive:* || "$line" == "Zip file size:"* ]] && continue
        [[ "$line" =~ '^[0-9]+ files?, ' ]] && continue
        case "${line[1]}" in
            -|d) ;;
            l) die "archive: WorkHours.zip contains a symbolic link" ;;
            *) die "archive: WorkHours.zip contains a non-regular entry" ;;
        esac
    done

    for required in \
        "$APP_NAME.app/Contents/Info.plist" \
        "$APP_NAME.app/Contents/MacOS/WorkHoursApp" \
        "$APP_NAME.app/Contents/Helpers/hoursctl"; do
        print -r -- "$entries" | grep -Fxq -- "$required" ||
            die "archive: WorkHours.zip is missing required entry $required"
    done
}

die_verify() {
    local context="$1" message="$2"
    if [[ "${VERIFY_INSTALLED:-0}" == "1" ]]; then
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

parse_options() {
    while (( $# > 0 )); do
        case "$1" in
            --release-url)
                (( $# >= 2 )) || die "options: --release-url needs a value"
                (( SEEN_RELEASE_URL == 0 )) || die "options: --release-url was repeated"
                RELEASE_URL="$2"
                SEEN_RELEASE_URL=1
                shift 2
                ;;
            --release-url=*)
                (( SEEN_RELEASE_URL == 0 )) || die "options: --release-url was repeated"
                RELEASE_URL="${1#--release-url=}"
                SEEN_RELEASE_URL=1
                shift
                ;;
            --zip-sha256)
                (( $# >= 2 )) || die "options: --zip-sha256 needs a value"
                (( SEEN_ZIP_SHA == 0 )) || die "options: --zip-sha256 was repeated"
                ZIP_SHA256="$2"
                SEEN_ZIP_SHA=1
                shift 2
                ;;
            --zip-sha256=*)
                (( SEEN_ZIP_SHA == 0 )) || die "options: --zip-sha256 was repeated"
                ZIP_SHA256="${1#--zip-sha256=}"
                SEEN_ZIP_SHA=1
                shift
                ;;
            --installer-sha256)
                (( $# >= 2 )) || die "options: --installer-sha256 needs a value"
                (( SEEN_INSTALLER_SHA == 0 )) || die "options: --installer-sha256 was repeated"
                INSTALLER_SHA256="$2"
                SEEN_INSTALLER_SHA=1
                shift 2
                ;;
            --installer-sha256=*)
                (( SEEN_INSTALLER_SHA == 0 )) || die "options: --installer-sha256 was repeated"
                INSTALLER_SHA256="${1#--installer-sha256=}"
                SEEN_INSTALLER_SHA=1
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
}

main() {
    parse_options "$@"
    [[ -n "$RELEASE_URL" ]] || die "options: --release-url is required"
    [[ -n "$ZIP_SHA256" ]] || die "options: --zip-sha256 is required"
    [[ -n "$INSTALLER_SHA256" ]] || die "options: --installer-sha256 is required"
    validate_release_url "$RELEASE_URL"
    validate_pin "--zip-sha256" "$ZIP_SHA256"
    validate_pin "--installer-sha256" "$INSTALLER_SHA256"

    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    local tmp_base="${TMPDIR:-/tmp}"
    tmp_base="${tmp_base%/}"
    SCRATCH="$(mktemp -d "$tmp_base/workhours-install-release.XXXXXX")" ||
        die "scratch: could not create private scratch directory"
    chmod 700 "$SCRATCH"

    local zip_url="$RELEASE_URL/WorkHours.zip"
    local installer_url="$RELEASE_URL/install.sh"
    local zip_file="$SCRATCH/WorkHours.zip"
    local installer_file="$SCRATCH/install.sh"

    print -- "Downloading qualified release assets..."
    if ! download_https_asset "$zip_url" "$zip_file"; then
        die "download: WorkHours.zip failed (approved HTTPS with at most one approved redirect required)"
    fi
    if ! download_https_asset "$installer_url" "$installer_file"; then
        die "download: install.sh failed (approved HTTPS with at most one approved redirect required)"
    fi

    local actual_zip_sha actual_installer_sha
    if ! actual_zip_sha="$(sha256_of "$zip_file")"; then
        die "verify: could not compute SHA-256 of WorkHours.zip"
    fi
    [[ "$actual_zip_sha" == "$ZIP_SHA256" ]] ||
        die "verify: WorkHours.zip SHA-256 does not match --zip-sha256; nothing extracted or executed"
    if ! actual_installer_sha="$(sha256_of "$installer_file")"; then
        die "verify: could not compute SHA-256 of install.sh"
    fi
    [[ "$actual_installer_sha" == "$INSTALLER_SHA256" ]] ||
        die "verify: install.sh SHA-256 does not match --installer-sha256; nothing extracted or executed"

    validate_zip_paths "$zip_file"

    local extract_dir="$SCRATCH/extract"
    mkdir -m 700 "$extract_dir" || die "archive: could not create extraction scratch"
    if ! ditto -x -k "$zip_file" "$extract_dir"; then
        die "archive: failed to extract verified WorkHours.zip"
    fi
    local extracted_app="$extract_dir/$APP_NAME.app"
    [[ -d "$extracted_app" && ! -L "$extracted_app" ]] ||
        die "archive: WorkHours.zip did not produce one plain root $APP_NAME.app"
    if [[ -n "$(find "$extracted_app" -type l -print 2>/dev/null)" ]]; then
        die "archive: extracted app contains a symbolic link"
    fi

    verify_bundle_strict "$extracted_app" "extracted app"

    if ! zsh "$installer_file" \
        --first-release \
        --source "$extracted_app" \
        --target /Applications \
        --no-start; then
        die "install: verified first-release installer failed"
    fi
}

if [[ "${ZSH_EVAL_CONTEXT:-}" == "toplevel" ]]; then
    main "$@"
fi
