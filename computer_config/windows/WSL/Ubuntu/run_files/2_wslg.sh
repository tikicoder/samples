#!/bin/bash

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 2_wslg.sh [--dry-run | --apply] <tmp_directory>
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

# Accept the tmp directory as the first non-flag positional argument.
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
    echo "[DRY RUN] 2_wslg.sh: no changes will be written."
fi

# shellcheck disable=SC1091
if [ -f "${HOME}/.local/python/bin/activate" ]; then
  source "${HOME}/.local/python/bin/activate"
fi

user_name=$(whoami)
user_home="/home/${user_name}"

# Idempotent: only append LC_ALL once (this file is sourced by .bashrc via the
# .bashrc_* glob, so unguarded appends would grow it on every run).
if ! grep -qx 'export LC_ALL=C' "${user_home}/.bashrc_wslg" 2>/dev/null; then
  dr bash -c "cat >> '${user_home}/.bashrc_wslg' << 'EOF'
export LC_ALL=C
EOF"
fi

dr sudo chown "${user_name}:${user_name}" "${user_home}/.bashrc_wslg"
dr sudo chmod 644 "${user_home}/.bashrc_wslg"
