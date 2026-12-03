$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"


if(-not $is_admin_context ){
  Write-Host "running as Admin"
  start-process -verb runas -ArgumentList "-Command $($scriptPath_init)\$($MyInvocation.MyCommand.Name)" pwsh
  exit
}

function Update-FolderView() {

  $Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
  Set-ItemProperty -Path $Path -Name "Hidden" -Value 1  
  Set-ItemProperty -Path $Path -Name "HideFileExt" -Value 0

}

write-host "Set folder view settings"
Update-FolderView

if ($SCRIPT_DRY_RUN) {
    Write-Host "[DRY RUN] Skipping Hyper-V enable" -ForegroundColor Magenta
} else {
    $hvStatus = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V -ErrorAction SilentlyContinue
    if ($hvStatus.State -ne 'Enabled') {
        Write-Host "Enabling Hyper-V (requires reboot)" -ForegroundColor Yellow
        DISM /Online /Enable-Feature /All /FeatureName:Microsoft-Hyper-V /norestart
    } else {
        Write-Host "Hyper-V is already enabled" -ForegroundColor Gray
    }
}

# Detect existing web server to avoid port conflicts
if ($SCRIPT_DRY_RUN) {
    Write-Host "[DRY RUN] Skipping IIS enable" -ForegroundColor Magenta
} else {
    $hasIis = (Get-WebConfiguration property -Filter system.webServer -Location $null -ErrorAction SilentlyContinue) -or (Get-Service W3SVC -ErrorAction SilentlyContinue)
    if ($hasIis) {
        Write-Host "IIS roles already detected — skipping" -ForegroundColor Gray
    } else {
        write-host "Enable IIS"
        dism /online /enable-feature /all `
          /featurename:WCF-Services45 `
          /featurename:WCF-TCP-PortSharing45 `
          /featurename:IIS-WebServerRole `
          /featurename:IIS-WebServer `
          /featurename:IIS-CommonHttpFeatures `
          /featurename:IIS-HttpErrors `
          /featurename:IIS-HttpRedirect `
          /featurename:IIS-ApplicationDevelopment `
          /featurename:IIS-HealthAndDiagnostics `
          /featurename:IIS-HttpLogging `
          /featurename:IIS-Security `
          /featurename:IIS-RequestFiltering `
          /featurename:IIS-URLAuthorization `
          /featurename:IIS-Performance `
          /featurename:IIS-HttpCompressionDynamic `
          /featurename:IIS-WebServerManagementTools `
          /featurename:IIS-IIS6ManagementCompatibility `
          /featurename:IIS-Metabase `
          /featurename:IIS-StaticContent `
          /featurename:IIS-DefaultDocument `
          /featurename:IIS-DirectoryBrowsing `
          /featurename:IIS-WebSockets `
          /featurename:IIS-ASPNET `
          /featurename:IIS-ASPNET45 `
          /featurename:IIS-HttpCompressionStatic `
          /featurename:IIS-ManagementConsole
    }
}

Write-Host "`nVisual C++ Redistributable: https://learn.microsoft.com/en-US/cpp/windows/latest-supported-vc-redist?view=msvc-170" -ForegroundColor Gray
Write-Host "App Installer (winget): https://apps.microsoft.com/store/detail/app-installer/9NBLGGH4NNS1" -ForegroundColor Gray
Write-Host "`nNext: running winget search dotnet..."

if ($SCRIPT_DRY_RUN) {
    Write-Host "[DRY RUN] Would run: winget search --id Microsoft.dotnet" -ForegroundColor Magenta
} else {
    winget search --id Microsoft.dotnet
}

