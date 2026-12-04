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
    echo "[DRY RUN] 1_init.sh: no changes will be written."
fi
