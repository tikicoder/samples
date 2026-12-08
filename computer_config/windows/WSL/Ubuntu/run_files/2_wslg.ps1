param([switch]$Apply)

# --- Intent Summary (printed before execution) ---
Write-Host "`n[2_wslg] Actions:" -ForegroundColor Cyan
Write-Host "  - Deploy WSLg helper config (.bashrc_wslg)" -ForegroundColor Gray
Write-Host "  - Set LC_ALL=C for consistent locale in WSL GUI apps" -ForegroundColor Gray

if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    Write-Host "[2_wslg] Complete (dry-run)" -ForegroundColor Gray
} else {
    # --- Actions: deploy WSLg config, set LC_ALL=C for GUI locale consistency ---

    $scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
    . "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"
    . "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

    $app_name = "2_wslg"

    if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
    Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"

    $modeArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "$modeArg" "'$($general_defaults.tmp_directory)'"
    wsl -d $general_defaults.main_distro rm "$($general_defaults.tmp_directory)/$($app_name).sh"

    Write-Host "[2_wslg] Complete" -ForegroundColor Gray
}
