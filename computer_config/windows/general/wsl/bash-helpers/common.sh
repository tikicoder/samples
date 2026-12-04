# ============================================================
# Shared Bash Utilities for WSL Setup Scripts
# DRY helper — source this at the top of any .sh that needs it.
# Usage: . "path/to/common.sh"
# ============================================================

# --- realpath fallback (if not already defined) ---
if ! command -v realpath &> /dev/null; then
    realpath() {
        local OURPWD=$PWD
        cd "$(dirname "$1")" || return 1
        local LINK=$(readlink "$(basename "$1")")
        while [ "$LINK" ]; do
            cd "$(dirname "$LINK")"
            LINK=$(readlink "$(basename "$LINK")")
        done
        echo "$PWD/$(basename "$1")"
    }
fi

# --- Download a GitHub release asset (reusable) ---
download_release_github() {
    local owner="$1"
    local repo="$2"
    local filename="$3"
    local version="${4:-latest}"

    if [ "$version" = "latest" ]; then
        version=$(curl -s https://api.github.com/repos/${owner}/${repo}/releases/latest | grep '"tag_name"' | sed -E 's/.*"([^"]+)".*/\1/')
    fi

    local url="https://github.com/${owner}/${repo}/releases/download/${version}/${filename}"
    local dest_dir="/tmp/github-release/${repo}"

    mkdir -p "$dest_dir"
    if [ ! -f "${dest_dir}/${filename}" ]; then
        curl -fsSL "$url" -o "${dest_dir}/${filename}"
    fi

    echo "$dest_dir"
}
