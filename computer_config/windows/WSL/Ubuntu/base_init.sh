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
  #   sudo apt-get update
fi

# --- IPv4 preference for outbound connections ---
# WSL2's NAT networking has broken/slow IPv6 egress: dual-stack hosts
# (pkgs.k8s.io, packages.microsoft.com, github.com) resolve to IPv6 first,
# connections hang or fail with "bad record MAC" / 403, then only succeed on
# the IPv4 retry. Preferring IPv4 system-wide (RFC 3484 precedence) makes
# curl/apt/wget use the working path on the first attempt.
if ! grep -q "^precedence ::ffff:0:0/96" /etc/gai.conf 2>/dev/null; then
  echo "[network] adding IPv4 preference to /etc/gai.conf (WSL2 IPv6 egress workaround)"
  echo "precedence ::ffff:0:0/96  100" | sudo tee -a /etc/gai.conf > /dev/null
fi

# --- WSL2 TCP-corruption proxy (microsoft/WSL#42049): honor existing config ---
# A previous run (or -Proxy loopback from the Windows side) may have already
# pointed apt/curl/docker at the Windows-host proxy. Load that state so THIS
# run's apt/downloads immediately benefit, even before main_init.ps1 runs the
# full setup_wsl_proxy.sh pass below.
if [ -f "${HOME}/.local/config/wsl-proxy.env" ]; then
  # shellcheck disable=SC1091
  . "${HOME}/.local/config/wsl-proxy.env" 2>/dev/null || true
  if [ "${WSL_PROXY_MODE:-}" = "loopback" ] && [ -n "${WSL_PROXY_URL:-}" ]; then
    export http_proxy="$WSL_PROXY_URL" https_proxy="$WSL_PROXY_URL"
    export HTTP_PROXY="$WSL_PROXY_URL" HTTPS_PROXY="$WSL_PROXY_URL"
    export no_proxy="localhost,127.0.0.1,::1,169.254.169.254"
    export NO_PROXY="$no_proxy"
    export HUBBLE_SERVER="localhost:4245"
    if [ -f /usr/local/share/ca-certificates/mitmproxy-ca.crt ]; then
      export NODE_EXTRA_CA_CERTS="/usr/local/share/ca-certificates/mitmproxy-ca.crt"
      export NODE_USE_SYSTEM_CA="1"
    fi
    echo "[wsl-proxy] loaded existing proxy config from state file ($WSL_PROXY_URL)"
  fi
fi

# Run the base init steps (idempotent — each step checks for existing state)
sudo apt-get update

cd ~
if [ -f "${general_tmp_dir}/disable_sudo_pass.sh" ]; then
    dr bash "$general_tmp_dir/disable_sudo_pass.sh" "$current_user"
fi

# Helper: install only the apt packages that are NOT already present.
# Avoids re-running apt resolution for everything on subsequent runs.
apt_install_missing() {
    local missing=()
    local pkg
    for pkg in "$@"; do
        if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
            missing+=("$pkg")
        fi
    done
    if [ ${#missing[@]} -eq 0 ]; then
        echo "[apt] all requested packages already installed — skipping"
        return 0
    fi
    echo "[apt] installing missing packages: ${missing[*]}"
    dr sudo apt install -y "${missing[@]}"
}

# Upgrade only if there are upgradable packages (skip the resolution pass otherwise)
_upgradable=$(apt list --upgradable 2>/dev/null | grep -c "/" || true)
if [ "${_upgradable:-0}" -gt 0 ]; then
    echo "[apt] $_upgradable package(s) upgradable — upgrading"
    dr sudo apt upgrade -y
else
    echo "[apt] no upgradable packages — skipping upgrade"
fi

# Base packages — one consolidated install (fewer resolution passes, faster).
# fonts-noto-cjk (61 MB) is intentionally NOT installed: it is the one package
# that consistently fails with "Hash Sum mismatch" from archive.ubuntu.com on
# this network, and CJK rendering is already provided by WSLg's fontconfig
# fallback. Re-add here only if you actually see tofu boxes in CJK documents.
apt_install_missing ca-certificates dbus-user-session \
    fonts-dejavu-core fonts-liberation \
    fonts-noto-color-emoji \
    dos2unix
_pyver=$(python3 -c 'import sys; print(f"{sys.version_info[:][0]}.{sys.version_info[:][1]}")')
apt_install_missing "python${_pyver}-venv"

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

# Keep pip itself current (idempotent — only acts when a newer release exists).
# Runs in the user venv; the venv's pip.conf keeps it user-scoped.
if [ "$_mode" = "apply" ]; then
  # Compare only the numeric version. `pip --version` prints "pip 26.3.1 from
  # ..." — extract the token AFTER the literal word "pip" that is itself a
  # version-like string, not the word.
  _pip_cur=$(python3 -m pip --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
  _pip_lat=$(curl -fsSL --max-time 30 https://pypi.org/pypi/pip/json 2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["info"]["version"])' 2>/dev/null || true)
  if [ -n "$_pip_cur" ] && [ -n "$_pip_lat" ] && [ "$_pip_cur" != "$_pip_lat" ]; then
    echo "[pip] upgrading pip ${_pip_cur} -> ${_pip_lat}"
    python3 -m pip install --quiet --upgrade pip || echo "[pip] pip upgrade failed (offline?) — continuing" >&2
  else
    echo "[pip] pip is current (${_pip_cur:-unknown}) — skipping"
  fi
fi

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
