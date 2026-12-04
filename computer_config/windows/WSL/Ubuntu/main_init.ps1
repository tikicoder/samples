param(
    [switch]$Apply
)

$scriptPath_init_mainset = split-path -parent $MyInvocation.MyCommand.Definition

# Default is dry-run. Set -Apply to actually make changes.
if ($Apply.IsPresent) {
    $SCRIPT_DRY_RUN = $false  # apply mode via explicit switch
} else {
    $SCRIPT_DRY_RUN = $true   # dry-run by default (safe)
    Write-Host "[DRY RUN] No changes will be written." -ForegroundColor Magenta
}

# Propagate to child shell scripts (override if they want to opt out of their own default)
$env:SCRIPT_DRY_RUN = ($SCRIPT_DRY_RUN).ToString()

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
if ($SCRIPT_DRY_RUN) {
  Write-Host "[DRY RUN] Would run: base_init.sh" -ForegroundColor Magenta
} else {
  wsl -d $distroName -e bash "$($general_defaults.tmp_directory)/base_init.sh" "$($general_defaults.tmp_directory)"
}

# --- Deploy /etc/wsl.conf (idempotent with key-level merge using shared helper) ---
$wslConfPath = "/etc/wsl.conf"
$templatePath = Join-Path $scriptPath_init_mainset "..\general\wsl\config\wsl.conf"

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
