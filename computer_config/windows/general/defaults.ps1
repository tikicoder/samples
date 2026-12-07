
$scriptPath_init_generalmain = split-path -parent $MyInvocation.MyCommand.Definition

function validate-user-admin-context(){
  
  $currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
  if(-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){   
    return $false
  }

  return $true
}

# Re-escalate to admin with the same script path (DRY helper — use in all entry-point scripts)
function Ensure-Admin {
  param(
    [string]$ScriptPath,
    [switch]$Quiet = $false
  )

  if ($is_admin_context) { return }

  if (-not $Quiet) {
    Write-Host "Elevating to Administrator..." -ForegroundColor Yellow
  }

  # Quote the script path (spaces break unquoted args) and use -File so the
  # child actually executes it as a script. -Wait keeps the parent alive so
  # interactive children can prompt before the parent exits.
  $childArgs = @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', "`"$ScriptPath`""
  )
  Start-Process pwsh -Verb RunAs -ArgumentList $childArgs -Wait
  exit
}

# Resolve the root path by going up one level from this script's directory, normalizing .. components.
$root_path_computer_config = Split-Path -Parent $scriptPath_init_generalmain
# Normalize any '..' in the path to avoid doubled segments like 'general\..\general'
$resolvedRoot = try { (Get-Item $root_path_computer_config).FullName } catch { $null }
if ($resolvedRoot) { $root_path_computer_config = $resolvedRoot }
$root_path_samples =  Resolve-Path -Path $(Join-Path -Path $root_path_computer_config -ChildPath "../")
$is_admin_context = validate-user-admin-context




function Get-Download-Remote-File()
{
    param (
      [string]$url_remote_file,
      [string]$save_location
    )

    try {
        Write-Verbose "Downloading $url_remote_file to $save_location"
        Invoke-WebRequest -Uri $url_remote_file -OutFile $save_location -UseBasicParsing -TimeoutSec 120
        return (Get-Item $save_location).FullName
    } catch {
        Write-Error "Failed to download $url_remote_file : $_"
        return $null
    }
}

function WaitUntilServices($searchString, $status)
{
    # Get all services where DisplayName matches $searchString and loop through each of them.
    foreach($service in (Get-Service -DisplayName $searchString))
    {
        # Wait for the service to reach the $status or a maximum of 30 seconds
        $service.WaitForStatus($status, '00:00:30')
    }
}

function Ensure-TempDirectory-Populated()
{
  param (
    [string]$Distro,
    [string]$rootPath,
    [string]$wslSharePath,
    [string]$tmpDirectoryPath,
    [string]$scriptPathInitMainset
  )
  
  $waitRetry = 0
  while(-not (Test-Path -Path "$($wslSharePath)\$Distro$($tmpDirectoryPath)")){
    if ($waitRetry -eq 0) {
      Write-Host "Directory Missing - Distro: $($Distro) - Path: $( $tmpDirectoryPath)"
    }
    $waitRetry++
    wsl -d $Distro -e mkdir -p "$($tmpDirectoryPath)" 2>$null
    Start-Sleep -Milliseconds 500
    if ($waitRetry -gt 60) {
      Write-Warning "Timed out waiting for directory: $($wslSharePath)\$Distro$tmpDirectoryPath"
      break
    }
  }
  Write-Host "Directory Exists - Distro: $($Distro) - Path: $( $tmpDirectoryPath)"
 

  # PowerShell's Copy-Item cannot access \\wsl$ paths directly — use wsl to copy from Windows side.
  $winScripts = Join-Path -Path $rootPath -ChildPath "general\wsl\scripts\*.sh"
  # Normalize the root path to avoid doubled '..' segments (e.g., 'general\..\general')
  $normalizedRoot = try { (Get-Item $rootPath).FullName } catch { $null }
  if ($normalizedRoot) { $rootPath = $normalizedRoot }
  $winScripts = Join-Path -Path $rootPath -ChildPath "general\wsl\scripts\*.sh"
  
  # Filter out scripts that are no longer needed or not called by any run_files script
  $excludedScripts = @("user_docker_init.sh")
  
  Write-Host "Copying scripts from: $winScripts -> //wsl.localhost/$($Distro)$($tmpDirectoryPath)/"
  $winFiles = Get-ChildItem $winScripts -ErrorAction SilentlyContinue | Where-Object {
    $excludedScripts -notcontains $_.Name
  }
  foreach ($f in $winFiles) {
    # Fix CRLF on the Windows source file before copying to WSL (avoids WSL path/escaping issues)
    $content = [System.IO.File]::ReadAllText($f.FullName).Replace("`r", "")
    [System.IO.File]::WriteAllText($f.FullName, $content, [System.Text.UTF8Encoding]::new($false))
    
    $outPath = "//wsl.localhost/$($Distro)$($tmpDirectoryPath)/$($f.Name)"
    Copy-Item -Path $f.FullName -Destination $outPath -Force
    Write-Host "  Copied: $($f.Name)"
  }

  # Normalize $scriptPathInitMainset the same way we normalize $rootPath above.
  # Guard against empty input: run_files scripts that dot-source this shared
  # defaults file (e.g. 0_ssls.ps1) never define $scriptPathInitMainset, and a
  # bare Join-Path on an empty path throws a binding error that spams the log.
  $baseInitSkipped = $false
  if ([string]::IsNullOrWhiteSpace($scriptPathInitMainset)) {
    Write-Warning "Skipping base_init.sh copy: caller did not define `$scriptPathInitMainset. main_init.ps1 already copies it in the typical flow, so this is harmless."
    $baseInitSkipped = $true
  } else {
    $normalizedScriptPath = try { (Get-Item $scriptPathInitMainset).FullName } catch { $null }
    if ($normalizedScriptPath) { $scriptPathInitMainset = $normalizedScriptPath }
  }

  $winBaseInit = if ($baseInitSkipped) { $null } else { Join-Path -Path $scriptPathInitMainset -ChildPath "base_init.sh" }
  # Fix CRLF on base_init.sh before copying (same reason)
  if (-not $winBaseInit) {
    # Already warned above (or caller passed an empty path).
  } else {
    $content = [System.IO.File]::ReadAllText($winBaseInit).Replace("`r", "")
    [System.IO.File]::WriteAllText($winBaseInit, $content, [System.Text.UTF8Encoding]::new($false))

    $outBaseInit = "//wsl.localhost/$($Distro)$($tmpDirectoryPath)/base_init.sh"
    Write-Host "Copying base_init.sh from: $winBaseInit -> $outBaseInit"
    Copy-Item -Path $winBaseInit -Destination $outBaseInit -Force
  }
}

