param([switch]$Apply)

# ============================================================
# 3_general_config.ps1 — General system configuration
# Defaults to dry-run (no changes). Pass -Apply to execute.
# ============================================================

# --- Intent Summary (printed before admin/dry-run checks) ---
Write-Host "`n[3_general_config] Actions:" -ForegroundColor Cyan
$actions = @(
    "No general WSL configuration actions are currently defined"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    Write-Host "[3_general_config] Complete (dry-run)" -ForegroundColor Gray
    exit 0
}

Write-Host "[3_general_config] No configuration changes to apply." -ForegroundColor Gray