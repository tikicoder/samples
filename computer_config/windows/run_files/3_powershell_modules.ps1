$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

# --- Intent Summary (printed before admin check) ---
Write-Host "`n[3_powershell_modules] Actions:" -ForegroundColor Cyan
$actions = @(
    "Install Az module for PowerShell Core 7",
    "Install Az module for Windows PowerShell 5.1",
    "Install NuGet package provider (prerequisite)",
    "Install PSRule modules (Azure Bicep validation)"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}
Write-Host "`n  Note: Az for Windows PowerShell 5.1 requires pause to verify .NET Framework version." -ForegroundColor Gray

# Exit early in dry-run mode so no admin-required ops are attempted
if ($SCRIPT_DRY_RUN) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

# --- Admin check (only needed when not in dry-run mode) ---
if (-not $is_admin_context) {
    Ensure-Admin -ScriptPath "$($scriptPath_init)\$($MyInvocation.MyCommand.Name)"
    exit
}

# NuGet prerequisite
powershell -Command "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force"

# Az for PowerShell Core 7
Write-Host "Installing Az module for PS Core..."
pwsh -Command Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force

# Az for Windows PowerShell 5.1 (requires .NET 4.7.2+)
Write-Host "`nInstalling Az for Windows PowerShell 5.1" -ForegroundColor Cyan
Write-Host "Requires PowerShell 5.1 and .NET Framework 4.7.2 or later"
Write-Host "Verifying .NET Framework version..." -ForegroundColor Gray
powershell -Command Write-Host `$PSVersionTable.PSVersion
Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP' -Recurse | Get-ItemProperty -Name version -EA 0 | Where { $_.PSChildName -Match '^(?!S)\p{L}'} | Select PSChildName, version
pause

Write-Host "Installing PowerShellGet (prerequisite)..."
powershell -command Install-Module -Name PowerShellGet -Force

Write-Host "Installing Az module for Windows PowerShell 5.1..."
pwsh -Command Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force

# PSRule for Azure Bicep validation
Write-Host "`nInstalling PSRule modules for Azure Bicep validation..." -ForegroundColor Cyan
pwsh -Command Install-Module -Name PSRule -Scope CurrentUser -Repository PSGallery -Force
Find-Module -Repository PSGallery -Name 'PSRule.Rules.*' | ForEach-Object {
    pwsh -Command Install-Module -Name $_.Name -Scope CurrentUser -Repository PSGallery -Force
}

Write-Host "PowerShell modules complete." -ForegroundColor Green