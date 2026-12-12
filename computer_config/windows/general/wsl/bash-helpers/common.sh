# ============================================================
# Shared Bash Utilities for WSL Setup Scripts
# DRY helper — source this at the top of any .sh that needs it.
# Usage: . "path/to/common.sh"
#
# Sourcing this defines:
#   - _common_mode / _common_dr : mode-aware command runner
#   - resolve_github_version    : resolve "latest" -> tag with bounded retries
#   - download_release_github   : download a GitHub release asset (+checksum)
#   - verified_download         : retrying, resumable, validated download
#   - fetch_url                 : curl/wget fallback fetch (file or stdout)
#   - github_version_status     : compare installed binary vs latest release
#   - realpath fallback          : only if coreutils realpath is missing
#
# ------------------------------------------------------------
# WHY downloads use curl AND wget, with resume + validation
# ------------------------------------------------------------
# Symptom: large downloads (GitHub release assets, AWS CLI zip, etc.) fail or
# truncate with OpenSSL errors like:
#     curl: (56) OpenSSL SSL_read: error:0A000119:SSL routines::
#     decryption failed or bad record mac
# and apt reports "Hash Sum mismatch" on big .debs.
#
# Root cause: this is a known WSL2 networking defect — inbound TCP data is
# corrupted in the WSL2 virtual network stack (both NAT and mirrored modes),
# so TLS records arrive damaged and large transfers truncate mid-stream.
# Tracked upstream at:  https://github.com/microsoft/WSL/issues/42049
# ("Inbound TCP data corrupted in WSL2 ... TLS fails on large downloads").
#
# Important nuance discovered while debugging: the corruption is NOT strictly
# WSL-only — the Windows host curl also truncated a 78MB file during bad
# network phases — and curl (OpenSSL) and wget (GnuTLS) fail *independently*,
# i.e. one may succeed while the other fails at the same moment. That is why
# verified_download/fetch_url try BOTH tools and alternate between them per
# attempt: it roughly doubles the chance of catching a good window.
#
# Mitigations applied (see verified_download / fetch_url below):
#   - try both curl and wget per round (independent TLS stacks)
#   - resume partial downloads (-C - / -c) so a truncated file continues
#     instead of restarting from zero
#   - validate every result (archive integrity / non-empty) before use, and
#     drop corrupt partials so they are not resumed from
#   - generous timeouts for large assets
# If Microsoft fixes WSL2 inbound-TCP corruption, these helpers still behave
# correctly (they just won't be strictly necessary).
# ============================================================

# Mode-aware runner. In dry-run mode callers should still guard raw pipelines
# (e.g. curl | sudo tee) with [ "$_mode" = "apply" ] because pipes execute
# the right-hand side regardless of what dr does with the left side.
if [ -z "${_common_dr_defined:-}" ]; then
    _common_mode="${_mode:-dry-run}"

    if [ "$_common_mode" = "dry-run" ]; then
        _common_dr() { echo "[DRY RUN] Would: $*"; }
    else
        _common_dr() { "$@"; }
    fi
    _common_dr_defined=1
fi

# Resolve a GitHub release tag. "latest" is resolved via the GitHub API with
# bounded retries; falls back to the redirect-based /releases/latest URL
# (not rate-limited the same way) when the API is blocked or rate-limited.
# Fails hard (non-zero) only if BOTH methods fail, so callers never proceed
# with a "null"/empty version.
_github_latest_tag_via_api() {
    local owner="$1" repo="$2"
    local body
    body=$(curl --retry 3 --max-time 60 -fsSL \
        "https://api.github.com/repos/${owner}/${repo}/releases/latest" 2>/dev/null) || return 0
    [ -z "$body" ] && return 0
    if command -v jq &>/dev/null; then
        echo "$body" | jq -r '.tag_name // empty' 2>/dev/null || true
    else
        # jq-free fallback: extract tag_name with sed (avoids a hard jq dep)
        echo "$body" | sed -nE 's/.*"tag_name"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -1
    fi
}

_github_latest_tag_via_redirect() {
    # The /releases/latest HTML page redirects to the tag URL; Location header
    # contains the tag. Works when api.github.com is rate-limited/blocked.
    local owner="$1" repo="$2"
    curl --retry 3 --max-time 60 -fsSL -o /dev/null -w '%{url_effective}' \
        "https://github.com/${owner}/${repo}/releases/latest" 2>/dev/null \
        | sed -E 's#.*/tag/([^/]+)/?.*#\1#' || true
}

