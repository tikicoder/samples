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

    [Parameter(HelpMessage = "Run only the step(s) with this number prefix (e.g. -Step 1 runs all 1_* files); or 'main' for just this script's setup. File names also accepted as partial matches. Runs all steps when omitted.")]
    [string]$Step = "",

    [Parameter(HelpMessage = "List available steps and exit.")]
    [switch]$ListStep,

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

# Show help if requested — a written summary is clearer than Get-Help's syntax dump
if ($Help) {
    Write-Host @"

Computer Config — Windows workstation provisioning
===================================================

USAGE
  .\main_init.ps1 [switches]
  pwsh -NoProfile -ExecutionPolicy Bypass -Command "& '<path>\main_init.ps1' [switches]"

RUN MODE
  (default)           Dry run — shows intent summaries, makes no changes.
  -Apply              Actually perform the actions.

STEP SELECTION
  -Step <n|name>      Run only the selected step(s):
                        -Step 1        Runs every file with prefix '1_' (1_wsl).
                        -Step winget   Partial name match (2_winget).
                        -Step main     Only this script's own setup (proxy, .wslconfig).
                      Multiple files sharing a number prefix all run together.
                      Unknown step -> prints the step list and exits.
  -ListStep           List all available steps and exit.

SWITCHES
  -Apply              Apply changes (otherwise dry run).
  -Help               Show this help.
  -Reset              Unregister the WSL distro and exit.
  -Clean              Uninstall WSL and unregister all distros.
  -Proxy              Configure the WSL TCP-corruption workaround proxy.

OVERRIDES
  -Memory <GB>        WSL memory override (e.g. 16).
  -Processors <n>     WSL processor count override (e.g. 8).
  -Swap <GB>          WSL swap size override (e.g. 8).
  -ProxyMode <mode>   Proxy mode for -Proxy (e.g. loopback).

STEPS
  main     main_init.ps1 (wslconfig, proxy, Hyper-V/IIS setup)
$(Get-ChildItem (Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files/*.ps1") -File -ErrorAction SilentlyContinue | Sort-Object -Property Name | ForEach-Object { "  {0,-22} {1}" -f $_.BaseName, $_.Name })

EXAMPLES
  .\main_init.ps1 -ListStep                      # see what steps exist
  .\main_init.ps1                                 # dry run everything
  .\main_init.ps1 -Step 2 -Apply                  # apply only the 2_* step(s)
  .\main_init.ps1 -Apply                          # apply everything

"@
    exit 0
}

# --- Step registry: run_files/*.ps1 base names + the 'main' pseudo-step ---
function Get-SetupSteps {
    $dir = Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files"
    @('main') + @(Get-ChildItem "$($dir)/*.ps1" -File -ErrorAction SilentlyContinue | Sort-Object -Property Name | ForEach-Object { $_.BaseName })
}

# Show available steps and exit
if ($ListStep) {
    Write-Host "Available steps:" -ForegroundColor Cyan
    Write-Host "  main               - main_init.ps1 (wslconfig, proxy, Hyper-V/IIS setup)" -ForegroundColor Gray
    foreach ($f in (Get-ChildItem (Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files/*.ps1") -File -ErrorAction SilentlyContinue | Sort-Object -Property Name)) {
        Write-Host ("  {0,-20}- {1}" -f $f.BaseName, $f.Name) -ForegroundColor Gray
    }
    Write-Host "`nUsage: .\main_init.ps1 -Step <name> [-Apply]   (partial names match, e.g. -Step winget)" -ForegroundColor Yellow
    exit 0
}

# Resolve -Step: numeric prefix first (e.g. '1' matches all 1_* files, so every
# file tied to step 1 runs), then 'main', then name partial match; fall back to listing
$steps = Get-SetupSteps
$selectedSteps = $null
if ($Step) {
    if ($Step -match '^\d+$') {
        $selectedSteps = @($steps | Where-Object { $_ -imatch "^$Step`b" -or $_ -imatch "^$($Step)_" })
    }
    if (-not $selectedSteps -or $selectedSteps.Count -eq 0) {
        $selectedSteps = @($steps | Where-Object { $_ -ieq $Step })
    }
    if (-not $selectedSteps -or $selectedSteps.Count -eq 0) {
        $selectedSteps = @($steps | Where-Object { $_ -ilike "*$Step*" })
    }
    if (-not $selectedSteps -or $selectedSteps.Count -eq 0) {
        Write-Host "[STEP] No step matching '$Step' found." -ForegroundColor Red
        Write-Host ""
        Write-Host "Available steps:" -ForegroundColor Cyan
        Write-Host "  main               - main_init.ps1 (wslconfig, proxy, Hyper-V/IIS setup)" -ForegroundColor Gray
        foreach ($f in (Get-ChildItem (Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files/*.ps1") -File -ErrorAction SilentlyContinue | Sort-Object -Property Name)) {
            Write-Host ("  {0,-20}- {1}" -f $f.BaseName, $f.Name) -ForegroundColor Gray
        }
        exit 1
    }
    Write-Host "[STEP] Running selected step(s): $($selectedSteps -join ', ')" -ForegroundColor Cyan
}

# --- Windows-side kubectl <-> kind + docker bridge ---
# With mirrored networking (.wslconfig) the distro's 127.0.0.1 loopback is
# shared with Windows, so:
#   * kubectl: the kind kubeconfig exported by the distro
#     (~/.kube/config-kind-default, refreshed by WSL/Ubuntu/run_files/1_init.sh
#     with its API server on 127.0.0.1:<port>) works as-is on Windows. We
#     persist it as KUBECONFIG for the current user so plain `kubectl` reaches
#     the kind cluster from PowerShell.
#   * docker: the Docker CLI installed on Windows talks to the distro's docker
#     daemon via the npipe proxy that `wsl` sets up, using a context with
#     127.0.0.1:2375 (systemd drop-in written by WSL/Ubuntu/run_files/1_init.sh;
#     wslproxy/npipe is not available for standalone dockerd).
function Sync-WindowsKindBridge {
    $distro = $general_defaults.main_distro
    # NOTE: wsl.exe emits UTF-16 output that PowerShell garbles into 'U b u n t u',
    # so probe the distro directly with a command instead of parsing `wsl -l`.
    wsl -d $distro -- echo bridge-probe 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[bridge] WSL distro '$distro' not registered — skipping kind/docker bridge" -ForegroundColor DarkGray
        return
    }

    # Locate the distro's kind kubeconfig (exported by 1_init.sh for the Windows bridge)
    $distroUser = (wsl -d $distro -- whoami 2>$null)
    if (-not $distroUser) { $distroUser = $env:USERNAME }
    $distroUser = "$distroUser".Trim()
    $kubeKind = "/home/$distroUser/.kube/config-kind-default"

    $kubeConfigWindows = Join-Path $env:USERPROFILE '.kube\config'
    wsl -d $distro -- test -f $kubeKind 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        if ($is_dry_run) {
            Write-Host "[bridge] [DRY RUN] Would sync $kubeKind -> $kubeConfigWindows and set user KUBECONFIG" -ForegroundColor Magenta
        } else {
            $kubeDir = Split-Path $kubeConfigWindows -Parent
            if (-not (Test-Path $kubeDir)) { New-Item -ItemType Directory -Force -Path $kubeDir | Out-Null }
            $remoteHash = (wsl -d $distro -- md5sum $kubeKind 2>$null) -split '\s+' | Select-Object -First 1
            $localHash = $null
            if (Test-Path $kubeConfigWindows) {
                $localHash = (Get-FileHash -Path $kubeConfigWindows -Algorithm MD5).Hash.ToLower()
            }
            if ($remoteHash -and $remoteHash -eq $localHash) {
                Write-Host "[bridge] kubectl kubeconfig already up to date — skipping copy" -ForegroundColor DarkGray
            } else {
                wsl -d $distro -- cat $kubeKind | Set-Content -Path $kubeConfigWindows -Encoding ascii
                Write-Host "[bridge] kubectl kubeconfig synced from $distro ($kubeKind -> $kubeConfigWindows)" -ForegroundColor Green
            }
            [System.Environment]::SetEnvironmentVariable('KUBECONFIG', $kubeConfigWindows, 'User')
            $env:KUBECONFIG = $kubeConfigWindows
        }
    } else {
        Write-Host "[bridge] No kind kubeconfig in $distro ($kubeKind missing) — run the WSL init first; skipping kubectl bridge" -ForegroundColor Yellow
    }

    # Docker CLI: point the host docker CLI at the distro daemon over TCP.
    # There is no public npipe bridge for standalone dockerd (wslproxy ships
    # only inside Docker Desktop), so the distro exposes dockerd on
    # 127.0.0.1:2375 (systemd drop-in written by WSL/Ubuntu/run_files/1_init.sh)
    # and mirrored networking makes that reachable from Windows as localhost.
    # Contexts are updated in place (idempotent): old npipe endpoints from a
    # previous approach are rewritten to the TCP endpoint.
    $dockerCmd = (Get-Command -ErrorAction SilentlyContinue -Name docker)
    if (-not $dockerCmd) {
        if ($is_dry_run) {
            Write-Host "[bridge] [DRY RUN] Would create docker context '$distro' (tcp://localhost:2375) once docker CLI is installed" -ForegroundColor Magenta
        } else {
            Write-Warning "[bridge] docker CLI not found on PATH — re-run after installing Docker.DockerCLI to set up the docker context"
        }
        return
    }
    $tcpEndpoint = 'tcp://localhost:2375'
    # Heal any context still pointing at a dead npipe (e.g. created by the
    # old bridge or the Docker Desktop default context) — inspect without
    # --format so a nonexistent context errors cleanly instead of throwing.
    foreach ($ctx in (& $dockerCmd.Source context inspect 2>$null | ConvertFrom-Json -ErrorAction SilentlyContinue)) {
        $ctxEndpoint = "$($ctx.DockerHost.Host)"
        if ($ctxEndpoint -match 'npipe') {
            Write-Host "[bridge] context '$($ctx.Name)' points at dead npipe endpoint '$ctxEndpoint' — repointing to $tcpEndpoint" -ForegroundColor Yellow
            # This docker CLI has no in-place endpoint edit (no --from-context),
            # so update the context file directly, then heal the registry
            # default (npipe) if it exists as a separate context.
            $ctxFile = Join-Path $env:USERPROFILE ".docker\contexts\meta\$($ctx.Name)\meta.json"
            if (Test-Path $ctxFile) {
                $meta = Get-Content $ctxFile -Raw | ConvertFrom-Json
                $meta.Hosts.Default = [pscustomobject]@{ Host = $tcpEndpoint }
                $meta | ConvertTo-Json -Depth 10 | Set-Content $ctxFile -Encoding ascii
                Write-Host "[bridge] updated $($ctxFile) -> $tcpEndpoint" -ForegroundColor Green
            } else {
                & $dockerCmd.Source context rm -f $ctx.Name 2>$null | Out-Null
                & $dockerCmd.Source context create $ctx.Name --docker host=$tcpEndpoint | Out-Null
            }
        }
    }
    $contexts = (& $dockerCmd.Source context ls --format '{{.Name}}' 2>$null) -join ' '
    if ($contexts -notmatch [regex]::Escape($distro)) {
        if ($is_dry_run) {
            Write-Host "[bridge] [DRY RUN] Would run: docker context create $distro --docker host=$tcpEndpoint + docker context use $distro" -ForegroundColor Magenta
        } else {
            & $dockerCmd.Source context create $distro --docker host=$tcpEndpoint | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Warning "[bridge] docker context create '$distro' failed (exit $LASTEXITCODE)"
                return
            }
            Write-Host "[bridge] created docker context '$distro' -> $tcpEndpoint (WSL docker daemon)" -ForegroundColor Green
        }
    } else {
        # Ensure an existing context uses the TCP endpoint (may predate this fix)
        $ctxHost = (& $dockerCmd.Source context inspect $distro --format '{{.Host.Host}}' 2>$null)
        if ("$ctxHost".Trim() -ine $tcpEndpoint) {
            if (-not $is_dry_run) {
                & $dockerCmd.Source context create $distro --docker host=$tcpEndpoint --from-context $distro 2>$null | Out-Null
                if ($LASTEXITCODE -ne 0) {
                    & $dockerCmd.Source context rm -f $distro 2>$null | Out-Null
                    & $dockerCmd.Source context create $distro --docker host=$tcpEndpoint | Out-Null
                }
                Write-Host "[bridge] docker context '$distro' endpoint updated -> $tcpEndpoint" -ForegroundColor Green
            } else {
                Write-Host "[bridge] [DRY RUN] Would update docker context '$distro' endpoint to $tcpEndpoint" -ForegroundColor Magenta
            }
        } else {
            Write-Host "[bridge] docker context '$distro' already points at $tcpEndpoint — skipping create" -ForegroundColor DarkGray
        }
    }
    if ($is_dry_run) {
        Write-Host "[bridge] [DRY RUN] Would run: docker context use $distro" -ForegroundColor Magenta
        return
    }
    $current = (& $dockerCmd.Source context inspect --format '{{.Name}}' 2>$null)
    if ("$current".Trim() -ine $distro) {
        & $dockerCmd.Source context use $distro | Out-Null
        Write-Host "[bridge] docker CLI now uses context '$distro' -> $distro's docker daemon" -ForegroundColor Green
    } else {
        Write-Host "[bridge] docker CLI already using context '$distro'" -ForegroundColor DarkGray
    }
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
    # Preserve -Step/-ListStep across the relaunch (previously dropped, so the
    # elevated child silently ran ALL steps).
    if ($Step) { $relaunchArgs += '-Step', $Step }
    if ($ListStep) { $relaunchArgs += '-ListStep' }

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
        # Preserve -Step/-ListStep across elevation (previously dropped).
        if ($Step) { $arguments += "-Step", $Step }
        if ($ListStep) { $arguments += "-ListStep" }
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

# When -Step selects specific run_files steps (and not 'main'), skip this
# script's own setup (proxy, .wslconfig, wslconfig generation) below.
$skip_main_setup = ($selectedSteps -and ($selectedSteps -notcontains 'main'))

# --- WSL2 TCP-corruption workaround proxy (microsoft/WSL#42049) ---
# 'loopback': run mitmproxy on the Windows host and point WSL's
# apt/curl/docker at it — TLS then terminates on Windows' clean network
# stack instead of the corrupting WSL2 inbound-TCP path.
# 'unset': remove all proxy configuration (direct connections).
if (-not $skip_main_setup) {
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
} # end if (-not $skip_main_setup)

# --- Run each run file sequentially; track failures but continue the chain ---
$run_files_dir = Join-Path -Path $scriptPath_init_mainset -ChildPath "run_files"
$all_results = @{}
foreach ($file in (Get-ChildItem "$($run_files_dir)/*.ps1" -File | Sort-Object -Property Name)) {
    $name = $file.BaseName
    # When -Step is given, only run the selected step(s) — silently skip the rest,
    # since the caller was explicit about what they wanted
    if ($selectedSteps -and ($selectedSteps -notcontains $name)) {
        continue
    }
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

# --- Windows-side bridge: kubectl -> kind cluster + docker CLI -> distro daemon ---
Sync-WindowsKindBridge
