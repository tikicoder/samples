$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"


if(-not $is_admin_context ){
  Write-Host "running as Admin"
  start-process -verb runas -ArgumentList "-Command $($scriptPath_init)\$($MyInvocation.MyCommand.Name)" pwsh
  exit
}

# --- WSL feature detection and install (idempotent) ---
function Test-WslInstalled {
  try {
    $status = wsl --status 2>&1
    return ($LASTEXITCODE -eq 0)
  } catch {
    return $false
  }
}

if (-not (Test-WslInstalled)) {
  Write-Host "WSL is not installed. Install it via the Microsoft Store or run: wsl --install"
  Write-Host "https://aka.ms/wslstorepage"
  pause
} else {
  Write-Host "WSL is already installed."

  # Check if any distro is registered
  $distros = (wsl -l --quiet 2>$null)
  if (-not $distros) {
    Write-Host "No WSL distributions found. Run: wsl --install"
    pause
  } else {
    Write-Host ("Found WSL distros: {0}" -f ($distros -join ", "))
    Write-Host "WSL is ready to use."
  }
}

Write-Host "Ensuring latest WSL version..."
wsl --update
$wslUpdateError = $false
if (-not $?) {
  Write-Warning "Failed to update WSL — this may be normal on fresh installs."
  $wslUpdateError = $true
}

# --- Ensure WSLv2 is default (idempotent) ---
Write-Host "Ensuring WSL v2 is the default..."
if (-not $wslUpdateError) {
  try {
    $statusLines = wsl --status 2>&1
    $versionLine = $statusLines | Where-Object { $_ -match "Default version:" }
    if ($versionLine) {
      $currentVersion = [int]::Parse(($versionLine -split ':')[1].Trim())
      Write-Host ("Current WSL default version: {0}" -f $currentVersion)
      if ($currentVersion -lt 2) {
        wsl --set-default-version 2
        Write-Host "Set default version to WSL v2."
      } else {
        Write-Host "WSL v2 is already the default."
      }
    }
  } catch {
    Write-Warning "Could not determine WSL version. Manually ensure v2: wsl --set-default-version 2"
  }
}

