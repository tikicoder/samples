param([switch]$Apply, [switch]$Zscaler)

# ============================================================
# 0_ssls.ps1 — SSL certificates, cert refresh, apt update
# Defaults to dry-run (no changes). Pass -Apply to execute.
# ============================================================

# --- Intent Summary (printed before admin/dry-run checks) ---
Write-Host "`n[0_ssls] Actions:" -ForegroundColor Cyan
$actions = @(
    "Deploy auto-cert-update script to distro",
    "Copy missing root certificates into distro",
    "Trigger cert update inside distro",
    "Reboot distro and run apt update/upgrade/autoremove"
)
foreach ($a in $actions) {
    Write-Host "  - $a"
}

$scriptPath_init = split-path -parent $MyInvocation.MyCommand.Definition

. "$(Join-Path -Path $scriptPath_init -ChildPath "..\general\defaults.ps1")"
. "$(Join-Path -Path $scriptPath_init -ChildPath "..\..\..\general\wsl\runscript_default.ps1")"

if (-not $Apply.IsPresent) {
    Write-Host "  [DRY RUN] Would skip all above actions." -ForegroundColor Magenta
    Write-Host "[0_ssls] Complete (dry-run)" -ForegroundColor Gray
} else {
    # ============================================================
    # Actions (apply mode only):
    #   Deploy auto-cert-update script to distro
    #   Copy missing root certificates into distro
    #   Trigger cert update inside distro
    #   Reboot distro and run apt update/upgrade/autoremove
    # ============================================================

    if (Test-Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\tiki_auto_cert_update.sh"){Remove-Item -Path "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\tiki_auto_cert_update.sh"}
    Copy-item -Path $(Join-Path -Path $general_defaults.root_path -ChildPath "general\wsl\scripts\auto_cert_update.sh") -Destination "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\tiki_auto_cert_update.sh"
    # When -Yes is passed, bake auto-approve into the deployed copy so the
    # cert-trust prompt never fires even across the wsl.exe boundary.
    if ($Yes.IsPresent) {
        $certScript = "\\wsl$\$($general_defaults.main_distro)$($general_defaults.tmp_directory)\tiki_auto_cert_update.sh"
        $content = [System.IO.File]::ReadAllText($certScript) -replace "`r`n","`n"
        $content = $content -replace 'TRUST_CERTS_AUTO:-auto', 'TRUST_CERTS_AUTO:-yes'
        [System.IO.File]::WriteAllText($certScript, $content, [System.Text.UTF8Encoding]::new($false))
    }
    wsl -d $($general_defaults.main_distro) sudo mv "$($general_defaults.tmp_directory)/tiki_auto_cert_update.sh" /usr/bin/tiki_auto_cert_update.sh
    wsl -d $($general_defaults.main_distro) sudo chown "root:root" /usr/bin/tiki_auto_cert_update.sh
    wsl -d $($general_defaults.main_distro) sudo chmod 755 /usr/bin/tiki_auto_cert_update.sh

    $mkdirRetry = 0
    while(-not (Test-Path -Path "$($general_defaults.wsl_share_path)\$($general_defaults.main_distro)$($general_defaults.tmp_directory)/missing_certs")){
        Write-Host "Directory Missing - Distro: $($($general_defaults.main_distro)) - Path: $($general_defaults.tmp_directory)/missing_certs"
        wsl -d $($general_defaults.main_distro) -e mkdir -p "$($general_defaults.tmp_directory)/missing_certs"
        Start-Sleep -Milliseconds 500
        $mkdirRetry++
        if ($mkdirRetry -gt 60) {
            Write-Warning "Timed out waiting for missing_certs directory — cert copy may be skipped."
            break
        }
    }
    Write-Host "Directory Exists - Distro: $($($general_defaults.main_distro)) - Path: $($general_defaults.tmp_directory)/missing_certs"

    Copy-Missing-Certs -DestinationTempFolderInDistro "$($general_defaults.tmp_directory)/missing_certs" -Distro Ubuntu -DestinationSSLFolderInDistro "/usr/local/share/ca-certificates/"

    # Zscaler CA harvesting is opt-in: main_init.ps1 -Zscaler sets this env var,
    # which propagates through wsl.exe into the deployed script copy.
    if ($Zscaler) {
        wsl -d $($general_defaults.main_distro) bash -c "ZSCALER_SETUP=yes /usr/bin/tiki_auto_cert_update.sh"
    } else {
        wsl -d $($general_defaults.main_distro) sudo /usr/bin/tiki_auto_cert_update.sh
    }

    wsl --terminate $($general_defaults.main_distro)
    Wait-Distro-Start -Distro $general_defaults.main_distro

    # Clear apt partial archives — a mid-download WSL restart leaves corrupt
    # .deb fragments that cause "Hash Sum mismatch" on the next upgrade.
    wsl -d $general_defaults.main_distro sudo rm -rf /var/cache/apt/archives/partial

    # Install the apt hardening drop-in BEFORE the first apt update/upgrade of
    # the run: bounded retries + cache-bypass makes stale-index "Hash Sum
    # mismatch" self-healing (idempotent — safe to re-write).
    wsl -d $general_defaults.main_distro sudo bash -c 'if [ ! -f /etc/apt/apt.conf.d/99tikicoder ]; then printf "Acquire::Retries \"5\";\nAcquire::http::No-Cache \"true\";\nAcquire::https::No-Cache \"true\";\n" > /etc/apt/apt.conf.d/99tikicoder; fi'

    wsl -d $general_defaults.main_distro sudo apt-get update
    # --fix-missing lets apt skip a single still-bad package instead of aborting
    # the whole upgrade, so a transient mirror hiccup doesn't block the rest.
    wsl -d $general_defaults.main_distro sudo apt upgrade -y --fix-missing
    wsl -d $general_defaults.main_distro sudo apt autoremove -y

    Write-Host "[0_ssls] Complete" -ForegroundColor Gray
}
