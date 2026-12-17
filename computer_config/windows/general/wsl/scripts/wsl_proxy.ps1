<#
.SYNOPSIS
    Manages the Windows-side proxy that works around the WSL2 inbound-TCP
    corruption bug (https://github.com/microsoft/WSL/issues/42049).

.DESCRIPTION
    WSL2's virtual network stack can corrupt inbound TCP data, producing TLS
    errors ("bad record MAC", "decryption failed") in curl/apt/docker inside
    the distro. Running mitmproxy on the Windows host and pointing WSL at it
    (via 127.0.0.1 — mirrored networking exposes Windows loopback to WSL)
    moves TLS off the corrupting path. Verified fix for `docker pull` of
    quay.io images that otherwise fail 100% of the time.

    State is tracked in $env:USERPROFILE\.config\wsl\wsl-proxy.json and
    mitmproxy's own CA lives in $env:USERPROFILE\.config\wsl\mitm — both are
    consulted by the distro-side setup_wsl_proxy.sh on every pipeline run.

    Port default is 18080: 8080 is occupied on some networks by a router-
    supplied Tomcat that WSL's mirrored networking surfaces on loopback
    (it answers CONNECT with HTTP 501).

.EXAMPLE
    .\wsl_proxy.ps1 -Action start
    .\wsl_proxy.ps1 -Action stop
    .\wsl_proxy.ps1 -Action status
#>
param(
    [ValidateSet("start", "stop", "status")]
    [string]$Action = "status",

    [int]$Port = 18080
)

$ErrorActionPreference = "Stop"

$stateDir = Join-Path $env:USERPROFILE ".config\wsl"
$stateFile = Join-Path $stateDir "wsl-proxy.json"
$mitmDir = Join-Path $stateDir "mitm"
$mitmErrLog = Join-Path $stateDir "mitmdump.err.log"
$mitmOutLog = Join-Path $stateDir "mitmdump.out.log"

function Install-Mitmproxy {
    # mitmdump on PATH? If not, pip install it into the user's Python.
    $md = Get-Command mitmdump -ErrorAction SilentlyContinue
    if (-not $md) {
        Write-Host "[wsl-proxy] mitmdump not found — installing mitmproxy via pip..." -ForegroundColor Yellow
        # The distro-side setup (setup_wsl_proxy.sh) points pip at a proxy that
        # is already running when this fires. Reuse it via %HTTPS_PROXY% so
        # Windows' pip skips PyPI entirely (cached wheel => a no-op install).
        # If the env var is absent/stale (direct connection), the proxy is not
        # up anyway and there is nothing to reuse.
        $pipProxyArgs = @()
        if ($env:HTTPS_PROXY) {
            $pipProxyArgs = @('--proxy', $env:HTTPS_PROXY)
            Write-Host "[wsl-proxy] pip using proxy $($env:HTTPS_PROXY)" -ForegroundColor Gray
        }
        & python -m pip install --quiet --upgrade $pipProxyArgs mitmproxy 2>&1 | Out-Null
        $md = Get-Command mitmdump -ErrorAction SilentlyContinue
    }
    if (-not $md) {
        Write-Host "[wsl-proxy] ERROR: could not install mitmproxy — is Python + pip available?" -ForegroundColor Red
        exit 1
    }
    return $md.Source
}

function Get-ProxyState {
    if (Test-Path $stateFile) {
        try { return Get-Content $stateFile -Raw | ConvertFrom-Json } catch { }
    }
    return $null
}

function Test-ProxyRunning {
    param($State)
    if (-not $State -or -not $State.Pid) { return $false }
    try {
        $p = Get-Process -Id $State.Pid -ErrorAction Stop
        $listening = Get-NetTCPConnection -LocalPort $State.Port -State Listen -ErrorAction SilentlyContinue
        return ($null -ne $p) -and ($null -ne $listening)
    } catch { return $false }
}

function Test-ProxyUsable {
    # A listener can be up (TCP accept works) before mitmdump finished its
    # first-run CA generation / proxy setup. Probe an actual HTTPS request
    # through it: curl exit 0 (any HTTP status, even 401, verifies) means it
    # tunnels traffic.
    param([int]$Port, [int]$TimeoutSec = 30)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        try {
            # -k on purpose: this probe only checks *function* — that the
            # proxy accepts CONNECT and tunnels an HTTPS request. Verifying
            # the CA here cannot work on Windows' schannel-backed curl: the
            # self-signed mitmproxy CA is never revoked-checked satisfiably
            # (exit 60 "revocation status unknown" even with --cacert pointing
            # at mitmproxy-ca-cert.pem), making the probe fail forever and the
            # warning a false alarm. Trusting the CA is the distro's job —
            # setup_wsl_proxy.sh installs it into the distro trust store.
            $null = & curl.exe -sk --max-time 5 `
                -x "http://127.0.0.1:$Port" -o NUL https://quay.io/v2/ 2>$null
            if ($LASTEXITCODE -eq 0) { return $true }
        } catch { }
        Start-Sleep -Seconds 1
    }
    return $false
}

function Start-Proxy {
    $state = Get-ProxyState
    if (Test-ProxyRunning -State $state) {
        Write-Host "[wsl-proxy] already running (PID $($state.Pid), port $($state.Port))" -ForegroundColor Green
        return
    }
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
    $mitmdump = Install-Mitmproxy

    Write-Host "[wsl-proxy] starting mitmdump on port $Port (confdir: $mitmDir)" -ForegroundColor Cyan
    $proc = Start-Process -FilePath $mitmdump -WindowStyle Hidden -PassThru `
        -ArgumentList @(
            '--mode', 'regular',
            '--listen-port', "$Port",
            '--listen-host', '0.0.0.0',
            '--set', 'block_global=false',
            '--set', "confdir=$mitmDir"
        ) `
        -RedirectStandardError $mitmErrLog -RedirectStandardOutput $mitmOutLog

    # Wait for a *usable* proxy: first the TCP listener, then a real HTTP
    # round-trip through it (mitmproxy generates its CA on first start, which
    # can take ~30s on a cold machine; a bare listener is not ready yet).
    $listening = $false
    for ($i = 0; $i -lt 15; $i++) {
        Start-Sleep -Seconds 2
        if (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue) { $listening = $true; break }
    }
    if (-not $listening) {
        Write-Host "[wsl-proxy] ERROR: mitmdump did not start listening on $Port — see $mitmErrLog" -ForegroundColor Red
        exit 1
    }
    if (-not (Test-ProxyUsable -Port $Port -TimeoutSec 30)) {
        Write-Host "[wsl-proxy] WARNING: port $Port is listening but not answering HTTP within 30s — see $mitmErrLog" -ForegroundColor Yellow
    }

    @{ pid = $proc.Id; port = $Port; started = (Get-Date).ToString("o") } |
        ConvertTo-Json | Set-Content -Path $stateFile -Encoding utf8
    # Plain ASCII "OK" instead of an emoji: pwsh launched via WSL interop
    # mangles non-ASCII output in redirected logs ("?" shows up in the
    # autostart log).
    Write-Host "[wsl-proxy] OK: mitmdump running (PID $($proc.Id), port $Port)" -ForegroundColor Green
    Write-Host "[wsl-proxy] CA cert: $mitmDir\mitmproxy-ca-cert.pem (distro side must trust it)" -ForegroundColor Gray
}

function Stop-Proxy {
    $state = Get-ProxyState
    if ($state -and $state.Pid) {
        try {
            Stop-Process -Id $state.Pid -Force -ErrorAction Stop
            Write-Host "[wsl-proxy] stopped mitmdump (PID $($state.Pid))" -ForegroundColor Yellow
        } catch {
            Write-Host "[wsl-proxy] mitmdump process (PID $($state.Pid)) not running" -ForegroundColor Gray
        }
    }
    Remove-Item $stateFile -Force -ErrorAction SilentlyContinue
}

function Show-Status {
    $state = Get-ProxyState
    if (-not (Test-ProxyRunning -State $state)) {
        Write-Host "[wsl-proxy] not running" -ForegroundColor Yellow
        return
    }
    Write-Host "[wsl-proxy] RUNNING — PID $($state.Pid), port $($state.Port), started $($state.started)" -ForegroundColor Green
    if (Test-ProxyUsable -Port $state.Port -TimeoutSec 10) {
        Write-Host "[wsl-proxy] HTTP probe: OK (proxy tunnels traffic)" -ForegroundColor Gray
    } else {
        Write-Host "[wsl-proxy] HTTP probe: FAILED — listener up but not answering; see $mitmErrLog" -ForegroundColor Yellow
    }
    Write-Host "[wsl-proxy] verify from the distro: curl -x http://127.0.0.1:$($state.Port) https://quay.io/v2/ (expect HTTP 401)" -ForegroundColor Gray
}

switch ($Action) {
    "start"  { Start-Proxy }
    "stop"   { Stop-Proxy }
    "status" { Show-Status }
}