# --- Parse INI-style .wslconfig into structured hashtable ---
function Parse-WslConfig {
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

# --- Write INI-style .wslconfig from structured hashtable, preserving comments ---
function New-WslConfigFile {
  param(
    [string]$TemplatePath,
    [hashtable]$TemplateData,
    [hashtable]$CurrentData,
    [string[]]$SectionsToMerge = @('wsl2')
  )

  $templateLines = Get-Content $TemplatePath -ErrorAction SilentlyContinue
  if (-not $templateLines) { throw "Template file not found at: $TemplatePath" }

  # Parse which keys the template actually has per section
  $templateKeysBySection = @{}
  foreach ($sectionName in $SectionsToMerge) {
    if (-not $TemplateData.ContainsKey($sectionName)) { continue }
    $keys = New-Object System.Collections.ArrayList
    foreach ($k in $TemplateData[$sectionName].PSObject.Properties.Name) {
      [void]$keys.Add($k)
    }
    $templateKeysBySection[$sectionName] = $keys
  }

  # Rebuild the file section by section
  $outputLines = New-Object System.Collections.ArrayList
  $currentOutputSection = ""
  $inSectionToMerge = @{}
  $skipKeySection   = @{}   # per-item skips: { 'section' = @{ 'key' = $true } }
  $skipSectionNames = @()    # accumulated section names to skip (works regardless of position)

  foreach ($line in $templateLines) {
    $trimmed = $line.Trim()

    # Check for user opt-out marker
    if ($trimmed -match '^#.*AUTO_CONFIG\s*=\s*(MANUAL|OFF|DISABLED)\b', 'IgnoreCase') {
      Write-Host "  ⏭ Skipping .wslconfig (user opted out via marker)" -ForegroundColor Yellow
      return $false
    }

    # --- Section header: record it and check skip list ---
    if ($trimmed -match '^\[(.+)\]$') {
      $currentOutputSection = $matches[1]
      $inSectionToMerge[$currentOutputSection] = $templateKeysBySection.ContainsKey($currentOutputSection)

      # If this section was previously marked for skip, disable it regardless of marker position
      if ($currentOutputSection -iin $skipSectionNames) {
        $inSectionToMerge[$currentOutputSection] = $false
      }

      [void]$outputLines.Add("[$currentOutputSection]")
      continue
    }

    # Check for per-item or per-section skip marker:
    #   # SKIP_SECTION=<section>            → skip entire section
    #   # SKIP_SECTION=<section>.<key>       → skip specific key in section
    # Multiple markers are allowed and accumulate anywhere in the file.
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
        # Accumulate section names to skip (multiple markers allowed, works anywhere in file)
        $skipSectionNames += , $skipTarget
        Write-Host "  ⏭ Marking section for skip: [$skipTarget]" -ForegroundColor Yellow
      }
      continue
    }

    # Skip empty lines and comments (preserve them as-is)
    if ([string]::IsNullOrWhiteSpace($trimmed) -or $trimmed.StartsWith('#')) {
      [void]$outputLines.Add($line)
      continue
    }

    # Parse key=value
    if ($trimmed -match '^\s*(\S+)\s*[=:]\s*(.+)\s*$') {
      $key = $matches[1].Trim()
      $value = $matches[2].Trim()

      if ($inSectionToMerge.ContainsKey($currentOutputSection) -and $inSectionToMerge[$currentOutputSection]) {
        # Check for per-key skip: SKIP_SECTION=section.key
        if (-not [string]::IsNullOrWhiteSpace($currentOutputSection) -and $skipKeySection.ContainsKey($currentOutputSection)) {
          if ($skipKeySection[$currentOutputSection].PSObject.Properties.Name | Where-Object { $_ -ieq $key }) {
            Write-Host "  ⏭ Skipping per-item skip: [$currentOutputSection] $key" -ForegroundColor DarkYellow
            [void]$outputLines.Add($line)
            continue
          }
        }

        # Check if current user has this key set to a different value
        if (-not [string]::IsNullOrWhiteSpace($currentOutputSection) -and $CurrentData.ContainsKey($currentOutputSection)) {
          $userValue = $null
          $hasKey = $CurrentData[$currentOutputSection].PSObject.Properties.Name | Where-Object { $_ -ieq $key }
          if ($hasKey) {
            $userValue = $CurrentData[$currentOutputSection][$hasKey]  # case-insensitive lookup via PSObject
          }

          if ($userValue -and $userValue -ne $value) {
            Write-Host "  🔄 Updating [$currentOutputSection] $key: '$value' → '$userValue' (kept user value)" -ForegroundColor DarkYellow
            [void]$outputLines.Add("  ${key} = ${userValue}")
            continue  # Don't replace — keep user's value
          } elseif ($userValue) {
            # Same value — just output as-is (already handled by keeping the line)
          } else {
            # Key missing from user config — add it
            Write-Host "  ➕ Adding [$currentOutputSection] $key = '$value'" -ForegroundColor Green
            [void]$outputLines.Add("  ${key} = ${value}")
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

  # Write merged result to user's actual .wslconfig (not the template)
  $outputLines -join "`n" | Out-File -FilePath $wslconfigPath -Encoding utf8
  return $true
}

# --- Deploy .wslconfig with proper key-level merge ---
$wslconfigPath = Join-Path $HOME ".wslconfig"
$templatePath  = Join-Path $scriptPath_init "..\general\wsl\config\.wslconfig"

if (Test-Path $templatePath) {
  # Parse both files into structured data
  $currentData = Parse-WslConfig -FilePath $wslconfigPath -AllowMissing $true
  $templateData = Parse-WslConfig -FilePath $templatePath -AllowMissing $false

  # Determine sections to merge from template
  $sectionsToMerge = @()
  foreach ($section in $templateData.Keys) {
    if ($section -ne '__global__' -and $templateData[$section].PSObject.Properties.Count -gt 0) {
      [void]$sectionsToMerge.Add($section)
    }
  }

  if (-not (Test-Path $wslconfigPath)) {
    Write-Host "Creating .wslconfig from template..." -ForegroundColor Green
    if (-not $SCRIPT_DRY_RUN) {
      Copy-Item -Path $templatePath -Destination $wslconfigPath
    } else {
      Write-Host "  [DRY RUN] Would create: $wslconfigPath" -ForegroundColor Magenta
    }
  } elseif ($sectionsToMerge.Count -gt 0) {
    Write-Host "Merging .wslconfig (key-level comparison)..." -ForegroundColor Cyan
    $merged = New-WslConfigFile `
      -TemplatePath $templatePath `
      -TemplateData $templateData `
      -CurrentData $currentData `
      -SectionsToMerge $sectionsToMerge `
      -DryRun $SCRIPT_DRY_RUN

    if (-not $merged) {
      Write-Host "  ⏭ User opted out of auto-config — skipping .wslconfig updates." -ForegroundColor Yellow
    } else {
      if ($SCRIPT_DRY_RUN) {
        Write-Host "[DRY RUN] Would update: $wslconfigPath" -ForegroundColor Magenta
      } else {
        Write-Host ".wslconfig merged successfully." -ForegroundColor Green
      }
    }
  } else {
    Write-Host ".wslconfig is up to date (no mergeable sections found in template)." -ForegroundColor Gray
  }
} else {
  Write-Warning ".wslconfig template not found at: $templatePath"
}

# --- Check for user override config ---
$userOverridePath = Join-Path $env:USERPROFILE '.config\wsl\wsl.config.user.json'
if (Test-Path $userOverridePath) {
  Write-Host "`n[OVERRIDE] Found user override at: $userOverridePath" -ForegroundColor Cyan
  try {
    $override = Get-Content $userOverridePath | ConvertFrom-Json
    if ($override.PSObject.Properties.Name -contains 'wsl2') {
      Write-Host "  wsl2 section overrides detected — applying to .wslconfig..." -ForegroundColor Cyan
      # Future: merge override values into the final .wslconfig
    }
  } catch {
    Write-Warning "Failed to parse user override: $_"
  }
} else {
  Write-Host "[OVERRIDE] No user override config found at $userOverridePath (optional)" -ForegroundColor DarkGray
}



