#!/bin/bash
set -euo pipefail

# ============================================================
# Dry-run support: default is safe (no changes made)
# Usage: bash base_init.sh [--dry-run | --apply] <tmp_directory>
#   --dry-run  : show intent, no actual changes (default)
#   --apply    : execute all commands
# ============================================================

_mode="dry-run"
for _arg in "$@"; do
    case "$_arg" in
        --dry-run) _mode="dry-run" ;;
        --apply)   _mode="apply" ;;
    esac
done

# If called from PS wrapper, honor env var
if [ -n "${SCRIPT_DRY_RUN:-}" ]; then
    if [ "$SCRIPT_DRY_RUN" = "True" ]; then _mode="dry-run"; fi
    if [ "$SCRIPT_DRY_RUN" = "False" ]; then _mode="apply"; fi
fi

if [ $# -lt 1 ]; then
    echo "Usage: $0 [--dry-run|--apply] <tmp_directory>"
    exit 1
fi

general_tmp_dir="$1"

# Helper: print what would happen in dry-run, or execute the command
dr() { if [ "$_mode" = "dry-run" ]; then echo "[DRY RUN] Would: $*"; else "$@"; fi }

if [ "$_mode" = "dry-run" ]; then
    echo "[DRY RUN] base_init.sh: no changes will be written."
fi

if [ ! $(command -v "realpath") ]; then
    realpath() {
    OURPWD=$PWD
    cd "$(dirname "$1")"
    LINK=$(readlink "$(basename "$1")")
    while [ "$LINK" ]; do
        cd "$(dirname "$LINK")"
        LINK=$(readlink "$(basename "$LINK")")
    done
    REALPATH="$PWD/$(basename "$1")"
    cd "$OURPWD"
    echo "$REALPATH"
    }
fi

base_dir="$(dirname $(realpath $0))"
current_user=$(echo `whoami`)

cd ~
if [ -f "${general_tmp_dir}/disable_sudo_pass.sh" ]; then
    dr bash "$general_tmp_dir/disable_sudo_pass.sh" "$current_user"
fi

sudo apt list --upgradable 2>/dev/null || true
dr sudo apt update
dr sudo apt upgrade -y

dr sudo apt install -y ca-certificates dbus-user-session 
dr sudo apt install -y --fix-missing xfonts-base xfonts-100dpi xfonts-75dpi 
dr sudo apt -y install "python$(python3 -c 'import sys; print(f"{sys.version_info[:][0]}.{sys.version_info[:][1]}")')-venv"

dr sudo apt install -y --fix-missing dos2unix

mkdir -p "${HOME}/.local/bin"
sudo chown -R $current_user:$current_user "${HOME}/.local"

# This is creating a local python environment I can use as the user (idempotent)
venv_path="${HOME}/.local/python"
if [ ! -d "${venv_path}" ] || [ -z "$(ls -A ${venv_path} 2>/dev/null)" ]; then
    echo "Creating Python venv at ${venv_path}"
    dr sudo python3 -m venv "${venv_path}"
else
    echo "Python venv already exists, skipping: ${venv_path}"
fi
sudo chown -R $current_user:$current_user "${venv_path}" 
source "${venv_path}/bin/activate" 

if [ ! -f "${HOME}/.local/python/pip.conf" ]; then
    dr echo "[install]" | sudo tee "${HOME}/.local/python/pip.conf"
    dr echo "user = false" | sudo tee -a "${HOME}/.local/python/pip.conf"
    dr echo "" | sudo tee -a  "${HOME}/.local/python/pip.conf"
fi

dr python3 -m pip install certifi

if [ -f "${general_tmp_dir}/disable_sudo_pass.sh" ]; then
    mv "$general_tmp_dir/disable_sudo_pass.sh" ~/.local/bin/disable_sudo_pass
    dr sudo chown ${current_user}:${current_user} ~/.local/bin/disable_sudo_pass
    dr sudo chmod 750 ~/.local/bin/disable_sudo_pass
fi

mv "$general_tmp_dir/download_release_github.sh" ~/.local/bin/download_release_github
dr sudo chown ${current_user}:${current_user} ~/.local/bin/download_release_github
dr sudo chmod 750 ~/.local/bin/download_release_github

dr sudo apt autoremove -y
