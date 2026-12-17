param(
    [Parameter(HelpMessage = "Apply changes to the system.")]
    [switch]$Apply,

    [Parameter(HelpMessage = "Display help message and exit.")]
    [switch]$Help,

    [Parameter(HelpMessage = "Unregister the WSL distro and exit.")]
    [switch]$Reset,

    [Parameter(HelpMessage = "Uninstall WSL and unregister all distros.")]
    [switch]$Clean,

    [Parameter(HelpMessage = "Override detected memory in GB (e.g., -Memory 16).")]
    [string]$Memory = "",

    [Parameter(HelpMessage = "Override CPU processors (-1 = all cores).")]
    [string]$Processors = "",

    [Parameter(HelpMessage = "Override swap size in GB (e.g., -Swap 8).")]
    [string]$Swap = "",

    [Parameter(HelpMessage = "WSL2 TCP-corruption workaround (microsoft/WSL#42049) proxy mode: 'loopback' runs a proxy on the Windows host and points WSL at it; 'unset' removes all proxy configuration. Omit entirely to leave existing proxy configuration untouched. A bare -Proxy is treated as 'loopback'.")]
    [switch]$Proxy,

    [Parameter(HelpMessage = "Explicit proxy mode value for -Proxy: 'loopback' or 'unset'. Optional; a bare -Proxy means 'loopback'.")]
    [string]$ProxyMode
)

<#
.SYNOPSIS
    One-time computer setup: configures Windows + WSL for development.

