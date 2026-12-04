#!/usr/bin/env bash
# ============================================================
# 0_system.sh — System prerequisites
# Mirrors Windows run_files/0_init.ps1 intent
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

log "\n[0_system.sh] Actions:"
log "\033[1;36m  - Set locale (en_US.UTF-8)\033[0m"
log "\033[1;36m  - Ensure timezone is set\033[0m"
log "\033[1;36m  - Update system timezone data\033[0m"
log "\033[1;36m  - Fix /tmp permissions for WSL\033[0m"

# --- Locale ---
if [[ "$APPLY" == "true" ]]; then
    if ! locale -a 2>/dev/null | grep -qi 'en_us.utf8'; then
        log "Generating en_US.UTF-8 locale..."
        dry_run_or 'sudo locale-gen en_US.UTF-8'
        dry_run_or 'sudo update-locale LANG=en_US.UTF-8'
    else
        log_done "Locale en_US.UTF-8 already available"
    fi
else
    log_skip "Would generate locale en_US.UTF-8"
    log_skip "Would update /etc/default/locale"
fi

# --- Timezone ---
if [[ "$APPLY" == "true" ]]; then
    if [[ -z "$(timedatectl 2>/dev/null | grep 'Time zone' | awk '{print $3}')" ]] || \
       [[ ! -f /etc/localtime && ! -L /etc/localtime ]]; then
        log "Setting timezone to UTC..."
        dry_run_or 'sudo timedatectl set-timezone UTC 2>/dev/null || sudo ln -sf /usr/share/zoneinfo/UTC /etc/localtime'
    fi
else
    log_skip "Would set timezone"
fi

# --- Fix /tmp permissions (common WSL issue) ---
if [[ "$APPLY" == "true" ]]; then
    local_tmp_perms=$(stat -c '%a' /tmp 2>/dev/null || echo "")
    if [[ "$local_tmp_perms" != "1777" ]]; then
        log "Fixing /tmp permissions (WSL issue)..."
        dry_run_or 'sudo chmod 1777 /tmp'
    fi
else
    log_skip "Would fix /tmp permissions"
fi

log_done "[0_system.sh] complete"
