$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

# --- Intent Summary (printed before admin check) ---
Write-Host "`n[0_init] Actions:" -ForegroundColor Cyan
$osInfo = Get-CimInstance Win32_OperatingSystem | Select-Object -ExpandProperty Caption
$isHome = ($osInfo -match 'Home')
$actions = @(
    "Set folder view options (show hidden files, show file extensions)"
)
if (-not $isHome) {
    $actions += "Enable Hyper-V"
    $actions += "Enable IIS Web Server (all roles + features)"
} else {
    $actions += "[SKIP] Enable Hyper-V — not available on Windows Home editions"
    $actions += "[SKIP] Enable IIS Web Server — limited on Windows Home editions (use WSL/nginx instead)"
}
foreach ($a in $actions) {
    Write-Host "  - $a"
}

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

function Update-FolderView() {
    $Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
    Set-ItemProperty -Path $Path -Name "Hidden" -Value 1
    Set-ItemProperty -Path $Path -Name "HideFileExt" -Value 0
}

# --- Apply: folder view settings (works on all editions) ---
Update-FolderView
Write-Host "Folder view settings applied." -ForegroundColor Green

# --- Detect OS edition for feature detection ---
$osInfo = Get-CimInstance Win32_OperatingSystem | Select-Object -ExpandProperty Caption
$isHome = ($osInfo -match 'Home')
if ($isHome) {
    Write-Host "`nDetected Windows Home edition — some features unavailable:" -ForegroundColor Yellow
    Write-Host "  Hyper-V: Not supported (requires Pro/Enterprise)" -ForegroundColor Gray
    Write-Host "  IIS full roles: Limited support on Home" -ForegroundColor Gray
}

# --- Apply: Hyper-V (only on Pro/Enterprise) ---
if ($isHome) {
    Write-Host "[SKIP] Hyper-V — not supported on Windows Home editions." -ForegroundColor DarkGray
    Write-Host "  Alternative: Use WSL2 for virtualization, or upgrade to Pro." -ForegroundColor DarkGray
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
if ($isHome) {
    Write-Host "[SKIP] Full IIS Web Server — limited on Windows Home." -ForegroundColor DarkGray
    Write-Host "  Alternative: Use WSL with nginx or Python http.server for local development." -ForegroundColor DarkGray
} else {
    $hasIis = (Get-WebConfiguration property -Filter system.webServer -Location $null -ErrorAction SilentlyContinue) -or (Get-Service W3SVC -ErrorAction SilentlyContinue)
    if ($hasIis) {
        Write-Host "IIS roles already detected — skipping" -ForegroundColor Gray
    } else {
        Write-Host "Enable IIS Web Server..." -ForegroundColor Cyan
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
winget search --id Microsoft.dotnet