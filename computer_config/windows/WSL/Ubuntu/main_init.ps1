$scriptPath_init_mainset = split-path -parent $MyInvocation.MyCommand.Definition

# Dry-run support: set env var SCRIPT_DRY_RUN=true to skip writes
if ($env:SCRIPT_DRY_RUN) {
    Write-Host "[DRY RUN] No changes will be written." -ForegroundColor Magenta
}
$SCRIPT_DRY_RUN = [bool]$env:SCRIPT_DRY_RUN

. "$(Join-Path -Path $scriptPath_init_mainset -ChildPath "general\defaults.ps1")"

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
    Write-Host "$distroName: waiting for default user to be set..."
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
      Write-Host "$distroName: default user not yet configured. Open WSL once to set it up:"
      Write-Host "  wsl -d $distroName"
      exit 0
    }
  }
} else {
  Write-Host ("'$distroName' is already registered as the default distro.")
}

# Set as default if not already (use modern syntax)
wsl --set-default $distroName

Wait-Distro-Start -Distro $distroName
Ensure-TempDirectory-Populated `
  -Distro $distroName `
  -rootPath $general_defaults.root_path `
  -wslSharePath $general_defaults.wsl_share_path `
  -tmpDirectoryPath $general_defaults.tmp_directory `
  -scriptPathInitMainset $scriptPath_init_mainset

# Get user info from the main distro
$local_user = $(wsl -d $distroName -e whoami)

# Run base init script (idempotent — each step inside checks for existing state)
wsl -d $distroName -e bash "$($general_defaults.tmp_directory)/base_init.sh" "$($general_defaults.tmp_directory)"

# --- Parse INI-style wsl.conf into structured hashtable (same pattern as .wslconfig) ---
function Parse-WslConf {
  param(
    [string]$FilePath,
    [bool]$AllowMissing = $false
  )

  if (-not (Test-Path $FilePath) -and $AllowMissing) { return @{} }
  if (-not (Test-Path $FilePath)) { return $null }

  $content = Get-Content $FilePath -ErrorAction SilentlyContinue
  if (-not $content) { return @{} }

  $result = @{}
  $currentSection = ""

  foreach ($line in $content) {
    $trimmed = $line.Trim()

    # Skip empty lines and pure comments
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }

    # Detect section header [section]
    if ($trimmed -match '^\[(.+)\]$') {
      $currentSection = $matches[1]
      if (-not $result.ContainsKey($currentSection)) {
        $result[$currentSection] = @{}
      }
      continue
    }

    # Parse key=value (handles both "=" and ":" separators)
    if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
      $key = $matches[1].Trim()
      $value = $matches[2].Trim()

      if (-not [string]::IsNullOrWhiteSpace($currentSection)) {
        if (-not $result.ContainsKey($currentSection)) {
          $result[$currentSection] = @{}
        }
        # Preserve case-insensitive key lookup but store original casing
        $existingKeys = $result[$currentSection].PSObject.Properties.Name
        if ($existingKeys -contains $key) {
          $result[$currentSection][$key] = $value  # Update existing
        } else {
          $result[$currentSection].Add($key, $value)
        }
      } else {
        # Global key (no section)
        if (-not $result.ContainsKey('__global__')) { $result['__global__'] = @{} }
        $result['__global__'][$key] = $value
      }
    }
  }

  return $result
}

# --- Merge wsl.conf: add missing keys, update changed values, keep user overrides ---
function Merge-WslConf {
  param(
    [string]$TargetPath,       # Path to /etc/wsl.conf inside the distro
    [string]$TemplatePath,      # Path to template wsl.conf on Windows side
    $CurrentData                # Parsed current data from the file
  )

  $templateContent = Get-Content $TemplatePath -ErrorAction SilentlyContinue
  if (-not $templateContent) { throw "wsl.conf template not found at: $TemplatePath" }

  $outputLines = New-Object System.Collections.ArrayList
  $currentSection = ""
  $inMergeableSection = @{}
  $skipKeySection     = @{}   # per-item skips: { 'section' = @{ 'key' = $true } }
  $skipSectionNames   = @()    # accumulated section names to skip

  foreach ($line in $templateContent) {
    $trimmed = $line.Trim()

    # Check for user opt-out marker
    if ($trimmed -match '^#.*AUTO_CONFIG\s*=\s*(MANUAL|OFF|DISABLED)\b', 'IgnoreCase') {
      Write-Host "  ⏭ Skipping wsl.conf (user opted out via marker)" -ForegroundColor Yellow
      return $false
    }

  # --- Section header: record it and check skip list ---
    if ($trimmed -match '^\[(.+)\]$') {
      $currentSection = $matches[1]
      if (-not $CurrentData.ContainsKey($currentSection)) {
        $inMergeableSection[$currentSection] = $false  # Not in current file
      } else {
        $inMergeableSection[$currentSection] = $true
      }

      # If this section was previously marked for skip, disable it regardless of marker position
      if ($currentSection -iin $skipSectionNames) {
        $inMergeableSection[$currentSection] = $false
      }

      [void]$outputLines.Add("[$currentSection]")
      continue
    }

    # Check for per-item or per-section skip marker:
    #   # SKIP_SECTION=<section>            → skip entire section
    #   # SKIP_SECTION=<section>.<key>       → skip specific key in section
    # Multiple markers are allowed and accumulate regardless of position.
    if ($trimmed -match '^#\s*SKIP_SECTION\s*=\s*(\S+)\s*$', 'IgnoreCase') {
      $skipTarget = $matches[1].Trim()
      if ($skipTarget -contains '.') {
        # Per-key skip: section.key
        $parts = $skipTarget -split '\.'
        $keySection = $parts[0].Trim()
        $keyName    = $parts[1].Trim()
        if (-not $skipKeySection.ContainsKey($keySection)) {
          $skipKeySection[$keySection] = @{}
        }
        $skipKeySection[$keySection][$keyName] = $true
        Write-Host "  ⏭ Skipped per-item: [$keySection] $keyName" -ForegroundColor DarkYellow
      } else {
        # Accumulate section names to skip (multiple SKIP_SECTION per section is safe)
        $skipSectionNames += , $skipTarget
        Write-Host "  ⏭ Skipping entire section: [$skipTarget]" -ForegroundColor Yellow
      }
      continue
    }

    # Skip empty lines and comments (preserve them as-is)
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) {
      [void]$outputLines.Add($line)
      continue
    }

    # Parse key=value from template
    if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
      $templateKey = $matches[1].Trim()
      $templateValue = $matches[2].Trim()

      if ($inMergeableSection.ContainsKey($currentSection) -and $inMergeableSection[$currentSection]) {
        # Check for per-key skip: SKIP_SECTION=section.key
        if (-not [string]::IsNullOrWhiteSpace($currentSection) -and $skipKeySection.ContainsKey($currentSection)) {
          if ($skipKeySection[$currentSection].PSObject.Properties.Name | Where-Object { $_ -ieq $templateKey }) {
            Write-Host "  ⏭ Skipping per-item skip: [$currentSection] $templateKey" -ForegroundColor DarkYellow
            [void]$outputLines.Add($line)
            continue
          }
        }

        # Check if user has this key set to a different value
        if (-not [string]::IsNullOrWhiteSpace($currentSection) -and $CurrentData.ContainsKey($currentSection)) {
          $userValue = $null
          $hasKey = $CurrentData[$currentSection].PSObject.Properties.Name | Where-Object { $_ -ieq $templateKey }
          if ($hasKey) {
            $userValue = $CurrentData[$currentSection][$hasKey]  # case-insensitive lookup via PSObject
          }

          if ($userValue -and $userValue -ne $templateValue) {
            Write-Host "  🔄 Updating [$currentSection] $templateKey: '$templateValue' → '$userValue' (kept user value)" -ForegroundColor DarkYellow
            [void]$outputLines.Add("  ${templateKey} = ${userValue}")
            continue  # Don't replace — keep user's value
          } elseif ($hasKey) {
            # Same value — just output as-is (already handled by keeping the line)
          } else {
            # Key missing from user config — add it
            Write-Host "  ➕ Adding [$currentSection] $templateKey = '$templateValue'" -ForegroundColor Green
            [void]$outputLines.Add("  ${templateKey} = ${templateValue}")
            continue
          }
        } else {
          # No current data — template is source of truth
        }
      }
    }

    # Default: keep the original line
    [void]$outputLines.Add($line)
  }

  return ($outputLines -join "`n")
}

