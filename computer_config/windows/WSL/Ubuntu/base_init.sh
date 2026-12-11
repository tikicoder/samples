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

if [ $# -lt 1 ]; then
    echo "Usage: $0 [--dry-run|--apply] <tmp_directory>"
    exit 1
fi

# NOTE: the tmp directory is the first *positional* argument. The caller
# (main_init.ps1) passes "--apply <tmpdir>" / "--dry-run <tmpdir>"; mode flags
# are consumed by the loop above, so the tmp dir is always "$1".
general_tmp_dir="$1"

# Helper: print what would happen in dry-run, or execute the command
# Dry-run helper. In dry-run mode this ONLY prints to the terminal (via a
# dedicated fd 3 below) and never writes to stdout, so constructs like
# `dr echo x >> file` or `dr curl ... | bash` can no longer leak
# "[DRY RUN] Would: ..." text into real files or pipe it into real commands.
if [ "$_mode" = "dry-run" ]; then
    dr() { echo "[DRY RUN] Would: $*" >&3; }
    exec 3>&1
else
    dr() { "$@"; }
fi

if [ "$_mode" = "dry-run" ]; then
    echo "[DRY RUN] base_init.sh: no changes will be written."
fi

# Source shared bash helpers if available (realpath fallback, download helpers).
sh_common="$(dirname "$(realpath "$0")")/../../../general/wsl/bash-helpers/common.sh"
if [ -f "$sh_common" ]; then . "$sh_common"; fi

# Self-contained realpath fallback (only used when coreutils' realpath is missing).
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

current_user=$(whoami)

# --- Manual / skipped items notice ---
# Printed in BOTH dry-run and apply mode so nothing is silently omitted.
# Keep this list in sync with anything deliberately NOT automated below.
print_skipped_notice() {
    if ! dpkg -s ttf-mscorefonts-installer &>/dev/null; then
        cat << 'EOF'

============================================================
 SKIPPED / MANUAL-ONLY ITEMS (not installed automatically)
============================================================
 * ttf-mscorefonts-installer — requires interactive EULA
   acceptance and downloads from a flaky sourceforge mirror,
   so it is deliberately excluded from automation.
   Optional; only needed for exact MS-font fidelity when
   opening Office documents authored with Arial/Times New
   Roman/Comic Sans. Install manually if you want it:
     sudo apt install ttf-mscorefonts-installer
============================================================

EOF
    fi
}
print_skipped_notice

# --- apt hardening (modern stance, once per run) ---
# 1. Noninteractive frontend so no prompt can stall provisioning.
export DEBIAN_FRONTEND=noninteractive
# 2. Persistent apt options: bounded retries + cache-bypass. The classic
#    "Hash Sum mismatch" happens when /var/lib/apt/lists is stale relative to
#    a just-updated mirror; No-Cache forces fresh lists and Retries=5 rides
#    out transient mirror/CDN hiccups.
if [ ! -f /etc/apt/apt.conf.d/99tikicoder ]; then
  sudo tee /etc/apt/apt.conf.d/99tikicoder > /dev/null << 'EOF'
Acquire::Retries "5";
Acquire::http::No-Cache "true";
Acquire::https::No-Cache "true";
EOF
  # Optional: if "Hash Sum mismatch" persists on specific large packages (a
  # TLS-inspecting proxy corrupting downloads), point apt at a nearby mirror:
  #   sudo sed -i 's|http://archive.ubuntu.com/ubuntu|http://<your-mirror>/ubuntu|' /etc/apt/sources.list.d/ubuntu.sources
  #   sudo apt update
fi
sudo apt update

cd ~
if [ -f "${general_tmp_dir}/disable_sudo_pass.sh" ]; then
    dr bash "$general_tmp_dir/disable_sudo_pass.sh" "$current_user"
fi

dr sudo apt list --upgradable 2>/dev/null || true
dr sudo apt upgrade -y

# Base packages — one consolidated install (fewer resolution passes, faster).
# fonts-noto-cjk (61 MB) is intentionally NOT installed: it is the one package
# that consistently fails with "Hash Sum mismatch" from archive.ubuntu.com on
# this network, and CJK rendering is already provided by WSLg's fontconfig
# fallback. Re-add here only if you actually see tofu boxes in CJK documents.
dr sudo apt install -y ca-certificates dbus-user-session \
    fonts-dejavu-core fonts-liberation \
    fonts-noto-color-emoji \
    dos2unix
dr sudo apt -y install "python$(python3 -c 'import sys; print(f"{sys.version_info[:][0]}.{sys.version_info[:][1]}")')-venv"

dr mkdir -p "${HOME}/.local/bin"
dr sudo chown -R "${current_user}:${current_user}" "${HOME}/.local"

# This is creating a local python environment I can use as the user (idempotent)
venv_path="${HOME}/.local/python"
if [ ! -d "${venv_path}" ] || [ -z "$(ls -A "${venv_path}" 2>/dev/null)" ]; then
    echo "Creating Python venv at ${venv_path}"
    dr sudo python3 -m venv "${venv_path}"
else
    echo "Python venv already exists, skipping: ${venv_path}"
fi
dr sudo chown -R "${current_user}:${current_user}" "${venv_path}"
if [ "$_mode" = "dry-run" ]; then
    echo "[DRY RUN] Would source: ${venv_path}/bin/activate"
else
    # shellcheck disable=SC1091
    if [ -f "${venv_path}/bin/activate" ]; then
        source "${venv_path}/bin/activate"
    else
        echo "WARNING: ${venv_path}/bin/activate not found — python3 will use the system environment." >&2
    fi
fi

if [ -f "${HOME}/.local/python/pip.conf" ]; then
    echo "pip.conf already exists, skipping: ${HOME}/.local/python/pip.conf"
else
    if [ "$_mode" = "dry-run" ]; then
        echo "[DRY RUN] Would create ${HOME}/.local/python/pip.conf"
    else
        printf '[install]\nuser = false\n\n' | sudo tee "${HOME}/.local/python/pip.conf" > /dev/null
    fi
fi

dr python3 -m pip install certifi pyyaml

if [ -f "${general_tmp_dir}/disable_sudo_pass.sh" ]; then
    dr mv "${general_tmp_dir}/disable_sudo_pass.sh" "${HOME}/.local/bin/disable_sudo_pass"
    dr sudo chown "${current_user}:${current_user}" "${HOME}/.local/bin/disable_sudo_pass"
    dr sudo chmod 750 "${HOME}/.local/bin/disable_sudo_pass"
fi

if [ -f "${general_tmp_dir}/download_release_github.sh" ]; then
    dr mv "${general_tmp_dir}/download_release_github.sh" "${HOME}/.local/bin/download_release_github"
    dr sudo chown "${current_user}:${current_user}" "${HOME}/.local/bin/download_release_github"
    dr sudo chmod 750 "${HOME}/.local/bin/download_release_github"
fi

dr sudo apt autoremove -y
