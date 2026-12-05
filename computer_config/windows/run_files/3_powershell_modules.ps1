param([switch]$Apply)

# Defaults to dry-run (no changes). Pass -Apply to execute.

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

# --- Intent Summary (printed before admin check) ---
Write-Host "`n[3_powershell_modules] Actions:" -ForegroundColor Cyan
$actions = @(
    "Install NuGet package provider (prerequisite)",
    "Install Az module for PowerShell 7 (pwsh)",
    "Install PSRule modules (Azure Bicep validation)"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

# Exit early unless -Apply is passed
if (-not $Apply.IsPresent) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

# --- Admin check (only needed when not in dry-run mode) ---
if (-not $is_admin_context) {
    Ensure-Admin -ScriptPath "$($scriptPath_init)\$($MyInvocation.MyCommand.Name)"
    exit
}

# NuGet prerequisite
`$nugetCheck = Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue
if (`$nugetCheck) {
    Write-Host "[SKIP] NuGet already available" -ForegroundColor DarkGray
} else {
powershell -Command "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force"
}


# Az for PowerShell Core 7
if (Get-Module -ListAvailable -Name Az) {
    Write-Host "[SKIP] Az already installed" -ForegroundColor DarkGray
} else {
Write-Host "Installing Az module for PS Core..."
}


# # DISABLED — Az for Windows PowerShell 5.1 (no longer needed; use pwsh exclusively)
# Write-Host "`nInstalling Az for Windows PowerShell 5.1" -ForegroundColor Cyan
# Write-Host "Requires PowerShell 5.1 and .NET Framework 4.7.2 or later"
# Write-Host "Verifying .NET Framework version..." -ForegroundColor Gray
# powershell -Command Write-Host `$PSVersionTable.PSVersion
# Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP' -Recurse | Get-ItemProperty -Name version -EA 0 | Where { $_.PSChildName -Match '^(?!S)\p{L}'} | Select PSChildName, version
# pause
# 
# Write-Host "Installing PowerShellGet (prerequisite)..."
if (Get-Module -ListAvailable -Name PowerShellGet) {
    Write-Host "[SKIP] PowerShellGet already available" -ForegroundColor DarkGray
} else {
# powershell -command Install-Module -Name PowerShellGet -Force
}

# 
# Using pwsh (PowerShell 7) for all modules — PS 5.1 not required for Azure CLI/Az
# pwsh -Command Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force

# PSRule for Azure Bicep validation
Write-Host "`nInstalling PSRule modules for Azure Bicep validation..." -ForegroundColor Cyan
$psrule_modules = @("PSRule", "PSRule.Rules.Azure", "PSRule.Rules.Kubernetes")
foreach ($mod in $psrule_modules) {
    if (Get-Module -ListAvailable -Name $mod -ErrorAction SilentlyContinue) {
        Write-Host "  [SKIP] $mod already installed" -ForegroundColor DarkGray
    } else {
        Write-Host "  [INSTALLING] $mod..." -ForegroundColor Green
        pwsh -Command Install-Module -Name $mod -Scope CurrentUser -Repository PSGallery -Force
    }
}
Find-Module -Repository PSGallery -Name 'PSRule.Rules.*' | ForEach-Object {
    pwsh -Command Install-Module -Name $_.Name -Scope CurrentUser -Repository PSGallery -Force
}

# --- Final Summary ---
Write-Host "" -ForegroundColor Cyan
Write-Host "[SUMMARY] Module Results:" -ForegroundColor Cyan
$installed_count = 0
$skipped_count = 0
Write-Host "" -ForegroundColor Cyan
