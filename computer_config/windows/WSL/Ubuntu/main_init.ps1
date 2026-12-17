param(
    [switch]$Apply,
    [switch]$Help,

    [Parameter(HelpMessage = "Auto-approve interactive prompts (cert trust, etc.) without asking.")]
    [switch]$Yes,

    [Parameter(HelpMessage = "Sudo password for the FIRST run only (before passwordless sudo is enabled). Prefer prompting; this is for fully unattended runs.")]
    [securestring]$SudoPassword,

    [Parameter(HelpMessage = "Include Zscaler (corporate TLS-inspecting proxy) CA harvesting in the cert setup.")]
    [switch]$Zscaler,

    [Parameter(HelpMessage = "kind cluster upgrade mode: 'clean' deletes the existing 'default' kind cluster and recreates it from the resolved config (destroys all pods/volumes/images inside it); 'persistent' (default) leaves a running cluster as-is and only creates it if missing.")]
    [ValidateSet("clean", "persistent")]
    [string]$UpgradeKind = "persistent",

    [Parameter(HelpMessage = "Run only the setup step(s) whose run_files script starts with this number (e.g. 0 runs 0_ssls.ps1). Omit to run all steps in order.")]
    [string]$Step,

    [Parameter(HelpMessage = "WSL2 TCP-corruption workaround (microsoft/WSL#42049) proxy mode: 'loopback' points WSL's apt/curl/docker at the Windows-host proxy; 'unset' removes proxy configuration. Omit entirely to leave existing proxy configuration untouched. A bare -Proxy is treated as 'loopback'.")]
    [switch]$Proxy,

    [Parameter(HelpMessage = "Explicit proxy mode value for -Proxy: 'loopback' or 'unset'. Optional; a bare -Proxy means 'loopback'.")]
    [string]$ProxyMode,

    [switch]$ListSteps
)

# --- Early step discovery / filtering (before any path resolution machinery) ---
# Resolve this script's directory minimally so -ListSteps and -Step work even
# when the rest of the script would fail (e.g. running from inside WSL where
# Join-Path on a Linux path throws).
$scriptPath_raw_early = Split-Path -Parent $MyInvocation.MyCommand.Definition
if ([string]::IsNullOrWhiteSpace($scriptPath_raw_early) -or $scriptPath_raw_early -eq '.') {
    $scriptPath_raw_early = (Get-Item .).FullName
}
$runFilesDirEarly = Join-Path $scriptPath_raw_early "run_files"

if ($ListSteps.IsPresent) {
    Write-Host "`nAvailable setup steps (run_files):" -ForegroundColor Cyan
    if (Test-Path $runFilesDirEarly) {
        Get-ChildItem "$runFilesDirEarly\*.ps1" -File | Sort-Object -Property Name | ForEach-Object {
            $stepNum = if ($_.BaseName -match '^(\d+)') { $Matches[1] } else { "?" }
            Write-Host ("  step {0,-2}  {1}" -f $stepNum, $_.Name)
        }
    } else {
        Write-Host "  (run_files directory not found at $runFilesDirEarly)" -ForegroundColor Yellow
    }
    Write-Host "`nUsage: .\main_init.ps1 -Apply -Step <n>   (runs only scripts whose name starts with <n>)" -ForegroundColor Gray
    exit 0
}

# Default is dry-run unless -Apply is specified.

