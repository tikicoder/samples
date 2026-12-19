param(
    [switch]$Apply,

    [Parameter(HelpMessage = "kind cluster upgrade mode: 'clean' deletes the existing 'default' cluster and recreates it (destroys all pods/volumes/images inside); 'persistent' (default) leaves a running cluster as-is.")]
    [ValidateSet("clean", "persistent")]
    [string]$UpgradeKind = "persistent"
)

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

# --- Intent Summary (printed before execution) ---
Write-Host "`n[1_init] Actions:" -ForegroundColor Cyan
Write-Host "  - Deploy base_init.sh to distro temp directory" -ForegroundColor Gray
Write-Host "  - Deploy wsl.conf template to distro" -ForegroundColor Gray
Write-Host "  - Execute base_init.sh inside the WSL distro" -ForegroundColor Gray
Write-Host "  - Clean up temporary files" -ForegroundColor Gray

# Exit early unless -Apply is passed
if (-not $Apply.IsPresent) {
    Write-Host "`n  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    exit 0
}

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"

$app_name = "1_init"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"}
Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "$($app_name).sh" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\$($app_name).sh"

Copy-item -Force -Path $(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\config\wsl.conf" ) -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\wsl.conf"

# Stage the docker TCP-bridge drop-in for 1_init.sh. Windows can't easily
# write directly into /etc via WSL stdin (UTF-16 pipe encoding), so write it
# here in Windows and let the distro script install it via wslpath. Path comes
# from general/defaults.json ("windows_temp_directory"), overridable per-machine
# with a Windows temp dir (e.g. $env:TEMP) when needed.
$bridgeConfDst = $null
$winTempDst = $null
if ($general_defaults.PSObject.Properties.Name -contains 'windows_temp_directory' -and $general_defaults.windows_temp_directory) {
    $bridgeConfDst = Join-Path $general_defaults.windows_temp_directory '10-tcp-bridge.conf'
    $winTempDst = $general_defaults.windows_temp_directory
} else {
    $winTempDst = $env:TEMP
    if ($winTempDst) { $bridgeConfDst = Join-Path $winTempDst '10-tcp-bridge.conf' }
}
if ($bridgeConfDst) {
    $bridgeConf = @"
# Windows bridge: expose docker API on loopback TCP so the host's docker CLI
# can reach this daemon (mirrored networking makes 127.0.0.1:2375 reachable
# from Windows). Loopback only - never exposed to the LAN.
[Service]
ExecStart=
ExecStart=/usr/bin/dockerd -H fd:// -H tcp://127.0.0.1:2375 --containerd=/run/containerd/containerd.sock
"@
    $bridgeConfDstDir = Split-Path $bridgeConfDst -Parent
    if (-not (Test-Path $bridgeConfDstDir)) { New-Item -ItemType Directory -Force -Path $bridgeConfDstDir | Out-Null }
    [System.IO.File]::WriteAllText($bridgeConfDst, $bridgeConf, [System.Text.UTF8Encoding]::new($false))
    # 1_init.sh resolves this Windows path with wslpath and installs the drop-in
    wsl -d $general_defaults.main_distro -- env "windows_temp_directory=$winTempDst" true
    # Persist the env var for the 1_init.sh invocation below (session-only)
    $env:windows_temp_directory = $winTempDst
}


$modeArg = if ($Apply.IsPresent) { "--apply" } else { "--dry-run" }
$kindUpgradeArg = "--upgrade-kind-$UpgradeKind"
wsl -d $general_defaults.main_distro bash "'$($general_defaults.tmp_directory)/$($app_name).sh'" "$modeArg" "$kindUpgradeArg" "'$($general_defaults.tmp_directory)'"
wsl -d $general_defaults.main_distro rm "$($general_defaults.tmp_directory)/$($app_name).sh"
