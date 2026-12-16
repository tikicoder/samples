#!/bin/bash

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 2_alias.sh [--dry-run | --apply] <tmp_directory>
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

# Accept the tmp directory whether it is "$1" (script invoked as: script <tmpdir>)
# or "$2" (caller prepends a mode flag as a positional, e.g. main_init.ps1 base_init flow).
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
    echo "[DRY RUN] 2_alias.sh: no changes will be written."
fi

if [ ! $(command -v "realpath") ]; then
    realpath() {
    OURPWD=$PWD
    cd "$(dirname "$1")"
    LINK=$(readlink "$(basename "$1")")
    while [ "$LINK" ]; do
        cd "$(dirname "$LINK")"
        LINK=$(readlink "$(basename "$1")")
    done
    REALPATH="$PWD/$(basename "$1")"
    cd "$OURPWD"
    echo "$REALPATH"
    }
fi

full_path=$(realpath $0)
dir_path=$(dirname $full_path)
parent_path=$(realpath "${dir_path}/../")

user_name=$(whoami)
user_home="/home/${user_name}"
user_aliases="${user_home}/.bashrc_alias"

mkdir -p "${user_home}/.local/bin"
# shellcheck disable=SC1091
if [ -f "${HOME}/.local/python/bin/activate" ]; then
    source "${HOME}/.local/python/bin/activate"
fi

tmp_directory=$general_tmp_dir

# Docker group ID for adding user to docker group
docker_groupid=$(grep '^docker:' /etc/group | cut -d: -f3 || echo "")

mkdir -p $tmp_directory
pushd $tmp_directory

if [ ! -f "${user_aliases}" ]; then
  dr touch "${user_aliases}"
fi
# In apply mode the file now exists; in dry-run it may not — guard reads below.
touch "${user_aliases}" 2>/dev/null || true

if [ $(grep -ic "bashrc_extra_FILES=" "${user_home}/.bashrc" ) -lt 1  ]; then
  dr echo "" >> "${user_home}/.bashrc"
  dr cat >> "${user_home}/.bashrc" << EOF
bashrc_extra_FILES="\${HOME}/.bashrc_*";
for bashrc_extra in \$bashrc_extra_FILES; do
   . "\$bashrc_extra"
done;
EOF
fi

# Allow GITHUB_USERNAME to be overridden (defaults to tikicoder)
github_user="${GITHUB_USERNAME:-tikicoder}"

if [ ! $(command -v "gh") ]; then
  if [ $(grep -ic "alias ghtikiauth='gh auth switch -u ${github_user};gh auth setup-git'" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias ghtikiauth='gh auth switch -u ${github_user};gh auth setup-git'" >> "${user_aliases}"
    dr echo "alias gittikiauth=ghtikiauth" >> "${user_aliases}"
  fi
  if [ $(grep -ic "alias ghtiki='gh auth switch -u ${github_user};gh auth setup-git;gh'" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias ghtiki='gh auth switch -u ${github_user};gh auth setup-git;gh'" >> "${user_aliases}"
  fi
  if [ $(grep -ic "alias gittiki='gh auth switch -u ${github_user};gh auth setup-git;git'" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias gittiki='gh auth switch -u ${github_user};gh auth setup-git;git'" >> "${user_aliases}"
  fi
fi


if [ ! $(command -v "terraform") ]; then
  if [ $(grep -ic "alias tf=terraform" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias tf=terraform" >> "${user_aliases}"
  fi
fi
# The `k` alias is useful regardless of whether kubectl is installed yet —
# the guard previously inverted this (only added it when kubectl was MISSING).
if [ $(grep -ic "alias k=kubectl" "${user_aliases}" ) -lt 1  ]; then
  dr echo "alias k=kubectl" >> "${user_aliases}"
fi
# `kubectl ctx` / `k ctx` context switching — provided by the kubectx krew plugin
# (krew plugins are invoked as `kubectl <plugin>`, so this works with or without the k alias).
if [ $(command -v "kubectl") ] && [ $(command -v krew 2>/dev/null || command -v "${HOME}/.krew/bin/krew" 2>/dev/null) ]; then
  if ! kubectl ctx &>/dev/null 2>&1 && ! krew ctx &>/dev/null 2>&1; then
    dr krew install ctx 2>/dev/null || echo "[alias] krew 'ctx' plugin install skipped (offline or unavailable)" >&2
  fi
fi
# kubectx + kubens: convenient aliases for cluster/context switching (installed as separate binaries)
if [ $(command -v "kubectl") ] && [ $(command -v "kubectx") ]; then
  if [ $(grep -ic "alias kctx=kubectx" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias kctx=kubectx" >> "${user_aliases}"
  fi
fi
if [ $(command -v "kubectl") ] && [ $(command -v "kubens") ]; then
  if [ $(grep -ic "alias knsv=kubens" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias knsv=kubens" >> "${user_aliases}"
  fi
fi
if [ ! $(command -v "microsoft-edge") ]; then
  if [ $(grep -ic "ie-edge=" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias ie-edge='2>/dev/null 1>&2 microsoft-edge --enable-unsafe-swiftshader &'" >> "${user_aliases}"
  fi
fi
if [ ! $(command -v "google-chrome") ]; then
  if [ $(grep -ic "chrome-google=" "${user_aliases}" ) -lt 1  ]; then
    dr echo "alias chrome-google='2>/dev/null 1>&2 google-chrome --disable-gpu &'" >> "${user_aliases}"
  fi
fi
dr echo "" >> "${user_aliases}"

. "$user_home/.bashrc"
. "$user_home/.bashrc_alias"

if [ "$_mode" = "apply" ]; then
  az --version
  aws --version
fi


popd

