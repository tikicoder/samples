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

# --- Deploy .wslconfig (only if it doesn't exist or differs) ---
$wslconfigPath = Join-Path $HOME ".wslconfig"
$templatePath   = Join-Path $scriptPath_init "..\general\wsl\config\.wslconfig"

if (Test-Path $templatePath) {
  if (Test-Path $wslconfigPath) {
    # Compare content — only update if different
    $currentContent = Get-Content $wslconfigPath -Raw
    $templateContent = Get-Content $templatePath -Raw

    if ($currentContent.Trim() -ne $templateContent.Trim()) {
      Write-Host "Updating .wslconfig (content differs)..."
      Copy-Item -Path $templatePath -Destination $wslconfigPath -Force
    } else {
      Write-Host ".wslconfig is already up to date."
    }
  } else {
    Write-Host "Creating .wslconfig..."
    Copy-Item -Path $templatePath -Destination $wslconfigPath
  }
} else {
  Write-Warning ".wslconfig template not found at: $templatePath"
}



