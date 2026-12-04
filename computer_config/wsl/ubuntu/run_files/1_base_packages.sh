#!/usr/bin/env bash
# ============================================================
# 1_base_packages.sh — Base packages + Python venv
# Mirrors main Init.ps1 base_init.sh logic (Windows side)
# ============================================================

DRY_RUN="${1:-true}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../" && pwd)"
APPLY="false"
[[ "$DRY_RUN" == "false" ]] && APPLY="true"

log()  { echo -e "\033[0m$*\033[0m"; }
log_skip() { log "\033[1;35m[DRY RUN] $*\033[0m" >&2; }
log_done() { log "\033[1;32m[DONE] $*\033[0m"; }

dry_run_or() {
    if [[ "$APPLY" == "true" ]]; then
        eval "$1"
    else
        log_skip "Would run: $1"
    fi
}

# ------------------------------------------------------------------
# Helper functions from shared scripts
# ------------------------------------------------------------------
download_release_github() {
    local repo_owner="$1" repo="$2" file_name="$3" version="${4:-latest}" checksum_file="${5:-}"
    local save_location="/tmp/github-release/${repo}"
    
    [[ "$version" == "latest" ]] && \
        version=$(curl -s https://api.github.com/repos/"${repo_owner}"/"${repo}"/releases/latest | jq -r '.tag_name' 2>/dev/null) || \
        return 1
    
    mkdir -p "$save_location"
    wget "https://github.com/${repo_owner}/${repo}/releases/download/${version}/${file_name}" -q -O "${save_location}/${file_name}"
    [[ -n "$checksum_file" ]] && \
        wget "https://github.com/${repo_owner}/${repo}/releases/download/${version}/${checksum_file}" -q -O "${save_location}/${checksum_file}" 2>/dev/null || true
}

# ------------------------------------------------------------------
# Intent summary
# ------------------------------------------------------------------
log "\n[1_base_packages.sh] Actions:"
log "\033[1;36m  - Update apt cache\033[0m"
log "\033[1;36m  - Install: ca-certificates, dbus-user-session\033[0m"
log "\033[1;36m  - Install: xfonts-base, xfonts-100dpi, xfonts-75dpi\033[0m"
log "\033[1;36m  - Install: pythonX.Y-venv\033[0m"
log "\033[1;36m  - Install: dos2unix\033[0m"
log "\033[1;36m  - Create Python venv at ~/.local/python\033[0m"
log "\033[1;36m  - Install certifi in venv\033[0m"
log "\033[1;36m  - Deploy: disable_sudo_pass, download_release_github to ~/.local/bin\033[0m"
log "\033[1;36m  - Run apt autoremove\033[0m"

CURRENT_USER="$(whoami)"
HOME_DIR="$HOME"

# ------------------------------------------------------------------
# Core steps (all idempotent)
# ------------------------------------------------------------------
if [[ "$APPLY" == "true" ]]; then
    log_info "Updating apt cache..."
    sudo apt update -y
    
    # Base system packages
    log "Installing base packages..."
    sudo apt install -y ca-certificates dbus-user-session
    
    # X fonts (for WSLg GUI apps)
    sudo apt install -y --fix-missing xfonts-base xfonts-100dpi xfonts-75dpi 2>/dev/null || \
        log_skip "Would install xfonts packages"
    
    # Python venv support
    python_minor=$(python3 -c 'import sys; print(f"{sys.version_info[:][1]}")' 2>/dev/null || echo "0")
    sudo apt install -y "python${python_minor}-venv" 2>/dev/null || \
        log_skip "Would install python${python_minor}-venv"
    
    # dos2unix
    sudo apt install -y --fix-missing dos2unix 2>/dev/null || \
        log_skip "Would install dos2unix"
else
    log_skip "Would run: sudo apt update"
    log_skip "Would install: ca-certificates, dbus-user-session"
    log_skip "Would install xfonts packages"
    log_skip "Would install python${python_minor:-3}-venv"
    log_skip "Would install dos2unix"
fi

# ------------------------------------------------------------------
# Python venv (user-level, idempotent)
# ------------------------------------------------------------------
venv_path="${HOME_DIR}/.local/python"
mkdir -p "${HOME_DIR}/.local/bin"
sudo chown -R "${CURRENT_USER}:${CURRENT_USER}" "${HOME_DIR}/.local" 2>/dev/null || true

if [[ ! -d "$venv_path" ]] || [[ -z "$(ls -A "$venv_path" 2>/dev/null)" ]]; then
    if [[ "$APPLY" == "true" ]]; then
        log "Creating Python venv at ${venv_path}..."
        sudo python3 -m venv "${venv_path}"
        chown -R "${CURRENT_USER}:${CURRENT_USER}" "${venv_path}"
        log_done "Python venv created"
    else
        log_skip "Would create Python venv at ${venv_path}"
    fi
else
    log_done "Python venv already exists: ${venv_path}"
fi

# Activate venv and install certifi
if [[ "$APPLY" == "true" ]]; then
    source "${venv_path}/bin/activate"
    python3 -m pip install certifi >/dev/null 2>&1 || true
else
    log_skip "Would activate Python venv at ${venv_path}"
    log_skip "Would run: pip install certifi"
fi

# ------------------------------------------------------------------
# Deploy helper scripts to ~/.local/bin
# ------------------------------------------------------------------
if [[ "$APPLY" == "true" ]]; then
    if [[ -f "${SCRIPT_DIR}/../general/wsl/scripts/disable_sudo_pass.sh" ]]; then
        dest="${HOME_DIR}/.local/bin/disable_sudo_pass"
        if [[ ! -f "$dest" ]]; then
            cp "${SCRIPT_DIR}/../general/wsl/scripts/disable_sudo_pass.sh" "$dest"
            chown "${CURRENT_USER}:${CURRENT_USER}" "$dest"
            chmod 750 "$dest"
            log_done "Installed disable_sudo_pass to ~/.local/bin/"
        fi
    fi

    if [[ -f "${SCRIPT_DIR}/../general/wsl/scripts/download_release_github.sh" ]]; then
        dest="${HOME_DIR}/.local/bin/download_release_github"
        if [[ ! -f "$dest" ]]; then
            cp "${SCRIPT_DIR}/../general/wsl/scripts/download_release_github.sh" "$dest"
            chown "${CURRENT_USER}:${CURRENT_USER}" "$dest"
            chmod 750 "$dest"
            log_done "Installed download_release_github to ~/.local/bin/"
        fi
    fi

    # Clean up pip cache config if needed
    if [[ ! -f "${HOME_DIR}/.local/python/pip.conf" ]]; then
        cat > "${HOME_DIR}/.local/python/pip.conf" <<'EOF'
[install]
user = false
EOF
    fi
else
    log_skip "Would deploy helper scripts to ~/.local/bin/"
fi

# ------------------------------------------------------------------
# Final cleanup
# ------------------------------------------------------------------
if [[ "$APPLY" == "true" ]]; then
    sudo apt autoremove -y >/dev/null 2>&1 || true
fi

log_done "[1_base_packages.sh] complete"
