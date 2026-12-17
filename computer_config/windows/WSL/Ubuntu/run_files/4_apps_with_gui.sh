#!/bin/bash
set -e

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 4_apps_with_gui.sh [--dry-run | --apply] <tmp_directory>
#   --dry-run  : show intent, no actual changes (default)
#   --apply    : execute all commands
# ============================================================

# Default is dry-run unless --apply is specified.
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

# Accept the tmp directory as the first non-flag positional argument
# (robust whether the caller passes "script <tmpdir>" or "script --dry-run <tmpdir>").
general_tmp_dir=""
for _a in "$@"; do
  case "$_a" in
    --dry-run|--apply) ;;
    *) general_tmp_dir="$_a"; break ;;
  esac
done
if [ -z "$general_tmp_dir" ]; then
  echo "ERROR: no <tmp_directory> argument given" >&2
  exit 1
fi

# Source shared helpers (resolve_github_version / download_release_github).
# Resolve robustly: the script may run from its source location OR from a
# copied temp dir.
_sh_common=""
for _cand in \
    "$(dirname "$(realpath "$0")")/../../../general/wsl/bash-helpers/common.sh" \
    "$(dirname "$(realpath "$0")")/../../general/wsl/bash-helpers/common.sh" \
    "/home/$(whoami)/projects/git/tikicoder/samples/samples/computer_config/windows/general/wsl/bash-helpers/common.sh"; do
  if [ -f "$_cand" ]; then _sh_common="$_cand"; break; fi
done
if [ -n "$_sh_common" ]; then . "$_sh_common"; fi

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
    cat <<'EOF'
[DRY RUN] 4_apps_with_gui.sh: no changes will be written.
  - Refresh apt package lists
  - Install missing GUI packages
  - Install or update Google Chrome and Microsoft Edge
  - Install or update Freelens
EOF
    exit 0
fi

full_path=$(realpath $0)
dir_path=$(dirname $full_path)
parent_path=$(realpath "${dir_path}/../")

user_name=$(whoami)
user_home="/home/${user_name}"
user_aliases="${user_home}/.bashrc_alias"
# shellcheck disable=SC1091
if [ -f "${HOME}/.local/python/bin/activate" ]; then
    source "${HOME}/.local/python/bin/activate"
fi

tmp_directory=$general_tmp_dir

if ! mkdir -p -- "$tmp_directory"; then
  echo "[4_apps_with_gui] ERROR: could not create temporary directory: $tmp_directory" >&2
  exit 1
fi
work_dir=$(mktemp -d -- "${tmp_directory%/}/4_apps_with_gui.XXXXXX") || {
  echo "[4_apps_with_gui] ERROR: could not create a temporary work directory under $tmp_directory" >&2
  exit 1
}
if [ -z "$work_dir" ] || [ ! -d "$work_dir" ]; then
  echo "[4_apps_with_gui] ERROR: temporary work directory was not created: $work_dir" >&2
  exit 1
fi
cleanup() {
  rm -rf -- "$work_dir"
}
trap cleanup EXIT

if ! pushd "$work_dir" >/dev/null; then
  echo "[4_apps_with_gui] ERROR: could not enter temporary work directory: $work_dir" >&2
  exit 1
fi

# --- apt hardening and package refresh ---
export DEBIAN_FRONTEND=noninteractive
sudo apt -o Acquire::Retries=5 -o Acquire::http::No-Cache=true -o Acquire::https::No-Cache=true update

sudo apt install -y gnome-text-editor gedit gimp nautilus vlc x11-apps gtk2-engines-pixbuf

# https://github.com/microsoft/wslg#install-and-run-gui-apps
chrome_deb="$work_dir/google-chrome-stable.deb"
chrome_installed_version=$(dpkg-query -W -f='${Version}' google-chrome-stable 2>/dev/null || true)
if ! wget -q --show-progress -O "$chrome_deb" https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb; then
  echo "[chrome] ERROR: failed to download Google Chrome package" >&2
  exit 1