if ($Help.IsPresent) {
    Write-Host @"
SYNOPSIS
    Setup and configure a WSL Ubuntu distro with development tooling.

DESCRIPTION
    This script registers (or confirms) the main WSL distro, populates
    temporary files, deploys /etc/wsl.conf, and runs idempotent init
    scripts.

PARAMETERS
    -Apply          Actually make changes instead of showing what would happen.
    -Yes            Auto-approve interactive prompts (cert trust confirmation).
                    Implies non-interactive operation.
    -Zscaler        Include Zscaler (corporate TLS-inspecting proxy) CA
                    harvesting in the cert setup. Without it, only public
                    endpoint CAs are harvested.
    -UpgradeKind    kind cluster upgrade mode (default: persistent).
                    'persistent' leaves an existing 'default' cluster as-is
                    and only creates it if missing.
                    'clean' deletes the existing 'default' cluster and
                    recreates it from the resolved config — this destroys
                    all pods, volumes, and images inside it.
    -Proxy          WSL2 TCP-corruption workaround (microsoft/WSL#42049).
                    'loopback' points WSL's apt/curl/docker at a proxy on
                    the Windows host so TLS terminates on Windows' clean
                    network stack. 'unset' removes proxy config. If the
                    flag is omitted, existing proxy config is left as-is.
    -Step           Run only the setup step(s) whose run_files script name
                    starts with this number (e.g. -Step 0 runs 0_ssls.ps1).
                    Omit to run all steps in order.
    -ListSteps      List all available setup steps and their scripts, then exit.
    -SudoPassword   SecureString sudo password for the FIRST run only, before
                    passwordless sudo is enabled. For fully unattended runs;
                    normally you just let sudo prompt once.
    -Help           Show this help message and exit.

EXAMPLES
    .\main_init.ps1                        # dry-run (default)
    .\main_init.ps1 -Apply                 # execute all changes
    .\main_init.ps1 -Apply -Yes             # unattended (auto-approve prompts)
    .\main_init.ps1 -Apply -Zscaler         # include Zscaler CA trust
    .\main_init.ps1 -Apply -Yes -SudoPassword (ConvertTo-SecureString 'pw' -AsPlainText -Force)
    .\main_init.ps1 -Help                  # show this help

DRY-RUN / APPLY
    Without -Apply the script prints "[DRY RUN] Would: ..." for every
    actionable command without modifying anything.  Pass -Apply to apply
    the changes.  Add -Yes for 100% unattended runs (no prompts at all).
"@
    exit 0
}

# Resolve the script's directory to an absolute path (prevents Split-Path from
# collapsing '.' to '' when called via relative paths, which breaks walk-up logic).
$scriptPath_raw = Split-Path -Parent $MyInvocation.MyCommand.Definition
if ([string]::IsNullOrWhiteSpace($scriptPath_raw) -or $scriptPath_raw -eq '.') {
    # Get-Item on '.' gives a full FileSystem provider path without UNC prefixes
    $scriptPath_raw = (Get-Item .).FullName
}

# If running inside WSL, PowerShell resolves paths to \\wsl.localhost\... 
# UNC prefixes that can't be executed directly by the engine. Normalize to C:\.
if ($IsLinux) {
    $scriptPath_init_mainset = $(wslpath -w "$scriptPath_raw" 2>$null)
} else {
    if ([string]::IsNullOrWhiteSpace($scriptPath_raw) -or $scriptPath_raw -eq '.') {
        # Get-Item on '.' gives a full FileSystem provider path without UNC prefixes
        $scriptPath_init_mainset = (Get-Item .).FullName
    } else {
        # Try to normalize: if Split-Path produced something that contains '..' or is relative,
        # convert it via Get-Item; otherwise use as-is.
        $scriptPath_init_mainset = $scriptPath_raw
        # Handle relative path expansion for consistency
        try {
          $normalized = (Get-Item $scriptPath_init_mainset).FullName
          if ($normalized) { $scriptPath_init_mainset = $normalized }
        } catch {
          # If Get-Item fails (e.g., UNC path not fully resolved), keep original
        }
    }
}

# Default is dry-run unless -Apply is specified.
if ($Apply.IsPresent) {
    Write-Host "[APPLY] Changes will be written." -ForegroundColor Yellow
} else {
    Write-Host "[DRY RUN] No changes will be written." -ForegroundColor Magenta
}

. "$(Join-Path -Path $scriptPath_init_mainset -ChildPath "general\defaults.ps1")"
# Source shared INI parser helper (DRY — replaces duplicate inline parsers)
. "$(Join-Path -Path $scriptPath_init_mainset -ChildPath "..\..\general\wsl\helpers\ini-parser.ps1")"

# --- Distro registration check (idempotent) ---
function Get-RegisteredDistros {
  return wsl --list --quiet 2>$null | ForEach-Object { $_.Trim() } | Where-Object { $_ }
}

$distroName = $general_defaults.main_distro
if (-not $distroName) {
  Write-Error "main_distro not set in defaults.json"
  exit 1
}

$registeredDistro = (Get-RegisteredDistros | Where-Object { $_ -ieq $distroName }) | Select-Object -First 1

if (-not $registeredDistro) {
  Write-Host "Installing '$distroName'..."
  Start-Process "wsl.exe" -ArgumentList "--install", "-d", $distroName -Wait
  Write-Host "Waiting for distro to initialize..."
  $retry = 0
  while ($retry -lt 30) {
    $registeredDistro = (Get-RegisteredDistros | Where-Object { $_ -ieq $distroName }) | Select-Object -First 1
    if ($registeredDistro) { break }
    Start-Sleep -m 500
    $retry++
  }
  if (-not $registeredDistro) {
    Write-Error "Distro '$distroName' failed to register."
    exit 1
  }
  Write-Host "$distroName installed and registered."

  # On Windows 11 (WSL build 22621+), default user is set interactively.
  $currentUser = wsl -d $distroName -e whoami 2>$null
  if ($currentUser -eq "root") {
    Write-Host "$($distroName): waiting for default user to be set..."
    $waitRetry = 0
    while ($waitRetry -lt 60) {
      $checkUser = wsl -d $distroName -e whoami 2>$null
      if ($checkUser -ne "root" -and $checkUser) { break }
      Start-Sleep -m 1000
      $waitRetry++
    }
    # Final check — if still root, prompt user to configure manually
    $currentUser = wsl -d $distroName -e whoami 2>$null
    if ($currentUser -eq "root") {
      Write-Host "$($distroName): default user not yet configured. Open WSL once to set it up:"
      Write-Host "  wsl -d $distroName"
      exit 0
    }
  }
} else {
  Write-Host ("'$distroName' is already registered as the default distro.")
}

# Ensure $currentUser is resolved regardless of whether the distro needed
# registration above — the kind resource-defaults block later builds paths
# from /home/$currentUser, and an empty value produces "/home//...".
if (-not $currentUser) {
    $currentUser = wsl -d $distroName -e whoami 2>$null
}
if (-not $currentUser) { $currentUser = "root" }

# Set as default if not already (use modern syntax)
wsl --set-default $distroName

Wait-Distro-Start -Distro $distroName
$TEMP_DIR_WAS_CREATED = $false
try {
    Ensure-TempDirectory-Populated `
      -Distro $distroName `
      -rootPath $general_defaults.root_path `
      -wslSharePath $general_defaults.wsl_share_path `
      -tmpDirectoryPath $general_defaults.tmp_directory `
      -scriptPathInitMainset $scriptPath_init_mainset
    $TEMP_DIR_WAS_CREATED = $true
} catch {
    Write-Warning "Failed to populate temp directory: $_"
    # Temp population is required for the rest of the pipeline (base_init.sh,
    # run_files copy from this directory). Fail in both modes — continuing
    # without it guarantees cascading failures downstream.
    throw
}

# Get user info from the main distro
$local_user = $(wsl -d $distroName -e whoami)

# --- Optional: prime passwordless sudo for the FIRST run using -SudoPassword ---
# Only needed for fully unattended runs; normally the first sudo prompt is
# interactive and then disable_sudo_pass.sh (run inside base_init.sh) makes
# subsequent sudo calls passwordless. The password is passed via stdin (never
# on the command line / process list) and wiped from memory afterwards.
if ($Apply.IsPresent -and $null -ne $SudoPassword) {
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SudoPassword))
    try {
        # sudo -S reads the password from stdin; -p '' suppresses the prompt text.
        ($plain + "`n") | wsl -d $distroName bash -c "sudo -S -p '' true" 2>$null
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "-SudoPassword was rejected by sudo — falling back to interactive prompts."
        } else {
            Write-Host "[SUDO] Passwordless sudo primed for this run." -ForegroundColor Green
        }
    } finally {
        $plain = $null
        [GC]::Collect()
    }
}