.DESCRIPTION
    Orchestrates the full workstation provisioning pipeline:
      1. Detects host resources and generates an optimized .wslconfig.
      2. Enables Hyper-V and IIS (idempotent).
      3. Runs run_files/*.ps1 sequentially (winget installs, PowerShell modules, WSL distro setup).

.EXAMPLE
    # Default: dry-run (no changes made)
    .\main_init.ps1

    # Apply all changes
    .\main_init.ps1 -Apply

    # Full run with custom memory settings
    .\main_init.ps1 -Memory 16 -Swap 8

    # Reset mode — unregister the distro and exit
    .\main_init.ps1 -Reset

.NOTES
    Must be run as Administrator.
    WSL must already be installed for most features to work.
    See https://aka.ms/wslstorepage if you have not installed it yet.
#>


$scriptPath_init_mainset = split-path -parent $MyInvocation.MyCommand.Definition

$is_dry_run = -not $Apply.IsPresent

# Show help if requested
if ($Help) {
    Get-Help $MyInvocation.MyCommand.Definition -Detailed
    exit 0
}

# Define defaults (mirrors general/defaults.json)
$general_defaults = @{
    main_distro = "Ubuntu"
}

# --- Ensure pwsh (PowerShell 7+) is available — install and re-launch if missing ---
function Test-PwshAvailable {
    return $null -ne (Get-Command pwsh -ErrorAction SilentlyContinue)
}

function Install-PwshAndRelaunch {
    if ($is_dry_run) {
        Write-Host "`n[POWERSHELL] pwsh not detected — would install via winget and re-launch under pwsh." -ForegroundColor Magenta
        Write-Host "[DRY RUN] Continuing with current shell (powershell.exe)." -ForegroundColor Gray
        return $false # can't re-launch in dry-run, just warn and continue
    }

    Write-Host "`n[POWERSHELL] PowerShell 7+ (pwsh) not found — installing via winget..." -ForegroundColor Yellow
    Write-Host "The rest of this setup requires pwsh. Waiting for installation to complete..." -ForegroundColor Gray

    $result = & winget install --id Microsoft.PowerShell --source winget --accept-source-agreements --accept-package-agreements 2>&1
    if ($LASTEXITCODE -ne 0 -and -not (Test-PwshAvailable)) {
        Write-Host "`n[POWERSHELL] Winget install failed and pwsh is still not available." -ForegroundColor Red
        Write-Host "Please install PowerShell 7+ manually: https://aka.ms/pwsh"
        Write-Host "Then re-run this script under pwsh (not powershell.exe)." -ForegroundColor Yellow
        exit 1
    }

    # Small delay to let winget finalize
    Start-Sleep -Seconds 2

    # Verify it's now available
    if (-not (Test-PwshAvailable)) {
        Write-Host "`n[POWERSHELL] pwsh still not detected after winget install." -ForegroundColor Red
        exit 1
    }

    Relaunch-UnderPwsh
}

# Single source of truth for the elevated pwsh re-launch (previously the
# argument-building was inlined three times and drift-prone).
function Relaunch-UnderPwsh {
    Write-Host "`n[POWERSHELL] Relaunching under pwsh..." -ForegroundColor Cyan
    $relaunchArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-Apply')
    if ($Memory) { $relaunchArgs += '-Memory', $Memory }
    if ($Processors) { $relaunchArgs += '-Processors', $Processors }
    if ($Swap) { $relaunchArgs += '-Swap', $Swap }
    if ($ProxyModeResolved) { $relaunchArgs += '-ProxyMode', $ProxyModeResolved }

    Start-Process pwsh -Verb RunAs -ArgumentList $relaunchArgs -Wait
    exit 0
}

# --- Skip all host-switching checks in dry-run mode — just run as-is ---
if ($is_dry_run) {
    Write-Host "[DRY RUN] Not running as Administrator — child scripts will show their intent summaries but skip actual actions." -ForegroundColor Magenta
} else {
    # Detect PowerShell version and ensure pwsh before proceeding with admin check
    $pwshAvailable = Test-PwshAvailable
    $isPwshHost = $PSVersionTable.PSVersion.Major -ge 7

    if ($isPwshHost) {
        Write-Host "[POWERSHELL] Running under pwsh v$($PSVersionTable.PSVersion.Major)." -ForegroundColor Green
    } elseif ($pwshAvailable) {
        # Running in PS 5.1 but pwsh is available — re-launch for consistency
        Write-Host "`n[POWERSHELL] Detected PowerShell 5.1 host — relaunching under pwsh..." -ForegroundColor Yellow
        Relaunch-UnderPwsh

        Write-Host "Please wait..." -ForegroundColor Gray
        Start-Sleep -Seconds 1
        exit 0
    } else {
        # No pwsh at all — install it first, then re-launch
        Write-Host "`n[POWERSHELL] PowerShell 7+ (pwsh) not found — installing via winget..." -ForegroundColor Yellow
        Write-Host "The rest of this setup requires pwsh. Waiting for installation to complete..." -ForegroundColor Gray

        $result = & winget install --id Microsoft.PowerShell --source winget --accept-source-agreements --accept-package-agreements 2>&1
        if ($LASTEXITCODE -ne 0 -and -not (Test-PwshAvailable)) {
            Write-Host "`n[POWERSHELL] Winget install failed and pwsh is still not available." -ForegroundColor Red
            Write-Host "Please install PowerShell 7+ manually: https://aka.ms/pwsh"
            exit 1
        }

        Start-Sleep -Seconds 2

        if (-not (Test-PwshAvailable)) {
            Write-Host "`n[POWERSHELL] pwsh still not detected after winget install." -ForegroundColor Red
            exit 1
        }

        Write-Host "`n[POWERSHELL] Relaunching under pwsh..." -ForegroundColor Cyan
        Relaunch-UnderPwsh

        exit 0
    }

    # --- One-time admin elevation check ---
    function Test-IsAdmin {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }

    if (-not (Test-IsAdmin)) {
        Write-Host "`n[ADMIN] This script requires Administrator privileges.`n" -ForegroundColor Yellow
        Write-Host "Re-launching as Administrator..." -ForegroundColor Cyan
        Start-Sleep -Seconds 2
        $arguments = "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$PSCommandPath`"", "-Apply"
        if ($ProxyModeResolved) { $arguments += "-ProxyMode", $ProxyModeResolved }
        Start-Process pwsh -Verb RunAs -ArgumentList $arguments
        exit
    } else {
        Write-Host "[ADMIN] Running as Administrator." -ForegroundColor Green
    }
}
# --- Host resource detection ---
function Get-HostResources {
    $ram_bytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
    $ram_gb = [math]::Round($ram_bytes / 1GB)
    $cores = (Get-CimInstance Win32_Processor).NumberOfLogicalProcessors

    return @{
        RamGb = $ram_gb
        Cores = $cores
        SuggestedMemoryGb = [math]::Round(($ram_gb * 0.75))
        SuggestedSwapGb = [math]::Round((($ram_gb * 0.75) * 0.25))
    }
}

# --- Auto-generate .wslconfig from host specs ---
function New-WslConfigFromHost {
    param(
        [string]$WslConfigPath,
        [int]$MemoryGb,
        [string]$Processors = "-1",
        [int]$SwapGb
    )

    $content = @"
# https://learn.microsoft.com/en-us/windows/wsl/wsl-config
# https://learn.microsoft.com/en-us/windows/wsl/networking
# Auto-generated by main_init.ps1 — override with %USERPROFILE%\.config\wsl\wsl.config.user.json

[wsl2]
memory=${MemoryGb}GB
swap=${SwapGb}GB
processors=$Processors
vmIdleTimeout=3600000
localhostForwarding=true
nestedVirtualization=true
guiApplications=true
networkingMode=mirrored
dnsTunneling=true
autoProxy=true
"@

    # Write UTF-8 without BOM (Out-File -Encoding utf8 adds a BOM on PS 5.1).
    [System.IO.File]::WriteAllText($WslConfigPath, $content, [System.Text.UTF8Encoding]::new($false))
    Write-Host "Generated .wslconfig at: $WslConfigPath"
}


Write-Host ("=" * 60)
Write-Host "Computer Config Setup — $(Get-Date)"
Write-Host ("=" * 60)

# --- Handle -Reset and -Clean flags (NEVER run in dry-run mode) ---
if ($Reset) {
    if ($is_dry_run) {
        Write-Host "`n[RESET MODE] Dry-run: would unregister distro '$($general_defaults.main_distro)'" -ForegroundColor Yellow
        exit 0
    }
    Write-Host "`n[RESET MODE] Unregistering distro..." -ForegroundColor Yellow
    wsl --unregister $general_defaults.main_distro 2>&1 | Out-Null
    Write-Host "Distro unregistered. Re-run to reinstall."
    exit 0
}

if ($Clean) {
    if ($is_dry_run) {
        Write-Host "`n[CLEAN MODE] Dry-run: would uninstall WSL and unregister all distros" -ForegroundColor Yellow
        $distros = wsl -l --quiet 2>$null
        foreach ($d in $distros) { if ($d) { Write-Host "  Would unregister: $d" -ForegroundColor Gray } }
        exit 0
    }
    Write-Host "`n[CLEAN MODE] Uninstalling WSL and all distros..." -ForegroundColor Yellow
    $distros = wsl -l --quiet 2>$null
    foreach ($d in $distros) {
        if ($d) { wsl --unregister $d 2>&1 | Out-Null }
    }
    Write-Host "WSL uninstalled. Clean install: wsl --install"
    exit 0
}

# proxy mode: only acts when -Proxy is explicitly provided. Omit the flag to
# leave any existing proxy configuration untouched. Accepts bare -Proxy
# (switch -> loopback), -Proxy loopback / -Proxy unset via -ProxyMode, or
# -Proxy:$true / -Proxy:$false forms.
$ProxyModeResolved = $null
if ($PSBoundParameters.ContainsKey('Proxy') -or $PSBoundParameters.ContainsKey('ProxyMode')) {
    $candidates = @()
    if ($PSBoundParameters.ContainsKey('ProxyMode') -and $ProxyMode) { $candidates += $ProxyMode }
    if ($PSBoundParameters.ContainsKey('Proxy')) {
        if ($Proxy -is [boolean]) { if ($Proxy) { $candidates += 'loopback' } }
        else { $candidates += [string]$Proxy }
    }
    foreach ($c in $candidates) {
        if ($c -is [string] -and $c -in @("loopback", "unset")) { $ProxyModeResolved = $c; break }
    }
    if (-not $ProxyModeResolved) { $ProxyModeResolved = "loopback" }
}
# NOTE: cannot reassign $Proxy here — it's a [switch]; the resolved mode lives
# in $ProxyModeResolved (used for the distro-side --mode argument below).

# --- WSL2 TCP-corruption workaround proxy (microsoft/WSL#42049) ---
# 'loopback': run mitmproxy on the Windows host and point WSL's
# apt/curl/docker at it — TLS then terminates on Windows' clean network
# stack instead of the corrupting WSL2 inbound-TCP path.
# 'unset': remove all proxy configuration (direct connections).
$proxyScript = Join-Path $scriptPath_init_mainset "general\wsl\scripts\wsl_proxy.ps1"
if (-not $ProxyModeResolved) {
    # No -Proxy/-ProxyMode passed: leave whatever proxy configuration exists as-is.
} elseif (-not (Test-Path $proxyScript)) {
    Write-Host "[PROXY] wsl_proxy.ps1 not found at $proxyScript — skipping" -ForegroundColor Yellow
} else {
    # NOTE: compare $ProxyModeResolved (string), not $Proxy (a [switch]).
    if ($ProxyModeResolved -eq "loopback") {
        & $proxyScript -Action start
    } else {
        & $proxyScript -Action stop
    }
}

# --- Detect host resources and generate .wslconfig ---
Write-Host "`n[DETECT] Host resources..." -ForegroundColor Cyan
$hostResources = Get-HostResources
Write-Host "  RAM: $($hostResources.RamGb)GB | Cores: $($hostResources.Cores)"
Write-Host "  Suggested: memory=$($hostResources.SuggestedMemoryGb)GB, swap=$($hostResources.SuggestedSwapGb)GB"

# Determine wslconfig path
$wslConfigPath = Join-Path $env:USERPROFILE ".wslconfig"
$templatePath = Join-Path (Join-Path $scriptPath_init_mainset "general\wsl\config") ".wslconfig"

if ((Test-Path $wslConfigPath) -and (-not $Memory) -and (-not $Processors) -and (-not $Swap)) {
    # Use existing if no CLI overrides and file exists (let 1_wsl.ps1 handle diff)
    Write-Host "Existing .wslconfig found — will be compared/updated by run_files/1_wsl.ps1"
} else {
    # Determine final values (CLI args take precedence, then auto-detect)
    $finalMemory = if ($Memory) { [int]$Memory } else { $hostResources.SuggestedMemoryGb }
    $finalSwap = if ($Swap) { [int]$Swap } else { $hostResources.SuggestedSwapGb }
    $finalProcessors = if ($Processors) { $Processors } else { "-1" }

    Write-Host "`n[GENERATE] Creating .wslconfig (memory=${finalMemory}GB, swap=${finalSwap}GB, processors=$finalProcessors)" -ForegroundColor Cyan
    if (-not $is_dry_run) {
        New-WslConfigFromHost -WslConfigPath $wslConfigPath -MemoryGb $finalMemory -Processors $finalProcessors -SwapGb $finalSwap
    } else {
        Write-Host "  [DRY RUN] Would create: $wslConfigPath" -ForegroundColor Magenta
    }

    # Apply user override if present (deferred — user manages overrides via wsl.config.user.json)
    # Merge-UserOverride is intentionally deferred — users can manually merge .config\wsl\wsl.config.user.json
}

# --- Run each run file sequentially; track failures but continue the chain ---
$run_files_dir = Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files"
$all_results = @{}
foreach ($file in (Get-ChildItem "$($run_files_dir)/*.ps1" -File | Sort-Object -Property Name)) {
    $name = $file.BaseName
    Write-Host "`n[$name] Running $($file.Name)" -ForegroundColor Cyan
    # Reset $LASTEXITCODE so a stale code from a previous child isn't
    # misattributed to this one.
    $global:LASTEXITCODE = 0
    $stepFailed = $false
    try {
        # Forward the mode to the child: without this, children always ran in
        # dry-run even when the orchestrator was given -Apply.
        if ($Apply.IsPresent) {
            & $file.FullName -Apply
        } else {
            & $file.FullName
        }
        $exitCode = $LASTEXITCODE
        if ($exitCode -eq 0) {
            Write-Host "[$name] Completed." -ForegroundColor Green
        } else {
            Write-Host "[$name] Non-zero exit code: $exitCode" -ForegroundColor Yellow
            $stepFailed = $true
        }
    } catch {
        Write-Host "[$name] FAILED — $_" -ForegroundColor Red
        $stepFailed = $true
    }
    $all_results[$name] = -not $stepFailed
}

# Final summary
$failed = @($all_results.GetEnumerator() | Where-Object { -not $_.Value }).Name
if ($failed.Count -gt 0) {
    Write-Host "`n[WARNING] $($failed.Count) step(s) failed:" -ForegroundColor Yellow
    foreach ($f in $failed) { Write-Host "  - $f" -ForegroundColor Red }
} else {
    Write-Host "`n[COMPLETE] All steps completed successfully." -ForegroundColor Green
}