# --- Deploy /etc/wsl.conf (idempotent with key-level merge) ---
$wslConfPath = "/etc/wsl.conf"
$templatePath = Join-Path $scriptPath_init_mainset "..\general\wsl\config\wsl.conf"

# Check if wsl.conf exists in the distro and read it
$currentWslConfContent = $(wsl -d $distroName -e cat "$wslConfPath" 2>$null)
if ($currentWslConfContent) {
  # Parse existing config
  $parsedCurrent = New-Object System.Collections.Hashtable
  foreach ($line in $currentWslConfContent.Split("`n")) {
    $trimmed = $line.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) { continue }
    if ($trimmed -match '^\[(.+)\]$') { $currentSection = $matches[1]; continue }
    if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
      $parsedCurrent[$matches[1].Trim()] = @{ Section = $currentSection; Value = $matches[2].Trim() }
    }
  }
} else {
  # No existing wsl.conf — treat as fresh install
  $parsedCurrent = @{}
}

# Merge template with current state
$mergedContent = Merge-WslConf -TargetPath "$($general_defaults.wsl_share_path)\$distroName$($general_defaults.tmp_directory)/wsl.conf" -TemplatePath $templatePath -CurrentData $parsedCurrent

if (-not $mergedContent) {
  Write-Host "  ⏭ wsl.conf merge skipped (user opted out)" -ForegroundColor Yellow
} else {
  if ($SCRIPT_DRY_RUN) {
    Write-Host "[DRY RUN] Would write merged /etc/wsl.conf" -ForegroundColor Magenta
  } else {
    $mergedContent | wsl -d $distroName bash -c "cat > /etc/wsl.conf"
    Write-Host "  ✅ /etc/wsl.conf updated successfully." -ForegroundColor Green
  }
}

wsl --terminate $distroName
Wait-Distro-Start -Distro $distroName
Ensure-TempDirectory-Populated `
  -Distro $distroName `
  -rootPath $general_defaults.root_path `
  -wslSharePath $general_defaults.wsl_share_path `
  -tmpDirectoryPath $general_defaults.tmp_directory `
  -scriptPathInitMainset $scriptPath_init_mainset
  
# Run distro-specific setup scripts in order
if (-not $SCRIPT_DRY_RUN) {
  $files_copy = $(Get-ChildItem "$($scriptPath_init_mainset)/run_files/*.ps1" -File | Sort-Object -Property Name)
  foreach ( $file in $files_copy){
    Write-Host "Running $($file.Name)"
    Unblock-File $file.FullName 
    # Propagate SCRIPT_DRY_RUN to child scripts via environment variable
    $env:SCRIPT_DRY_RUN = $SCRIPT_DRY_RUN
    & $file.FullName 
  }
} else {
  Write-Host "[DRY RUN] Would run distro-specific scripts" -ForegroundColor Magenta
}

Write-Host "Base Setup Complete. Go forth!!!"
