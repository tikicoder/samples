param([switch]$Apply)

# ============================================================
# 4_apps_with_gui.ps1 — Install GUI applications for WSLg
# Defaults to dry-run (no changes). Pass -Apply to execute.
# ============================================================

# --- Intent Summary (printed before admin/dry-run checks) ---
Write-Host "`n[4_apps_with_gui] Actions:" -ForegroundColor Cyan
$actions = @(
    "Deploy 4_apps_with_gui.sh to distro temp directory",
    "Execute the shell script inside WSL",
    "Clean up temporary files"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    Write-Host "[4_apps_with_gui] Complete (dry-run)" -ForegroundColor Gray
} else {
    $scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

    . "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

    $app_name = "4_apps_with_gui"
    . "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

    if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
    Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"

    $modeArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
    $scriptExitCode = 0
    try {
        wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "$modeArg" "'$($general_defaults.tmp_directory)'"
        $scriptExitCode = $LASTEXITCODE
    } finally {
        wsl -d $general_defaults.main_distro rm -f -- "$($general_defaults.tmp_directory)/$($app_name).sh"
    }

    if ($scriptExitCode -ne 0) {
        throw "[4_apps_with_gui] Shell script failed with exit code $scriptExitCode"
    }

    Write-Host "[4_apps_with_gui] Complete" -ForegroundColor Gray
}