function Wait-Distro-Start()
{
  param (
    [string]$Distro
  )
  
  Write-Host "Pending Distro Start - $Distro"
  while ($(wsl -l --running | Where-Object {$_ -ieq $Distro -or $_ -ieq "$Distro (default)"} | Measure-Object).Count -lt 1){
    (wsl -d $Distro -e echo "test") | Out-Null
    Start-Sleep -m 500
  }
  wsl -d $Distro echo "Connected"
}

function Copy-Missing-Certs(){
  param (
    [string]$DestinationTempFolderInDistro,    
    [string]$DestinationSSLFolderInDistro,
    [string]$Distro
  )
  
  $missing_root_certs_path = $(Join-Path -Path $general_defaults.root_path -ChildPath 'general\missing_root_certs' )
  if (-not (Test-Path $missing_root_certs_path)) {
    Write-Host "No missing_root_certs directory at $missing_root_certs_path — nothing to copy." -ForegroundColor DarkGray
    return
  }
  $missing_root_certs = @(Get-Childitem -Path $missing_root_certs_path -File -ErrorAction SilentlyContinue | Where-Object {$_.Name.ToLower().EndsWith(".crt")})
  if ($missing_root_certs.Count -eq 0) {
    Write-Host "No .crt files found in $missing_root_certs_path — nothing to copy." -ForegroundColor DarkGray
    return
  }

  foreach ( $file in $missing_root_certs){
    Copy-item -Path $file.FullName -Destination $(Join-Path -Path $general_defaults.wsl_share_path -ChildPath "\$($Distro)$($DestinationTempFolderInDistro)" -AdditionalChildPath $file.Name)
    wsl -d $Distro openssl x509 -in "$($DestinationTempFolderInDistro)/$($file.Name)" -out "$($DestinationTempFolderInDistro)/$($file.Name).pem" -outform PEM
    Remove-Item -Force -Path $(Join-Path -Path $general_defaults.wsl_share_path -ChildPath "\$($Distro)$($DestinationTempFolderInDistro)" -AdditionalChildPath $file.Name)
  }

  if ( $missing_root_certs.Count -gt 0 ){
    wsl -d $Distro sudo cp "$($DestinationTempFolderInDistro)/*.pem" $DestinationSSLFolderInDistro
  }
}

function Remove-Folder()
{
    param (
      [string]$path_to_delete,
      [bool] $Recurse  = $false
    )

    if ( [string]::IsNullorWhitespace($path_to_delete) ){
      return
    }
    
    if ( $Recurse -and (Test-Path $path_to_delete ) -and (Get-Item $path_to_delete) -is [System.IO.DirectoryInfo]){
      Get-ChildItem "$($path_to_delete)/*" -File -Recurse | Remove-Item -Force -Confirm:$False
      Remove-Item -Force -Confirm:$False -Recurse $path_to_delete
    }

    if ((Test-Path $path_to_delete )) { Remove-Item -Path $path_to_delete -Recurse -Force -Confirm:$false  }
}

function Convert-GeneralPsObjectHashTable(){
  param(
    [object]$settings
  )

  $general_settings = @{}
  
  foreach ($property in $settings.PSObject.Properties) {
    if ( $null -ne $property.Value -and $property.Value.GetType().Name -ieq "PSCustomObject"){
      $general_settings[$property.Name] = Convert-GeneralPsObjectHashTable -settings $property.Value
      continue
    }
    $general_settings[$property.Name] = $property.Value
  }

  return $general_settings
  
}

function Load-Settings(){
  param(
    [string] $path_to_settings = $null
  )

  if ( [string]::IsNullorWhitespace($path_to_settings) ){
    return $null
  }


  if ((Test-Path $path_to_settings)) { 
      return Convert-GeneralPsObjectHashTable -settings $(Get-Content -Path $path_to_settings | ConvertFrom-Json)      
  }

  return $null
  
}


$general_defaults = Load-Settings -path_to_settings $(Join-Path -Path $scriptPath_init_generalmain -ChildPath "defaults.json")
if (-not $general_defaults) { $general_defaults = @{} }
$general_defaults.root_path = $(Join-Path -Path $scriptPath_init_generalmain -ChildPath "..\")
$general_defaults.repo_root = $(Join-Path -Path $scriptPath_init_generalmain -ChildPath "..\..\..\")
if (-not $general_defaults.main_distro) { $general_defaults.main_distro = "Ubuntu" }  # default if JSON is missing/empty
