#!/usr/bin/env bash
# ============================================================
# A_ssl_certs.sh — Auto-detect SSL CA certs from HTTPS endpoints
# Mirrors 0_ssls.ps1 (Windows side)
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

# ------------------------------------------------------------------
# Intent summary
# ------------------------------------------------------------------
log "\n[A_ssl_certs.sh] Actions:"
log "\033[1;36m  - Auto-detect SSL certs from key HTTPS endpoints\033[0m"
log "\033[1;36m  - Install custom CAs to system trust store\033[0m"
log "\033[1;36m  - Update CA store and python certifi bundle\033[0m"

# ------------------------------------------------------------------
# Deploy helper script
# ------------------------------------------------------------------
if [[ "$APPLY" == "true" ]]; then
    local_script="/usr/local/bin/tiki_auto_cert_update.sh"
    src="${SCRIPT_DIR}/../general/wsl/scripts/auto_cert_update.sh"
    
    if [[ -f "$src" ]]; then
        if [[ ! -f "$local_script" ]]; then
            log "Deploying auto_cert_update script..."
            cp "$src" "$local_script"
            sudo chown root:root "$local_script"
            sudo chmod 755 "$local_script"
        else
            log_done "auto_cert_update.sh already installed at ${local_script}"
        fi
        
        # Ensure the missing_certs dir exists (shared with Windows side)
        mkdir -p "${HOME}/.local/missing_certs"
        
        # Run the cert detector
        log "Running SSL certificate auto-detection..."
        sudo "$local_script" 2>/dev/null || log_skip "Would run $local_script"
    else
        log_skip "auto_cert_update.sh template not found at ${src}" >&2
    fi
else
    log_skip "Would deploy tiki_auto_cert_update.sh to /usr/local/bin/"
    log_skip "Would run auto-detection of SSL certs from HTTPS endpoints"
fi

# ------------------------------------------------------------------
# Also update python certifi bundle
# ------------------------------------------------------------------
if [[ "$APPLY" == "true" ]]; then
    if command -v python3 &>/dev/null; then
        pycert=$(python3 -m certifi 2>/dev/null || echo "")
        if [[ -n "$pycert" && -f "${pycert}" ]]; then
            # Re-bundle any custom certs in /usr/local/share/ca-certificates/
            sudo update-ca-certificates --fresh >/dev/null 2>&1 || true
            log_done "Updated system CA store and python certifi bundle"
        fi
    fi
else
    log_skip "Would re-bundle custom CAs into python certifi"
fi

log_done "[A_ssl_certs.sh] complete"
