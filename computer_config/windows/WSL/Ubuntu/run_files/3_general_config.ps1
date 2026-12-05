param([switch]$Apply)

# ============================================================
# 3_general_config.ps1 — General system configuration
# Defaults to dry-run (no changes). Pass -Apply to execute.
# ============================================================

# --- Intent Summary (printed before admin/dry-run checks) ---
Write-Host "`n[3_general_config] Actions:" -ForegroundColor Cyan
$actions = @(
    "Apply general WSL system configuration settings"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    Write-Host "[3_general_config] Complete (dry-run)" -ForegroundColor Gray
} else {
    # --- Actions: apply general WSL system configuration settings ---

    if (-not $Apply.IsPresent) {
        Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
        Write-Host "[3_general_config] Complete (dry-run)" -ForegroundColor Gray
    } else {
        # --- Actions: apply general WSL system configuration settings ---

        $scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

        . "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"
        . "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

        # TODO: Add actual configuration commands here when ready.

        Write-Host "[3_general_config] Complete" -ForegroundColor Gray
    }

    # TODO: Add actual configuration commands here when ready.

    Write-Host "[3_general_config] Complete" -ForegroundColor Gray
}