# Run base init script (idempotent — each step inside checks for existing state)
# Always run it in both dry-run and apply mode so scripts can validate setup logic.
$dryRunArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
# Propagate unattended mode to the bash layer (cert-trust prompt auto-approves).
# NOTE: env vars set here do NOT cross the wsl.exe boundary — instead the
# mode is baked into the deployed script copies by 0_ssls.ps1 (which runs
# first) via TRUST_CERTS_AUTO. This line is kept as a harmless no-op marker.
if ($Yes.IsPresent) { $env:TRUST_CERTS_AUTO = "yes" } else { $env:TRUST_CERTS_AUTO = "auto" }
wsl -d $distroName bash "$($general_defaults.tmp_directory)/base_init.sh" "$dryRunArg" "$($general_defaults.tmp_directory)"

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
# Runs AFTER base_init.sh (which needs the proxy for its own apt/downloads
# when already configured from a previous run) and BEFORE the numbered steps
# (1_init.sh docker/kind/cilium pulls all benefit). Idempotent: configures
# apt/docker/shell env once, then verifies reachability every run.
$proxyScript = Join-Path $scriptPath_init_mainset "..\..\general\wsl\scripts\setup_wsl_proxy.sh"
if (-not $ProxyModeResolved) {
    # No -Proxy/-ProxyMode passed: leave whatever proxy configuration exists as-is.
} elseif (-not (Test-Path $proxyScript)) {
    Write-Host "[PROXY] setup_wsl_proxy.sh not found at $proxyScript — skipping" -ForegroundColor Yellow
} else {
    if ($ProxyModeResolved -eq "loopback") {
        $windowsProxyManager = Join-Path $scriptPath_init_mainset "..\..\general\wsl\scripts\wsl_proxy.ps1"
        if (Test-Path $windowsProxyManager) {
            & pwsh.exe -NoProfile -ExecutionPolicy Bypass -File $windowsProxyManager -Action start
        } else {
            Write-Warning "Windows proxy manager not found at $windowsProxyManager"
        }
    }

    # Ensure-TempDirectory-Populated already deployed this script into the
    # distro. Using that stable /tmp path avoids UNC/wslpath/drive-mount
    # conversions, which produced paths such as C:Usersrtshadow/WSL/Ubuntu.
    $proxyScriptWsl = "$($general_defaults.tmp_directory)/setup_wsl_proxy.sh"
    wsl -d $distroName bash "$proxyScriptWsl" "$dryRunArg" "--mode=$ProxyModeResolved"
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "wsl proxy setup reported failure (mode=$ProxyModeResolved) — continuing; downloads may be flaky"
    }
}

