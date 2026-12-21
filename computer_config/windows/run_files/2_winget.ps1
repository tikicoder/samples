param([switch]$Apply)

# Defaults to dry-run (no changes). Pass -Apply to execute.

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

# --- Live package detection (no admin required) ---
function Get-WinGetInstalledIds {
    try {
        $lines = & winget list --id 2>&1
        if ($LASTEXITCODE -ne 0 -or -not $lines) { return @{} }
        $installed = @{}
        foreach ($line in $lines) {
            if ($line -match '^--' -or [string]::IsNullOrWhiteSpace($line.Trim())) { continue }
            $ids = $line.Split("`t")[0].Trim()
            if (-not [string]::IsNullOrWhiteSpace($ids)) { $installed[$ids] = $true }
        }
        return $installed
    } catch {
        Write-Host "  [WARN] Could not query winget installed list — showing all packages." -ForegroundColor Yellow
        return @{} # Fall back: show everything
    }
}

# --- Detect installed package scope (System or User) so winget operations match ---
function Get-WinGetPackageScope {
    param([string]$Id)
    try {
        # --scope any returns both user and system installs, includes [User] or [System] tag
        $lines = & winget list --id $Id --scope any 2>&1
        if ($LASTEXITCODE -ne 0 -or -not $lines) { return 'any' }
        foreach ($line in $lines) {
            if ($line -match '\[User\]') { return 'user' }
            if ($line -match '\[System\]') { return 'system' }
        }
    } catch {}
    return 'any' # fall back to let winget decide
}

$script:_installed = Get-WinGetInstalledIds

# --- Intent Summary (printed after detection, before admin check) ---
Write-Host "`n[2_winget] Actions:" -ForegroundColor Cyan

# Package groups — shown as section headers with indented packages beneath each.
# Only displayed if they have at least one package NOT already installed.
$pkg_groups = @(
    @{
        Label   = ".NET / Runtimes"
        Packages = @(
            @{ Id = "Microsoft.dotNetFramework"; Note = "" },
            @{ Id = "(auto-detect .NET SDK/LTS)"; Note = "" }
        )
    },
    @{
        Label   = "Editors / IDEs (2)"
        Packages = @(
            @{ Id = "Notepad++.Notepad++"; Note = "Text editor" },
            @{ Id = "Microsoft.VisualStudioCode"; Note = "Code editor" }
        )
    },
    @{
        Label   = "Utilities (6)"
        Packages = @(
            @{ Id = "7zip.7zip"; Note = "Archive tool" },
            @{ Id = "IrfanSkiljan.IrfanView"; Note = "Image viewer" },
            @{ Id = "Kubernetes.kubectl"; Note = "CLI" },
            @{ Id = "Microsoft.Bicep"; Note = "Bicep CLI" },
            @{ Id = "Docker.Buildx"; Note = "Extended docker build (BuildKit)" },
            @{ Id = "ShiningLight.OpenSSL.Dev"; Note = "OpenSSL dev tooling" }
        )
    },
    @{
        Label   = "Network / Security (2)"
        Packages = @(
            @{ Id = "WiresharkFoundation.Wireshark"; Note = "Network analyzer" },
            @{ Id = "PuTTY.PuTTY"; Note = "SSH client" }
        )
    },
    @{
        Label   = "Browsers (3)"
        Packages = @(
            @{ Id = "Microsoft.Edge"; Note = "Default browser" },
            @{ Id = "Google.Chrome"; Note = "Alternate browser" },
            @{ Id = "Mozilla.Firefox.DeveloperEdition"; Note = "Dev browser" }
        )
    },
    @{
        Label   = "Terminal (1)"
        Packages = @(
            @{ Id = "Microsoft.WindowsTerminal"; Note = "Modern terminal" }
        )
    },
    @{
        Label   = "Azure / DevOps (5)"
        Packages = @(
            @{ Id = "Microsoft.Azure.Kubelogin"; Note = "K8s auth CLI" },
            @{ Id = "Microsoft.AzureCLI"; Note = "Azure CLI" },
            @{ Id = "Microsoft.AzureStorageExplorer"; Note = "GUI explorer" },
            @{ Id = "Postman.Postman"; Note = "API client" },
            @{ Id = "SlackTechnologies.Slack"; Note = "Chat client" }
        )
    },
    @{
        Label   = "Media / Design (2)"
        Packages = @(
            @{ Id = "OBSProject.OBSStudio"; Note = "Streaming/recording" },
            @{ Id = "BlenderFoundation.Blender"; Note = "3D modeling" }
        )
    },
    @{
        Label   = "Language (1)"
        Packages = @(
            @{ Id = "Python.Python.3.13"; Note = "LTS runtime" }
        )
    },
    @{
        Label   = "Cloud Native / Kubernetes (4)"
        Packages = @(
            @{ Id = "Helm.Helm"; Note = "K8s package manager" },
            @{ Id = "Radius.Radius"; Note = "Cloud application platform" },
            @{ Id = "Cilium.CiliumCLI"; Note = "Cilium CLI" },
            @{ Id = "Cilium.Hubble"; Note = "Cilium observability CLI" }
        )
    }
)

