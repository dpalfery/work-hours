#!/bin/zsh
set -euo pipefail

# Copyable curl installation recipe for a qualified D7 GitHub Release.
# Usage: zsh packaging/curl-install-recipe.sh <tag> <bootstrap-sha256> <zip-sha256> <installer-sha256>
#
# The operator supplies the exact version tag and all three SHA-256 pins from a
# separately authenticated message from the known owner (D9). All pins must be
# lowercase 64-character hex and are validated before any network access. The
# recipe downloads install-release.sh over HTTPS without automatic redirects,
# accepts only a complete HTTP 200 or one approved GitHub asset redirect, checks
# the bootstrap pin, and only then runs the verified downloader.

usage() {
    cat <<EOF
usage: packaging/curl-install-recipe.sh <tag> <bootstrap-sha256> <zip-sha256> <installer-sha256>

  <tag>                 release tag in the form vMAJOR.MINOR.PATCH
  <bootstrap-sha256>    lowercase 64-hex SHA-256 of the release install-release.sh
  <zip-sha256>          lowercase 64-hex SHA-256 of the release WorkHours.zip
  <installer-sha256>    lowercase 64-hex SHA-256 of the release install.sh

The tag and pins must come from a separately authenticated message from the
known owner. The bootstrap download is verified before it is executed.
EOF
}

die() {
    print -u2 -- "error: $1"
    exit 1
}

RELEASE_OWNER_REPO="dpalfery/work-hours"
REDIRECT_HOST_PATTERN='^release-assets\.githubusercontent\.com(:443)?$'
TAG_PATTERN='^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
SCRATCH=""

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

validate_tag() {
    local tag="$1"
    [[ "$tag" =~ "$TAG_PATTERN" ]] ||
        die "options: tag must be vMAJOR.MINOR.PATCH without leading zeros"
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

main() {
    if (( $# != 4 )); then
        usage >&2
        die "recipe: expected exactly four arguments: <tag> <bootstrap-sha256> <zip-sha256> <installer-sha256>"
    fi

    local tag="$1" bootstrap_sha="$2" zip_sha="$3" installer_sha="$4"
    validate_tag "$tag"
    validate_pin "bootstrap-sha256" "$bootstrap_sha"
    validate_pin "zip-sha256" "$zip_sha"
    validate_pin "installer-sha256" "$installer_sha"

    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    local tmp_base="${TMPDIR:-/tmp}"
    tmp_base="${tmp_base%/}"
    SCRATCH="$(mktemp -d "$tmp_base/workhours-curl-install.XXXXXX")" ||
        die "scratch: could not create private scratch directory"
    chmod 700 "$SCRATCH"

    local bootstrap="$SCRATCH/install-release.sh"
    local release_url="https://github.com/$RELEASE_OWNER_REPO/releases/download/$tag"
    local bootstrap_url="$release_url/install-release.sh"

    print -- "Downloading verified release bootstrap for $tag..."
    if ! download_https_asset "$bootstrap_url" "$bootstrap"; then
        die "download: install-release.sh failed (approved HTTPS with at most one approved redirect required)"
    fi

    local actual_sha
    if ! actual_sha="$(sha256_of "$bootstrap")"; then
        die "verify: could not compute SHA-256 of install-release.sh"
    fi
    [[ "$actual_sha" == "$bootstrap_sha" ]] ||
        die "verify: install-release.sh SHA-256 does not match the authenticated bootstrap pin; nothing executed"

    if ! zsh "$bootstrap" \
        --release-url "$release_url" \
        --zip-sha256 "$zip_sha" \
        --installer-sha256 "$installer_sha"; then
        die "install: verified release installer failed"
    fi
}

if [[ "${ZSH_EVAL_CONTEXT:-}" == "toplevel" ]]; then
    main "$@"
fi