# --- Deploy /etc/wsl.conf (idempotent with key-level merge using shared helper) ---
$wslConfPath = "/etc/wsl.conf"

# Resolve template path relative to the Windows root dir.
# [System.IO.Path]::GetFullPath() cannot normalize ".." across WSL/Windows UNC boundaries,
# and Split-Path -Parent on a WSL root collapses unexpectedly.  Go up two explicit levels.
$parent1 = Split-Path $scriptPath_init_mainset -Parent   # .../WSL
$parent2 = Split-Path $parent1 -Parent                    # .../windows (or UNC root)

# If parent2 is still a WSL root (e.g. \\wsl.localhost\ubuntu\home\rtshadow\projects\git\tikicoder\samples\samples\computer_config),
# walk up one more level until we find the "windows" folder that contains "general".
$windowsRoot = $parent2
if (-not (Test-Path (Join-Path $windowsRoot "general"))) {
    $windowsRoot = Split-Path $windowsRoot -Parent
}
$templatePath = Join-Path $windowsRoot "general\wsl\config\wsl.conf"

# Check if wsl.conf exists in the distro and read it using shared helper
$tempWslConfPath = Join-Path $env:TEMP "wsl_conf_current"
$currentWslConfContent = $(wsl -d $distroName -e cat "$wslConfPath" 2>$null)
if ($currentWslConfContent) {
  # Write distro wsl.conf to temp file, then parse with shared helper
  $currentWslConfContent | Out-File -FilePath $tempWslConfPath -Encoding utf8 -Force
  $parsedCurrent = Parse-IniFile -FilePath $tempWslConfPath -AllowMissing $true
  Remove-Item -Path $tempWslConfPath -Force -ErrorAction SilentlyContinue
} else {
  # No existing wsl.conf — treat as fresh install
  $parsedCurrent = @{}
}

