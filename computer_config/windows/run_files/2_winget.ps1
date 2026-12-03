$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

# --- Intent Summary (printed before admin check) ---
Write-Host "`n[2_winget] Actions:" -ForegroundColor Cyan
$applications = @(
    "Microsoft.dotNetFramework",
    ".NET SDK/LTS (auto-detect latest)",
    "Notepad++.Notepad++",
    "7zip.7zip",
    "WiresharkFoundation.Wireshark",
    "PuTTY.PuTTY",
    "Microsoft.VisualStudioCode",
    "Microsoft.PowerShell",
    "Microsoft.Edge",
    "Microsoft.WindowsTerminal",
    "IrfanSkiljan.IrfanView",
    "BlenderFoundation.Blender",
    "Kubernetes.kubectl",
    "Microsoft.Azure.Kubelogin",
    "OBSProject.OBSStudio",
    "Google.Chrome",
    "Mozilla.Firefox.DeveloperEdition",
    "SlackTechnologies.Slack",
    "Postman.Postman",
    "Microsoft.AzureCLI",
    "Microsoft.AzureStorageExplorer",
    "Python.Python.3.13",
    "Microsoft.Bicep"
)
Write-Host "  Install via winget:" -ForegroundColor Gray
foreach ($app in $applications) {
    Write-Host "    - $app" -ForegroundColor Gray
}

$actions = @(
    "Install NuGet package provider (prerequisite)",
    "Install Azure PowerShell modules (Az, PowerStig)",
    "Upgrade all managed apps",
    "Install VS Code Remote-WSL extension",
    "Refresh environment PATH variables",
    "Run VS Code widgets restore script"
)
Write-Host "`n  Additional:" -ForegroundColor Gray
foreach ($a in $actions) {
    Write-Host "    - $a" -ForegroundColor Gray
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

# Track apps managed by this script for targeted upgrades later
$managed_apps = @()

function install-app-winget() {
    param([string]$app_name)
    write-host "Installing - $($app_name)"
    if ([string]::IsNullOrWhiteSpace($($(winget upgrade -e --id $app_name).trim().tolower() -match "no installed package found"))) {
        write-host "$app_name already installed"
        return
    }
    write-host "$app_name Installing"
    winget install -e --id $app_name -s winget --accept-source-agreements --accept-package-agreements
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to install $app_name (exit code: $LASTEXITCODE)"
    } else {
        $managed_apps += $app_name
    }
}

function install-latest-dotnet() {
    write-host "Getting - Latest .NET SDK"
    try {
        $version_sdks = ($($(winget search --id Microsoft.dotnet) | ForEach-Object { $_.split("  ") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | ForEach-Object { $_.trim() } }) | Where-Object { $_ -match "microsoft\.dotnet\.sdk(.*)" -and $_ -notmatch "(.*)\.preview" } | Sort-Object -Descending)
        write-host "Installing - Latest .NET SDK: $($version_sdks[0])"
        if (-not [string]::IsNullOrWhiteSpace($version_sdks[0])) {
            install-app-winget $version_sdks[0]
        }
        if ($($version_sdks | Measure-Object).Count -gt 1) {
            write-host "Ensure LTS installed"
            write-host "Installing - Previous .NET SDK: $($version_sdks[1])"
            if (-not [string]::IsNullOrWhiteSpace($version_sdks[1])) {
                install-app-winget $version_sdks[1]
            }
        }
        return
    } catch {
    }
    write-host "Unable to find latest .net version"
}

install-app-winget -app_name "Microsoft.dotNetFramework"
install-latest-dotnet
install-app-winget -app_name "Notepad++.Notepad++"
install-app-winget -app_name "7zip.7zip"
install-app-winget -app_name "WiresharkFoundation.Wireshark"
install-app-winget -app_name "PuTTY.PuTTY"
install-app-winget -app_name "Microsoft.VisualStudioCode"
install-app-winget -app_name "Microsoft.PowerShell"
install-app-winget -app_name "Microsoft.Edge"
install-app-winget -app_name "Microsoft.WindowsTerminal"
install-app-winget -app_name "IrfanSkiljan.IrfanView"
install-app-winget -app_name "BlenderFoundation.Blender"

install-app-winget -app_name "Kubernetes.kubectl"
install-app-winget -app_name "Microsoft.Azure.Kubelogin"
# WSLg support this will be installed on wslG
# install-app-winget -app_name "GIMP.GIMP"
install-app-winget -app_name "OBSProject.OBSStudio"
install-app-winget -app_name "Google.Chrome"
install-app-winget -app_name "Mozilla.Firefox.DeveloperEdition"
install-app-winget -app_name "SlackTechnologies.Slack"
install-app-winget -app_name "Postman.Postman"
install-app-winget -app_name "Microsoft.AzureCLI"

# Azure CLI autocomplete registration
pwsh -c {
    Register-ArgumentCompleter -Native -CommandName az -ScriptBlock {
        param($commandName, $wordToComplete, $cursorPosition)
        $completion_file = New-TemporaryFile
        $env:ARGCOMPLETE_USE_TEMPFILES = 1
        $env:_ARGCOMPLETE_STDOUT_FILENAME = $completion_file
        $env:COMP_LINE = $wordToComplete
        $env:COMP_POINT = $cursorPosition
        $env:_ARGCOMPLETE = 1
        $env:_ARGCOMPLETE_SUPPRESS_SPACE = 0
        $env:_ARGCOMPLETE_IFS = "`n"
        $env:_ARGCOMPLETE_SHELL = 'powershell'
        az 2>&1 | Out-Null
        Get-Content $completion_file | Sort-Object | ForEach-Object {
            [System.Management.Automation.CompletionResult]::new($_, $_, "ParameterValue", $_)
        }
        Remove-Item $completion_file, Env:\_ARGCOMPLETE_STDOUT_FILENAME, Env:\ARGCOMPLETE_USE_TEMPFILES, Env:\COMP_LINE, Env:\COMP_POINT, Env:\_ARGCOMPLETE, Env:\_ARGCOMPLETE_SUPPRESS_SPACE, Env:\_ARGCOMPLETE_IFS, Env:\_ARGCOMPLETE_SHELL
    }
}

install-app-winget -app_name "Microsoft.AzureStorageExplorer"
install-app-winget -app_name "Python.Python.3.13"
install-app-winget -app_name "Microsoft.Bicep"

# Install NuGet first (needed for PSGallery module installs below)
powershell -Command "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force"

# Azure PowerShell modules (requires NuGet/PSGallery bootstrap)
pwsh -Command "Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force"
pwsh -Command "Install-Module -Name PowerStig -Scope CurrentUser -Force"

# Only upgrade managed apps (not ALL installed packages, which is unexpected)
if ($managed_apps.Count -gt 0) {
    Write-Host "Upgrading managed apps (${managed_apps.Count} total)..."
    foreach ($app in $managed_apps) {
        winget upgrade -e --id $app -s winget --accept-source-agreements --accept-package-agreements 2>&1 | Out-Null
    }
    Write-Host "Managed apps upgrade complete."
} else {
    Write-Host "No managed apps to upgrade."
}

# Ensure WSL Extension is installed
code --install-extension ms-vscode-remote.remote-wsl --force

# refresh Env Path
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")

# Import base Widgets (This includes the one for WSL)
Write-Host "If widgets fail with 'unable to get local issuer certificate' please ensure services like zscaler is off"
& "$(Join-Path -Path $root_path_samples -ChildPath "general_programming_scripting\powershell\vsCode\main.ps1")" -isRestore $true -skip_wsl $true