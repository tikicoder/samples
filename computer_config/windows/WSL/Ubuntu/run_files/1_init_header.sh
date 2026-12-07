#!/bin/bash

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 1_init.sh [--dry-run | --apply] <tmp_directory>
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


# Default is dry-run. Pass --apply to actually make changes.
if [ $# -lt 1 ]; then
    echo "Usage: $0 [--dry-run|--apply] <tmp_directory>"
    exit 1
fi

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
    echo "[DRY RUN] 1_init.sh: no changes will be written."
fi