# Merge template with current state using shared helper
$mergedContent = Merge-IniFile `
  -TemplatePath $templatePath `
  -TemplateData (Parse-IniFile -FilePath $templatePath) `
  -CurrentData $parsedCurrent `
  -SectionsToMerge @('boot', 'automount') `
  -IsWslConf:$true

if (-not $mergedContent) {
  Write-Host "  ⏭ wsl.conf merge skipped (user opted out)" -ForegroundColor Yellow
} else {
  if (-not $Apply.IsPresent) {
    Write-Host "[DRY RUN] Would write merged /etc/wsl.conf" -ForegroundColor Magenta
  } else {
    # Write via sudo tee: the pipe target runs as the default user, and a
    # plain `cat > /etc/wsl.conf` fails with "Permission denied" when the
    # user is not root and sudo password is required (first run).
    $mergedContent | wsl -d $distroName bash -c "sudo tee /etc/wsl.conf > /dev/null"
    if ($LASTEXITCODE -ne 0) {
      Write-Error "  ✗ Failed to write /etc/wsl.conf (exit $LASTEXITCODE)"
    } else {
      Write-Host "  ✅ /etc/wsl.conf updated successfully." -ForegroundColor Green
    }
  }
}

# --- kind resource defaults (Windows host detection, passed to the bash layer) ---
# Mirrors the .wslconfig memory/swap/processor detection: the host computes
# CPU/RAM to reserve for the local kind cluster and writes
# ~/.local/config/kind-config.env inside the distro. The bash layer
# (run_files/1_init.sh) bakes these values into the kind cluster config at
# create time. Override per-machine via the wsl_auto.kind block in
# windows/general/defaults.json (values: "auto_*" or explicit numbers).
if ($Apply.IsPresent) {
    $kindEnvPath = "/home/$currentUser/.local/config/kind-config.env"
    $kindCfgPath = "/home/$currentUser/.local/config/kind-config-user.yaml"
    $totalMemGb = [math]::Ceiling((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB)
    $cpuCores = (Get-CimInstance Win32_Processor | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum

    $kindMemSpec = "$($general_defaults.wsl_auto.kind.memory_gb)"
    if ($kindMemSpec -eq "auto_75_percent") {
        $kindMemGb = [math]::Max(2, [math]::Floor($totalMemGb * 75 / 100))
    } elseif ($kindMemSpec -match '^\d+$') { $kindMemGb = [int]$kindMemSpec } else { $kindMemGb = 8 }
    $kindCpuSpec = "$($general_defaults.wsl_auto.kind.cpu_cores)"
    if ($kindCpuSpec -eq "auto_all_but_one") {
        $kindCpuCores = [math]::Max(1, $cpuCores - 1)
    } elseif ($kindCpuSpec -match '^\d+$') { $kindCpuCores = [int]$kindCpuSpec } else { $kindCpuCores = 2 }

    Write-Host "[kind] Host detection: RAM=${totalMemGb}GB, logical CPUs=$cpuCores -> cluster reservation: memory=${kindMemGb}GB, cpu=$kindCpuCores cores"

    if (-not (Test-Path $kindCfgPath)) {
        $templateKind = Join-Path $windowsRoot "general\wsl\config\kind-config-user.yaml.template"
        if (Test-Path $templateKind) {
            wsl -d $distroName bash -c "mkdir -p '$(Split-Path $kindCfgPath -Parent)'"
            Get-Content $templateKind | wsl -d $distroName bash -c "cat > '$kindCfgPath'"
            Write-Host "  ✅ Seeded user kind override at $kindCfgPath (edit it, then re-create the cluster to apply)" -ForegroundColor Green
        } else {
            Write-Host "  ⚠ kind user-override template not found at $templateKind — skipped" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  ⏭ User kind override already exists at $kindCfgPath — leaving untouched" -ForegroundColor Yellow
    }

    $kindEnvContent = "# Auto-generated by main_init.ps1 - edit via wsl_auto.kind in windows/general/defaults.json`nKIND_MEMORY_GB=$kindMemGb`nKIND_CPU_CORES=$kindCpuCores`n"
    $kindEnvContent | wsl -d $distroName bash -c "cat > '$kindEnvPath'"
    # The wsl.exe pipe may convert LF to CRLF on Windows; strip CRs so sourcing works
    wsl -d $distroName bash -c "sed -i 's/\r$//' '$kindEnvPath'"
    Write-Host "  ✅ Wrote $kindEnvPath" -ForegroundColor Green
} else {
    Write-Host "[DRY RUN] Would detect host resources and write $kindEnvPath + seed $kindCfgPath" -ForegroundColor Magenta
}