# --- Render only pending (not-installed) packages, skip empty categories ---
$pendingTotal = 0
$globalInstalledTotal = 0

foreach ($g in $pkg_groups) {
    # First pass: check if this group has any pending items
    $hasPending = $false
    foreach ($p in $g.Packages) {
        if (-not $script:_installed.ContainsKey($p.Id)) { $hasPending = $true; break }
    }
    if (-not $hasPending) { continue } # skip empty categories

    # Count installed in this group before printing
    $gInstalled = 0
    foreach ($p in $g.Packages) {
        if ($script:_installed.ContainsKey($p.Id)) { $gInstalled++ }
    }
    $gTotal     = $g.Packages.Count
    $globalInstalledTotal += $gInstalled

    # Clean label: strip "(N)" suffix from the original label
    $cleanLabel = [regex]::Replace($g.Label, '\s*\(\d+\)\s*$', '')

    Write-Host "    $($cleanLabel):" -ForegroundColor Cyan

    foreach ($p in $g.Packages) {
        if ($script:_installed.ContainsKey($p.Id)) {
            # Already installed — dark text with indicator
            if ([string]::IsNullOrWhiteSpace($p.Note)) {
                Write-Host "      - $($p.Id)" -ForegroundColor DarkGreen
            } else {
                Write-Host "      - $($p.Id)`t# $($p.Note) [already installed]" -ForegroundColor DarkGray
            }
        } else {
            # Pending install — bright text (white or gray if note present)
            if ([string]::IsNullOrWhiteSpace($p.Note)) {
                Write-Host "      - $($p.Id)" -ForegroundColor White
            } else {
                Write-Host "      - $($p.Id)`t# $($p.Note)" -ForegroundColor Gray
            }
            $pendingTotal++
        }
    }

    if ($gInstalled -gt 0) {
        Write-Host "      [already installed: $gInstalled / $gTotal]" -ForegroundColor DarkGray
    }
}

Write-Host "`n  Total packages pending install: $($pendingTotal) of $($globalInstalledTotal + $pendingTotal)" -ForegroundColor Yellow

