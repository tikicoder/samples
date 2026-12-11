param(
    [switch]$Apply,

    [Parameter(HelpMessage = "kind cluster upgrade mode: 'clean' deletes the existing 'default' cluster and recreates it (destroys all pods/volumes/images inside); 'persistent' (default) leaves a running cluster as-is.")]
    [ValidateSet("clean", "persistent")]
    [string]$UpgradeKind = "persistent"
)

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

# --- Intent Summary (printed before execution) ---
Write-Host "`n[1_init] Actions:" -ForegroundColor Cyan
Write-Host "  - Deploy base_init.sh to distro temp directory" -ForegroundColor Gray
Write-Host "  - Deploy wsl.conf template to distro" -ForegroundColor Gray
Write-Host "  - Execute base_init.sh inside the WSL distro" -ForegroundColor Gray
Write-Host "  - Clean up temporary files" -ForegroundColor Gray

# Exit early unless -Apply is passed
if (-not $Apply.IsPresent) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

$app_name = "1_init"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"

Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\config\wsl.conf" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\wsl.conf"


$modeArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
$kindUpgradeArg = "--upgrade-kind-$UpgradeKind"
wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "$modeArg" "$kindUpgradeArg" "'$($general_defaults.tmp_directory)'"
wsl -d $general_defaults.main_distro rm "$($general_defaults.tmp_directory)/$($app_name).sh"