if (-not $Apply.IsPresent) {
  Write-Host "[DRY RUN] Would terminate and restart distro $distroName" -ForegroundColor Magenta
} else {
  wsl --terminate $distroName
  Wait-Distro-Start -Distro $distroName
}

if ($Apply.IsPresent) {
  Ensure-TempDirectory-Populated `
    -Distro $distroName `
    -rootPath $general_defaults.root_path `
    -wslSharePath $general_defaults.wsl_share_path `
    -tmpDirectoryPath $general_defaults.tmp_directory `
    -scriptPathInitMainset $scriptPath_init_mainset
}

# Run distro-specific setup scripts in order (each child script receives -Apply when changes are requested)
#
# Launching a new pwsh with `& '<UNC path>'` fails under WSL because the new process
# cannot bind `\\wsl.localhost\...` paths via the call operator ("not recognized as a
# name of a cmdlet..."). Invoke-Expression sidesteps the binding issue and runs the
# script in-process; we check $LASTEXITCODE and fail the whole run hard on any error
# so a broken step no longer hides behind the "Base Setup Complete" banner.
$all_step_files = Get-ChildItem "$scriptPath_init_mainset\run_files\*.ps1" -File | Sort-Object -Property Name

if ($Step) {
    # Filter to scripts whose BaseName starts with the requested step number.
    $files_copy = $all_step_files | Where-Object { $_.BaseName -like "$Step*" }
    if (-not $files_copy) {
        Write-Host "No run_files script matches step '$Step'." -ForegroundColor Red
        Write-Host "`nAvailable setup steps (run_files):" -ForegroundColor Cyan
        foreach ($f in $all_step_files) {
            $stepNum = if ($f.BaseName -match '^(\d+)') { $Matches[1] } else { "?" }
            Write-Host ("  step {0,-2}  {1}" -f $stepNum, $f.Name)
        }
        Write-Host "`nNo changes were made. Re-run with a valid -Step value." -ForegroundColor Gray
        exit 0
    }
    Write-Host "Step filter '$Step' selected: $(($files_copy | ForEach-Object { $_.Name }) -join ', ')" -ForegroundColor Cyan
} else {
    $files_copy = $all_step_files
}

$runFailed = $false
foreach ($file in $files_copy){
  Write-Host "Running $($file.Name)"
  # Run in-process so UNC paths stay bound to this session. The old approach
  # spawned a child pwsh with `& '<UNC path>'` which fails under WSL
  # ("not recognized as a name of a cmdlet...").
  # Reset $LASTEXITCODE before each child so a stale code from a previous wsl
  # call cannot be misattributed to this child.
  $global:LASTEXITCODE = 0
  try {
    if ($Apply.IsPresent) {
      if ($Zscaler -and $file.BaseName -eq '0_ssls') {
        & $file.FullName -Apply -Zscaler
      } elseif ($file.BaseName -eq '1_init') {
        & $file.FullName -Apply -UpgradeKind $UpgradeKind
      } else {
        & $file.FullName -Apply
      }
    } else {
      & $file.FullName
    }
    $childExit = $LASTEXITCODE
  } catch {
    $childExit = 1
    Write-Error "  ✗ $($file.Name) threw: $_"
  }
  if ($childExit -ne 0) {
    $runFailed = $true
    Write-Error "  ✗ $($file.Name) exited with code $childExit"
  }
}

if ($runFailed) {
  Write-Host "Base Setup FAILED — at least one run_files script did not succeed." -ForegroundColor Red
  exit 1
}

# Clean up temp files in WSL (only if they were created and we're not in dry-run)
if ($TEMP_DIR_WAS_CREATED -eq $true -and $Apply.IsPresent) {
    Write-Host "`n[Tidy] Removing temporary directory from distro: $($general_defaults.tmp_directory)" -ForegroundColor Gray
    wsl -d $distroName rm -rf "$($general_defaults.tmp_directory)"
}

Write-Host "Base Setup Complete. Go forth!!!"
