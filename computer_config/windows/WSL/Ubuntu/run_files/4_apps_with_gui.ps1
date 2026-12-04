# ============================================================
# 4_apps_with_gui.ps1 — Install GUI applications for WSLg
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

# Exit early in dry-run mode so no WSL ops are attempted
if ($SCRIPT_DRY_RUN) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

$app_name = "4_apps_with_gui"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"


wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "'$($general_defaults.tmp_directory)'"
wsl -d $general_defaults.main_distro rm "$($general_defaults.tmp_directory)/$($app_name).sh"