resolve_github_version() {
    local owner="$1" repo="$2" version="${3:-latest}"
    if [ "$version" != "latest" ]; then
        echo "$version"
        return 0
    fi
    local attempt=0 max_attempts=3 resolved=""
    while [ $attempt -lt $max_attempts ]; do
        resolved=$(_github_latest_tag_via_api "$owner" "$repo")
        if [ -z "$resolved" ] || [ "$resolved" = "null" ]; then
            resolved=$(_github_latest_tag_via_redirect "$owner" "$repo")
        fi
        if [ -n "$resolved" ] && [ "$resolved" != "null" ]; then
            echo "$resolved"
            return 0
        fi
        attempt=$((attempt + 1))
        echo "WARNING: GitHub release lookup for ${owner}/${repo} failed (attempt ${attempt}/${max_attempts}); retrying in 5s..." >&2
        sleep 5
    done
    echo "ERROR: could not resolve latest release for ${owner}/${repo}" >&2
    return 1
}

# Download a GitHub release asset (idempotent: skips if already present).
# Optional 5th argument: a checksum filename from the same release; when
# provided the download is verified with sha256sum -c.
download_release_github() {
    local owner="$1" repo="$2" filename="$3" version="${4:-latest}" checksum_file="${5:-}"
    version=$(resolve_github_version "$owner" "$repo" "$version") || return 1

    local url="https://github.com/${owner}/${repo}/releases/download/${version}/${filename}"
    local dest_dir="/tmp/github-release/${repo}"

    mkdir -p "$dest_dir"
    # Record the resolved version next to the download so callers can compare
    # against an installed binary and skip re-install when already current.
    printf '%s\n' "$version" > "/tmp/github-release/${repo}.resolved_version"
    if [ ! -f "${dest_dir}/${filename}" ]; then
        # verified_download retries + validates archive integrity, which is
        # essential given the WSL2 inbound-TCP corruption bug (microsoft/WSL#42049)
        # that truncates large HTTPS downloads with a passing exit code.
        if ! verified_download "$url" "${dest_dir}/${filename}"; then
            echo "ERROR: failed to download ${url}" >&2
            rm -f "${dest_dir}/${filename}"
            return 1
        fi
    fi

    if [ -n "$checksum_file" ]; then
        local cksum_url="https://github.com/${owner}/${repo}/releases/download/${version}/${checksum_file}"
        if ! curl -fsSL "$cksum_url" -o "${dest_dir}/${checksum_file}"; then
            echo "WARNING: failed to download checksum file ${cksum_url} — skipping verification" >&2
            return 0
        fi
        if ! ( cd "$dest_dir" && sha256sum -c --status "$checksum_file" ); then
            echo "ERROR: checksum verification FAILED for ${filename}" >&2
            return 1
        fi
        echo "Checksum verified: ${filename}"
    fi

    echo "$dest_dir"
}

# realpath fallback (if not already defined)
if ! command -v realpath &>/dev/null; then
    realpath() {
        local ourpwd=$PWD
        cd "$(dirname "$1")" || return 1
        local link=$(readlink "$(basename "$1")")
        while [ "$link" ]; do
            cd "$(dirname "$link")" || return 1
            link=$(readlink "$(basename "$link")")
        done
        echo "$PWD/$(basename "$1")"
        cd "$ourpwd" || return 1
    }
