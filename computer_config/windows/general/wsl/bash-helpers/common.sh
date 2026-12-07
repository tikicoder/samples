# ============================================================
# Shared Bash Utilities for WSL Setup Scripts
# DRY helper — source this at the top of any .sh that needs it.
# Usage: . "path/to/common.sh"
#
# Sourcing this defines:
#   - _common_mode / _common_dr : mode-aware command runner
#   - resolve_github_version    : resolve "latest" -> tag with bounded retries
#   - download_release_github   : download a GitHub release asset (+checksum)
#   - realpath fallback          : only if coreutils realpath is missing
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
# bounded retries; fails hard (non-zero) if unresolvable so callers never
# proceed with a "null"/empty version.
resolve_github_version() {
    local owner="$1" repo="$2" version="${3:-latest}"
    if [ "$version" != "latest" ]; then
        echo "$version"
        return 0
    fi
    local attempt=0 max_attempts=5 resolved=""
    while [ $attempt -lt $max_attempts ]; do
        resolved=$(curl --retry 3 --max-time 60 -fsSL \
            "https://api.github.com/repos/${owner}/${repo}/releases/latest" 2>/dev/null \
            | jq -r '.tag_name // empty' 2>/dev/null || true)
        if [ -n "$resolved" ] && [ "$resolved" != "null" ]; then
            echo "$resolved"
            return 0
        fi
        attempt=$((attempt + 1))
        echo "WARNING: GitHub API lookup for ${owner}/${repo} failed (attempt ${attempt}/${max_attempts}); retrying in 5s..." >&2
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
    if [ ! -f "${dest_dir}/${filename}" ]; then
        if ! curl -fsSL "$url" -o "${dest_dir}/${filename}"; then
            echo "ERROR: failed to download ${url}" >&2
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