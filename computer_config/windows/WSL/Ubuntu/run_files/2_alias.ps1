param([switch]$Apply)

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

# --- Intent Summary (printed before execution) ---
Write-Host "`n[2_alias] Actions:" -ForegroundColor Cyan
Write-Host "  - Deploy alias helper script to distro" -ForegroundColor Gray
Write-Host "  - Configure bashrc aliases for gh, terraform, kubectl, browsers" -ForegroundColor Gray
Write-Host "  - Source .bashrc and .bashrc_alias to apply changes" -ForegroundColor Gray

# Exit early unless -Apply is passed
if (-not $Apply.IsPresent) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

$app_name = "2_alias"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"


$modeArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "$modeArg" "'$($general_defaults.tmp_directory)'"
wsl -d $general_defaults.main_distro rm "$($general_defaults.tmp_directory)/$($app_name).sh"
