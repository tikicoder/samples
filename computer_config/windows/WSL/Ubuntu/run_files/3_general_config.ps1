# ============================================================
# 3_general_config.ps1 — General system configuration
# ============================================================

# --- Intent Summary (printed before admin/dry-run checks) ---
Write-Host "`n[3_general_config] Actions:" -ForegroundColor Cyan
$actions = @(
    "Apply general WSL system configuration settings"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

# Exit early in dry-run mode so no admin-required ops are attempted
if ($SCRIPT_DRY_RUN) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"