elif ! dpkg-deb --info "$chrome_deb" >/dev/null 2>&1; then
  echo "[chrome] ERROR: downloaded Google Chrome package is invalid" >&2
  exit 1
else
  chrome_candidate_version=$(dpkg-deb -f "$chrome_deb" Version)
  if [ -z "$chrome_installed_version" ] || dpkg --compare-versions "$chrome_candidate_version" gt "$chrome_installed_version"; then
    sudo apt install -f -y "$chrome_deb"
  else
    echo "[chrome] already at current version ($chrome_installed_version) — skipping install"
  fi
fi

## Microsoft Edge Stable Browser — use the official repo method so the version
## is never pinned in this script (a hardcoded pool URL 404s when MS rotates).
edge_keyring="/usr/share/keyrings/microsoft-edge.gpg"
edge_source="/etc/apt/sources.list.d/microsoft-edge.list"
if [ ! -s "$edge_keyring" ]; then
  edge_key_tmp=$(mktemp)
  if curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --max-time 120 https://packages.microsoft.com/keys/microsoft.asc -o "$edge_key_tmp" \
    && sudo gpg --dearmor --yes -o "$edge_keyring" "$edge_key_tmp"; then
    rm -f "$edge_key_tmp"
  else
    rm -f "$edge_key_tmp"
    echo "[edge] ERROR: failed to install Microsoft signing key" >&2
    exit 1
  fi
fi
edge_source_line="deb [arch=amd64 signed-by=${edge_keyring}] https://packages.microsoft.com/repos/edge stable main"
if [ -s "$edge_keyring" ] && { [ ! -f "$edge_source" ] || ! grep -Fxq "$edge_source_line" "$edge_source"; }; then
  printf '%s\n' "$edge_source_line" | sudo tee "$edge_source" >/dev/null
  sudo apt -o Acquire::Retries=5 -o Acquire::http::No-Cache=true -o Acquire::https::No-Cache=true update
fi
if [ -s "$edge_keyring" ] && [ -f "$edge_source" ]; then
  sudo apt install -y microsoft-edge-stable
fi

# NOTE: the commercial "lens" apt repo (k8slens.dev, Mirantis) is intentionally
# NOT configured — Lens went paid/enterprise after the Mirantis acquisition and
# the open-source Lens repo has been stale since Feb 2025. Freelens (below) is
# the actively maintained, fully free community fork and is the default here.
# If you ever want the old Lens back: sudo apt install lens after adding the
# k8slens.dev repo manually.
echo "freelens"
# Freelens is a free and open-source user interface designed for managing Kubernetes clusters
# https://github.com/freelensapp/freelens
# Resolve the latest release asset name at install time (nothing pinned).
if [ "$_mode" = "apply" ]; then
  freelens_tag=$(resolve_github_version "freelensapp" "freelens" "latest") || freelens_tag=""
  if [ -n "$freelens_tag" ]; then
    freelens_version="${freelens_tag#v}"
    freelens_installed_version=$(dpkg-query -W -f='${Version}' freelens 2>/dev/null || true)
    if [ -n "$freelens_installed_version" ] && dpkg --compare-versions "$freelens_installed_version" ge "$freelens_version"; then
      echo "[freelens] already at ${freelens_installed_version} — skipping install"
    else
      freelens_binary="Freelens-${freelens_version}-linux-amd64.deb"
      if download_release_github "freelensapp" "freelens" "${freelens_binary}" "${freelens_tag}"; then
        sudo apt install -f -y "/tmp/github-release/freelens/${freelens_binary}"
      else
        echo "[freelens] ERROR: failed to download ${freelens_tag}" >&2
        exit 1
      fi
    fi
  else
    echo "[freelens] ERROR: could not resolve latest release" >&2
    exit 1
  fi
fi
