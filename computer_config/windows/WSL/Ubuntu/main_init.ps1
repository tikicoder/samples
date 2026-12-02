$scriptPath_init_mainset = split-path -parent $MyInvocation.MyCommand.Definition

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

# Remove old per-distro /etc/wsl.conf approach — now using %USERPROFILE%\.wslconfig globally
# (The .wslconfig is already deployed by 1_wsl.ps1)

wsl --terminate $distroName
Wait-Distro-Start -Distro $distroName
Ensure-TempDirectory-Populated `
  -Distro $distroName `
  -rootPath $general_defaults.root_path `
  -wslSharePath $general_defaults.wsl_share_path `
  -tmpDirectoryPath $general_defaults.tmp_directory `
  -scriptPathInitMainset $scriptPath_init_mainset
  
# Run distro-specific setup scripts in order
$files_copy = $(Get-ChildItem "$($scriptPath_init_mainset)/run_files/*.ps1" -File | Sort-Object -Property Name)
foreach ( $file in $files_copy){
  Write-Host "Running $($file.Name)"
  Unblock-File $file.FullName 
  & $file.FullName 
}

Write-Host "Base Setup Complete. Go forth!!!"