# Additional non-winget actions
Write-Host "`n  Additional:" -ForegroundColor Gray
$extras = @(
    "Install NuGet package provider",
    "Install Az + PowerStig PowerShell modules",
    "Upgrade managed winget apps",
    "Install VS Code Remote-WSL extension",
    "Refresh environment PATH variables",
    "Install krew (kubectl plugin manager)",
    "Install krew plugins: ctx + ns",
    "Register kubectl PowerShell completion + 'k' alias",
    "Run 'rad bicep download' after Radius install",
    "Install docker CLI plugins: buildx (winget) + compose (GitHub release)",
    "Run VS Code widgets restore script"
)
foreach ($e in $extras) {
    Write-Host "    - $e" -ForegroundColor DarkGray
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

# Track apps managed by this script for targeted upgrades later
$managed_apps = @()

# --- Check if package is installed (query with --scope any to catch both) ---
function Test-PackageInstalled {
    param([string]$Id)
    try {
        $result = & winget list --id $Id --scope any 2>&1 | Out-String
        return ($null -ne $result) -and (-not [string]::IsNullOrWhiteSpace($result.Trim()))
    } catch { return $false }
}

function install-app-winget() {
    param([string]$app_name)

    # Microsoft.dotNetFramework is built into Windows, not a winget package
    if ($app_name -eq "Microsoft.dotNetFramework") {
        write-host "Skipping - $($app_name) — bundled with Windows" -ForegroundColor DarkGray
        return
    }

    write-host "Installing - $($app_name)" -ForegroundColor White

    # Determine installed scope for this package
    $scope = Get-WinGetPackageScope -Id $app_name
    if ($scope -eq 'system') {
        Write-Host "  [Scope: System]" -ForegroundColor Gray
    } else {
        Write-Host "  [Scope: User or mixed]" -ForegroundColor Gray
    }

    # Check if already installed using the same scope detection
    if (Test-PackageInstalled -Id $app_name) {
        write-host "$app_name already installed" -ForegroundColor DarkGreen
        return
    }

    # Install with --scope any so winget picks the right installer (MSI vs EXE, user vs system)
    winget install -e --id $app_name -s winget --accept-source-agreements --accept-package-agreements --scope any
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "Failed to install $app_name (exit code: $LASTEXITCODE)"
    } else {
        $script:managed_apps += $app_name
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

# Refresh PATH so kubectl (freshly installed by winget) is callable below
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")

# --- krew (kubectl plugin manager) ---
# https://krew.sigs.k8s.io/docs/user-guide/setup/install/
$commandName = (Get-Command -ErrorAction SilentlyContinue -Name kubectl)?.Name
if ($commandName -ne $null -and $commandName -ne "") {
    $krewRoot  = Join-Path $env:USERPROFILE ".krew"
    $krewBin   = Join-Path $krewRoot "bin"
    $krewExe   = Join-Path $krewBin "krew.exe"

    if (Test-Path $krewExe) {
        Write-Host "[krew] already installed — skipping" -ForegroundColor DarkGray
    } else {
        Write-Host "[krew] Installing..." -ForegroundColor Green
        $krewVersion = "0.4.4" # https://github.com/kubernetes-sigs/krew/releases/latest
        $krewZip     = Join-Path $env:TEMP "krew_windows_amd64.tar.gz"
        $krewExtract = Join-Path $env:TEMP "krew_extract"
        New-Item -ItemType Directory -Force -Path $krewExtract | Out-Null
        try {
            Invoke-WebRequest -Uri "https://github.com/kubernetes-sigs/krew/releases/download/v${krewVersion}/krew-windows_amd64.tar.gz" -OutFile $krewZip -UseBasicParsing -TimeoutSec 120
            tar -xzf $krewZip -C $krewExtract
            & (Join-Path $krewExtract "krew-windows_amd64.exe") install krew
            if ($LASTEXITCODE -eq 0) {
                # Persist krew's bin dir on the user PATH (idempotent)
                $userPath = [System.Environment]::GetEnvironmentVariable("Path", "User")
                if (-not ($userPath -split ';' | Where-Object { $_ -ieq $krewBin })) {
                    [System.Environment]::SetEnvironmentVariable("Path", "$userPath;$krewBin", "User")
                    Write-Host "[krew] added $krewBin to user PATH" -ForegroundColor Gray
                }
                if (-not ($env:Path -split ';' | Where-Object { $_ -ieq $krewBin })) { $env:Path += ";$krewBin" }
            } else {
                Write-Warning "[krew] install failed (exit code: $LASTEXITCODE)"
            }
        } catch {
            Write-Warning "[krew] install failed: $_"
        } finally {
            Remove-Item -Force -Recurse -ErrorAction SilentlyContinue $krewZip, $krewExtract
        }
    }

    # krew plugins: ctx (kubectx) + ns (namespace switching)
    if (Test-Path $krewExe) {
        # Ensure krew is callable in this session (krew install just added it to PATH)
        $krewCommand = (Get-Command -ErrorAction SilentlyContinue -Name krew)?.Name
        if ($krewCommand -eq $null -or $krewCommand -eq "") {
            if (Test-Path $krewExe) { $env:Path += ";$krewBin" }
        }
        $installedPlugins = @()
        $krewCommand = (Get-Command -ErrorAction SilentlyContinue -Name krew)?.Name
        if ($krewCommand -ne $null -and $krewCommand -ne "") {
            $installedPlugins = @(&(kubectl krew list) 2>$null | ForEach-Object { ($_ -split '\s+')[0].Trim() } | Where-Object { $_ })
        }
        foreach ($plugin in @("ctx", "ns")) {
            if ($installedPlugins -contains $plugin) {
                Write-Host "[krew] plugin '$plugin' already installed — skipping" -ForegroundColor DarkGray
                continue
            }
            Write-Host "[krew] Installing plugin '$plugin'..." -ForegroundColor Gray
            & kubectl krew install $plugin
            if ($LASTEXITCODE -ne 0) {
                Write-Warning "[krew] '$plugin' plugin install skipped (offline or unavailable)"
            }
        }
    }

    # kubectl PowerShell completion + 'k' alias — persisted in the PowerShell 7
    # (pwsh) profile so interactive sessions pick them up automatically.
    $profileLine = 'Register-ArgumentCompleter -Native -CommandName kubectl -ScriptBlock { param($wordToComplete) kubectl completion powershell | Out-String | Invoke-Expression }; Set-Alias -Name k -Value kubectl -Force -Option AllScope'
    $pwshProfilePath = [System.IO.Path]::Combine(
        [System.Environment]::GetFolderPath('MyDocuments'),
        'PowerShell', 'Microsoft.PowerShell_profile.ps1'
    )
    $pwshProfileContent = Get-Content $pwshProfilePath -Raw -ErrorAction SilentlyContinue
    if ($pwshProfileContent -and $pwshProfileContent.Contains('Register-ArgumentCompleter -Native -CommandName kubectl')) {
        Write-Host "[kubectl] completion + 'k' alias already in profile — skipping" -ForegroundColor DarkGray
    } else {
        $profileDir = Split-Path $pwshProfilePath -Parent
        if (-not (Test-Path $profileDir)) { New-Item -ItemType Directory -Force -Path $profileDir | Out-Null }
        Add-Content -Path $pwshProfilePath -Value "`n# kubectl completion + k alias (added by computer_config)`n$profileLine"
        Write-Host "[kubectl] registered completion + 'k' alias in $pwshProfilePath" -ForegroundColor Gray
    }

    # Apply in the current session as well
    Register-ArgumentCompleter -Native -CommandName kubectl -ScriptBlock { param($wordToComplete) kubectl completion powershell | Out-String | Invoke-Expression }
    Set-Alias -Name k -Value kubectl -Force -Option AllScope
} else {
    Write-Warning "[krew] kubectl not found on PATH — skipping krew + kubectl completion setup"
}

install-app-winget -app_name "Microsoft.Azure.Kubelogin"
# WSLg support this will be installed on wslG
# install-app-winget -app_name "GIMP.GIMP"
install-app-winget -app_name "OBSProject.OBSStudio"
install-app-winget -app_name "Google.Chrome"
install-app-winget -app_name "Mozilla.Firefox.DeveloperEdition"
install-app-winget -app_name "SlackTechnologies.Slack"
install-app-winget -app_name "Postman.Postman"
install-app-winget -app_name "Microsoft.AzureCLI"
install-app-winget -app_name "Docker.DockerCLI"

# --- Cloud Native / Kubernetes tooling ---
install-app-winget -app_name "Helm.Helm"
install-app-winget -app_name "Cilium.CiliumCLI"
install-app-winget -app_name "Cilium.Hubble"

# Radius last among this group: 'rad bicep download' needs the rad CLI on PATH,
# so refresh PATH before invoking it.
install-app-winget -app_name "Radius.Radius"
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
$radCommand = (Get-Command -ErrorAction SilentlyContinue -Name rad)?.Name
if ($radCommand -ne $null -and $radCommand -ne "") {
    Write-Host "[rad] Running 'rad bicep download'..." -ForegroundColor Gray
    & rad bicep download
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "[rad] 'rad bicep download' failed (exit code: $LASTEXITCODE)"
    } else {
        Write-Host "[rad] Bicep module downloaded for Radius" -ForegroundColor Green
    }
} else {
    Write-Warning "[rad] rad CLI not found on PATH — skipping 'rad bicep download'"
}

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
install-app-winget -app_name "ShiningLight.OpenSSL.Dev"

# The OpenSSL MSI does not add its bin dir to PATH — append it if missing so the
# 'openssl' CLI is reachable from new shells. Requires elevation; if denied, warn.
$openSslBin = "C:\Program Files\OpenSSL-Win64\bin"
if (Test-Path $openSslBin) {
    $envKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment"
    try {
        $machinePath = (Get-ItemProperty -Path $envKey -Name Path -ErrorAction Stop).Path
        if ($machinePath -notlike "*OpenSSL-Win64*") {
            Set-ItemProperty -Path $envKey -Name Path -Value "$machinePath;$openSslBin" -Type ExpandString -ErrorAction Stop
            Write-Host "[openssl] Added $openSslBin to Machine PATH" -ForegroundColor Green
        }
    } catch {
        Write-Warning "[openssl] Could not update Machine PATH (needs elevation): $_"
    }
    if (-not $env:Path.Contains("OpenSSL-Win64")) {
        $env:Path = "$($env:Path);$openSslBin"
    }
}

# --- Docker CLI plugins for the Windows docker.exe ---
# Docker.Buildx comes from winget; docker compose has no winget package, so it
# is fetched from the GitHub release and dropped into the docker CLI plugin dirs.
# The winget Docker.DockerCLI package dir is patched FIRST so the docker.exe the
# user actually invokes picks the plugins up, then standard plugin dirs get the
# same copies for robustness.
# Required for 'docker build' (BuildKit) and 'docker compose' on the host side
# of the TCP bridge to the WSL docker daemon.
$wingetDockerPkgDir = Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Directory -Filter "Docker.DockerCLI*" -ErrorAction SilentlyContinue |
    Where-Object { Test-Path (Join-Path $_.FullName "docker\docker.exe") } |
    Select-Object -First 1

function Get-DockerCliPluginDirs {
    $dirs = @()
    if ($script:wingetDockerPkgDir) {
        $dockerDir = Join-Path $script:wingetDockerPkgDir.FullName "docker"
        if (Test-Path $dockerDir) { $dirs += $dockerDir }
    }
    $dirs += (Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Links")
    $dirs += (Join-Path $env:ProgramFiles "Docker\cli-plugins")
    $dirs += (Join-Path $env:USERPROFILE ".docker\cli-plugins")
    return $dirs
}

function Install-DockerCliPlugin {
    param(
        [string]$PluginName,
        [string]$ExePath,
        [string]$DownloadUrl
    )
    if (-not $ExePath -or -not (Test-Path $ExePath)) {
        if (-not $DownloadUrl) {
            Write-Warning "[docker-plugins] $PluginName not found and no download URL provided"
            return $false
        }
        $tmpExe = Join-Path $env:TEMP "docker-$PluginName.exe"
        try {
            Write-Host "[docker-plugins] Downloading $PluginName..." -ForegroundColor Gray
            Invoke-WebRequest -Uri $DownloadUrl -OutFile $tmpExe -UseBasicParsing -TimeoutSec 180
            $ExePath = $tmpExe
        } catch {
            Write-Warning "[docker-plugins] Failed to download $PluginName : $_"
            return $false
        }
    }
    $installed = $false
    foreach ($d in (Get-DockerCliPluginDirs)) {
        try {
            New-Item -ItemType Directory -Force -Path $d | Out-Null
            Copy-Item -Force -Path $ExePath -Destination (Join-Path $d "docker-$PluginName.exe")
            Write-Host "[docker-plugins] Installed docker-$PluginName.exe -> $d" -ForegroundColor Green
            $installed = $true
        } catch {
            Write-Warning "[docker-plugins] Copy to $d failed : $_"
        }
    }
    if (Test-Path (Join-Path $env:TEMP "docker-$PluginName.exe")) {
        Remove-Item -Force (Join-Path $env:TEMP "docker-$PluginName.exe") -ErrorAction SilentlyContinue
    }
    return $installed
}

# Locate the buildx plugin: winget installs it as its own package
# (Docker.Buildx), with a PATH alias; also accept docker-buildx.exe sitting
# next to docker.exe or on PATH from older installs.
$buildxExe = $null
if ($wingetDockerPkgDir) {
    $candidate = Join-Path $wingetDockerPkgDir.FullName "docker\docker-buildx.exe"
    if (Test-Path $candidate) { $buildxExe = $candidate }
}
if (-not $buildxExe) {
    $buildxPkgDir = Get-ChildItem -Path "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Directory -Filter "Docker.Buildx*" -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName "docker-buildx.exe") } |
        Select-Object -First 1
    if ($buildxPkgDir) { $buildxExe = Join-Path $buildxPkgDir.FullName "docker-buildx.exe" }
}
if (-not $buildxExe) {
    $buildxExe = (Get-Command docker-buildx -ErrorAction SilentlyContinue)?.Source
}

$composeAsset = "https://github.com/docker/compose/releases/latest/download/docker-compose-windows-$(if ([System.Environment]::Is64BitOperatingSystem) { 'x86_64' } else { 'i386' }).exe"
Install-DockerCliPlugin -PluginName "buildx" -ExePath $buildxExe
Install-DockerCliPlugin -PluginName "compose" -ExePath $null -DownloadUrl $composeAsset

# Install NuGet first (needed for PSGallery module installs below)

# Tracking counters for final summary
$install_count = 0
$skip_count = 0

powershell -Command "Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force"

# Azure PowerShell modules (requires NuGet/PSGallery bootstrap)
pwsh -Command "Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force"
pwsh -Command "Install-Module -Name PowerStig -Scope CurrentUser -Force"

# Only upgrade managed apps (not ALL installed packages, which is unexpected)
if ($managed_apps.Count -gt 0) {
    Write-Host "Upgrading managed apps (${managed_apps.Count} total)..."
    foreach ($app in $managed_apps) {
        winget upgrade -e --id $app -s winget --accept-source-agreements --accept-package-agreements --scope any 2>&1 | Out-Null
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
