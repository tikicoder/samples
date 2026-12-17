#!/bin/bash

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

# --- apt hardening (modern stance) ---
export DEBIAN_FRONTEND=noninteractive
sudo apt -o Acquire::Retries=5 -o Acquire::http::No-Cache=true -o Acquire::https::No-Cache=true update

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
    echo "[DRY RUN] 4_apps_with_gui.sh: no changes will be written."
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

tmp_directory=$1

mkdir -p $tmp_directory
pushd $tmp_directory

dr sudo apt install -y gnome-text-editor gedit gimp nautilus vlc x11-apps gtk2-engines-pixbuf

mkdir chrome
pushd chrome

# https://github.com/microsoft/wslg#install-and-run-gui-apps
dr sudo wget -O browser.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
if [ "$_mode" = "apply" ]; then
  dr sudo apt install -f -y ./browser.deb
fi

popd
rm -Rf chrome

mkdir edge
pushd edge

## Microsoft Edge Stable Browser — use the official repo method so the version
## is never pinned in this script (a hardcoded pool URL 404s when MS rotates).
if [ "$_mode" = "apply" ]; then
  if ! grep -rqs 'packages.microsoft.com/repos/edge' /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | sudo gpg --dearmor -o /usr/share/keyrings/microsoft-edge.gpg
    echo "deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft-edge.gpg] https://packages.microsoft.com/repos/edge stable main" | sudo tee /etc/apt/sources.list.d/microsoft-edge.list > /dev/null
  fi
  dr sudo apt-get update
  dr sudo apt install -y microsoft-edge-stable
fi

popd
rm -Rf edge


popd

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
    freelens_binary="Freelens-${freelens_tag#v}-linux-amd64.deb"
    if download_release_github "freelensapp" "freelens" "${freelens_binary}" "${freelens_tag}"; then
      sudo apt install -f -y "/tmp/github-release/freelens/${freelens_binary}"
    fi
  fi
fi