fi
# Compare an installed binary's version against the latest GitHub release and
# decide whether an update is needed. Prints "update" when the resolved latest
# version differs from what is installed, "current" when it matches, or
# "unknown" when the installed version cannot be determined.
# Usage: github_version_status <installed-command> <version-flag> <repo>
github_version_status() {
    local cmd="$1" flag="${2:--version}" repo="$3"
    local installed latest
    installed=$("$cmd" "$flag" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    latest=$(cat "/tmp/github-release/${repo}.resolved_version" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
    if [ -z "$installed" ] || [ -z "$latest" ]; then
        echo "unknown"
    elif [ "$installed" = "$latest" ]; then
        echo "current"
    else
        echo "update"
    fi
}


# verified_download <url> <dest> [max_attempts]
# Download a file with bounded retries and validate it is not empty/corrupt.
# See the file header for the full rationale (WSL2 inbound-TCP corruption,
# microsoft/WSL#42049) — short version: large downloads truncate/corrupt, so
# we try curl AND wget, resume partials, and validate before use.
# Validation: file must exist, be non-empty, and (for .zip/.tar.gz/.tgz) pass
# an archive integrity check when the tool is available.
#
# Transport note: large downloads from GitHub's release CDN can hit slow/flaky
# network phases where BOTH curl and wget stall or truncate (observed on the
# Windows host too, so it is not WSL-specific). Mitigations applied here:
#   - try both curl and wget per round (independent TLS stacks / retry logic)
#   - resume partial downloads (-C - / -c) so a truncated 78MB file continues
#     instead of restarting from zero
#   - generous timeouts (--max-time 300 / wget timeout) for large assets
verified_download() {
    local url="$1" dest="$2" attempts="${3:-5}"
    local i valid
    _vd_try() {
        local tool="$1"
        case "$tool" in
            wget)
                command -v wget &>/dev/null || return 1
                # -c resumes a partial file; --timeout covers connect+read.
                wget -c -q --timeout=120 --tries=2 -O "$dest" "$url" 2>/tmp/vd_err ;;
            curl)
                command -v curl &>/dev/null || return 1
                # -C - resumes; --max-time 300 allows large assets to finish.
                curl -fsSL -C - --retry 5 --retry-all-errors --retry-delay 2 --max-time 300 "$url" -o "$dest" 2>/tmp/vd_err ;;
        esac
    }
    for i in $(seq 1 "$attempts"); do
        # Alternate transport order each round so a sustained bad phase on one
        # stack doesn't burn every attempt.
        local tools="wget curl"
        [ $((i % 2)) -eq 0 ] && tools="curl wget"
        local fetched=0 t
        for t in $tools; do
            if _vd_try "$t"; then fetched=1; break; fi
        done
        if [ "$fetched" = "1" ]; then
            # Validate the downloaded artifact by type.
            valid=0
            case "$dest" in
                *.zip)
                    command -v unzip &>/dev/null && unzip -tqq "$dest" &>/dev/null && valid=1 ;;
                *.tar.gz|*.tgz)
                    tar -tzf "$dest" &>/dev/null && valid=1 ;;
                *)
                    # Unknown type: accept any non-empty file.
                    [ -s "$dest" ] && valid=1 ;;
            esac
            if [ "$valid" = "1" ]; then
                return 0
            fi
            echo "[verified_download] attempt $i/$attempts: file corrupt/empty, retrying..." >&2
            # A resumed-but-corrupt partial won't self-heal; drop it so the next
            # attempt starts fresh rather than resuming from bad bytes.
            rm -f "$dest"
        else
            echo "[verified_download] attempt $i/$attempts: all transports failed ($(cat /tmp/vd_err 2>/dev/null | head -1)), retrying..." >&2
        fi
        sleep $((i * 2))
    done
    echo "[verified_download] FAILED after $attempts attempts: $url" >&2
    rm -f "$dest"
    return 1
}


# fetch_url <url> [output_file]
# Fetch a URL trying wget then curl (independent TLS stacks — see the file
# header for the WSL2 rationale, microsoft/WSL#42049). Writes to stdout when
# no output_file is given, so it can be piped (e.g. | bash, | sha256sum).
# Returns non-zero only if every transport fails.
fetch_url() {
    local url="$1" outfile="${2:-}"
    local tools="wget curl"
    local t
    for t in $tools; do
        case "$t" in
            wget)
                command -v wget &>/dev/null || continue
                if [ -n "$outfile" ]; then
                    wget -q --timeout=60 --tries=2 -O "$outfile" "$url" 2>/dev/null && return 0
                else
                    wget -q --timeout=60 --tries=2 -O - "$url" 2>/dev/null && return 0
                fi
                ;;
            curl)
                command -v curl &>/dev/null || continue
                if [ -n "$outfile" ]; then
                    curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --max-time 300 "$url" -o "$outfile" 2>/dev/null && return 0
                else
                    curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --max-time 300 "$url" 2>/dev/null && return 0
                fi
                ;;
        esac
    done
    return 1
}
