# WSL2 proxy autostart launcher (microsoft/WSL#42049).
# Invoked from the distro via: pwsh.exe -File <this script>
# Contains no `$` characters so it survives the wsl.exe argument boundary
# unharmed (wsl.exe expands $var before bash/pwsh ever see them).
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$manager = Join-Path $scriptDir "wsl_proxy.ps1"
if (Test-Path $manager) {
    & $manager -Action start
    exit $LASTEXITCODE
} else {
    Write-Host "[wsl-proxy] ERROR: wsl_proxy.ps1 not found next to autostart launcher at $scriptDir"
    exit 1
}