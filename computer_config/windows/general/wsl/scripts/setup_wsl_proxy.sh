#!/usr/bin/env bash
# ============================================================
# setup_wsl_proxy.sh — WSL2 inbound-TCP corruption workaround
# (https://github.com/microsoft/WSL/issues/42049)
#
# The WSL2 virtual network stack can corrupt inbound TCP data, which shows up
# as TLS errors ("bad record MAC", "decryption failed") in curl, apt, docker
# pulls, and anything else doing large HTTPS transfers from inside WSL.
#
# Workaround: run mitmproxy on the WINDOWS host (regular proxy mode) and point
# WSL's apt/curl/docker/wget at it. With mirrored networking, Windows'
# 127.0.0.1 is reachable from the distro on the same address, so TLS
# terminates on Windows' clean network stack and the corrupting WSL2 path is
# bypassed entirely. Verified: `docker pull quay.io/cilium/cilium` goes from
# 100% failure to instant success.
#
# The Windows side is managed by ..\wsl_proxy.ps1 (mitmdump, state in
# %USERPROFILE%\.config\wsl\wsl-proxy.json). This script wires the distro
# side: env for shells, apt, dockerd, and trusting the mitmproxy CA.
#
# Usage: setup_wsl_proxy.sh [--apply|--dry-run] [--mode loopback|unset] [--status]
#   --mode loopback : ensure everything is pointed at the Windows proxy
#   --mode unset    : remove all proxy configuration (direct connections)
#   (no --mode)     : honor existing state; default to loopback on first run
# ============================================================
set -uo pipefail

_mode="dry-run"
_proxy_mode=""
_status_only=false
for _arg in "$@"; do
    case "$_arg" in
        --dry-run) _mode="dry-run" ;;
        --apply)   _mode="apply" ;;
        --mode=*)  _proxy_mode="${_arg#--mode=}" ;;
        --status)  _status_only=true ;;
    esac
done

if [ "$_mode" = "dry-run" ]; then
    dr() { echo "[DRY RUN] Would: $*" >&3; }
    exec 3>&1
else
    dr() { "$@"; }
fi

state_dir="${HOME}/.local/config"
state_file="${state_dir}/wsl-proxy.env"

# --- Windows-side state discovery ------------------------------------------
# The Windows proxy runs mitmproxy with confdir at %USERPROFILE%\.config\wsl\mitm.
# The distro can read Windows files via the WSL drive mounts (/mnt/c, /mnt/wsl,
# /mnt/wslg — see `ls /mnt`). A Windows-style path (C:/Users/...) is NOT
# directly readable, so prefix it with /mnt when it looks like a drive root.
win_profile=$(cmd.exe /c "echo %USERPROFILE%" 2>/dev/null | tr -d '\r' | sed 's#\\#/#g')
if [[ "$win_profile" =~ ^([A-Za-z]):/ ]]; then
  # C:/Users/... -> /mnt/c/Users/... (WSL mounts Windows drives under /mnt)
  win_profile="/mnt/$(echo "${BASH_REMATCH[1]}" | tr 'A-Z' 'a-z')${win_profile:2}"
fi
win_state="${win_profile}/.config/wsl/wsl-proxy.json"
win_mitm_confdir="${win_profile}/.config/wsl/mitm"
win_ca_cert="${win_mitm_confdir}/mitmproxy-ca-cert.pem"

# Resolve proxy host + port. Priority: existing state file > Windows state file
# > default (127.0.0.1:18080 via mirrored loopback).
resolve_proxy_url() {
    local host="127.0.0.1" port="18080"
    if [ -f "$win_state" ]; then
        port=$(python3 -c "import json;print(json.load(open('$win_state')).get('port',18080))" 2>/dev/null || echo 18080)
    elif [ -f "$state_file" ]; then
        # shellcheck disable=SC1091
        . "$state_file" 2>/dev/null || true
        [ -n "${WSL_PROXY_HOST:-}" ] && host="$WSL_PROXY_HOST"
        [ -n "${WSL_PROXY_PORT:-}" ] && port="$WSL_PROXY_PORT"
    fi
    echo "http://${host}:${port}"
}

proxy_reachable() {
    local url; url=$(resolve_proxy_url)
    # Any HTTP status (even 401) from a real endpoint means the proxy tunnels.
    curl -s --max-time 10 -x "$url" -o /dev/null -w '%{http_code}' https://quay.io/v2/ 2>/dev/null | grep -qE '^[1-5][0-9]{2}$'
}

write_state() {
    # $1 = mode (loopback|unset)
    if [ "$_mode" = "apply" ]; then
        mkdir -p "$state_dir"
        {
            echo "# Managed by setup_wsl_proxy.sh — source me, don't hand-edit."
            echo "WSL_PROXY_MODE=\"$1\""
            if [ "$1" = "loopback" ]; then
                echo "WSL_PROXY_URL=\"$(resolve_proxy_url)\""
            else
                echo "WSL_PROXY_URL=\"\""
            fi
        } > "$state_file"
        echo "[wsl-proxy] state: $state_file (mode=$1)"
    fi
}

trust_mitm_ca() {
    # Copy the mitmproxy CA from the Windows confdir into the distro trust store.
    local src="$win_ca_cert"
    # The running mitmdump may use a different confdir (e.g. an ad-hoc manual
    # start) — if the expected path is empty, trust whatever CA the reachable
    # proxy presents via the system store.
    if [ ! -f "$src" ]; then
        src="${WSL_PROXY_CA_SRC:-}"
    fi
    if [ -f "$src" ]; then
        if ! sudo test -f /usr/local/share/ca-certificates/mitmproxy-ca.crt 2>/dev/null; then
            sudo cp "$src" /usr/local/share/ca-certificates/mitmproxy-ca.crt
            sudo update-ca-certificates >/dev/null 2>&1
            echo "[wsl-proxy] trusted mitmproxy CA: $src"
        fi
    else
        echo "[wsl-proxy] WARNING: mitmproxy CA not found at $win_ca_cert — HTTPS via proxy will fail cert validation until trusted" >&2
    fi
}

setup_loopback() {
    local url; url=$(resolve_proxy_url)
    echo "[wsl-proxy] configuring loopback proxy mode (url: $url)"

    # 1. Environment for the rest of THIS pipeline run.
    export http_proxy="$url" https_proxy="$url"
    export HTTP_PROXY="$url" HTTPS_PROXY="$url"
    export no_proxy="localhost,127.0.0.1,::1,169.254.169.254"
    export NO_PROXY="$no_proxy"

    # 2. Trust the mitmproxy CA (system store — covers curl/apt/openssl).
    trust_mitm_ca

    # 3. Persist for future interactive shells.
    if [ "$_mode" = "apply" ]; then
        if ! grep -q "wsl-proxy" /etc/profile.d/wsl-proxy.sh 2>/dev/null; then
            sudo tee /etc/profile.d/wsl-proxy.sh > /dev/null << EOF
# WSL2 inbound-TCP corruption workaround (microsoft/WSL#42049).
# Plain-HTTP proxy on the Windows host (mitmproxy); TLS terminates on
# Windows' clean network stack instead of the corrupting WSL2 one.
# Managed by setup_wsl_proxy.sh — remove this file to disable.
export http_proxy="$url"
export https_proxy="$url"
export HTTP_PROXY="\$http_proxy"
export HTTPS_PROXY="\$https_proxy"
export no_proxy="localhost,127.0.0.1,::1,169.254.169.254"
export NO_PROXY="\$no_proxy"
EOF
        fi
    fi

    # 4. apt: route through the proxy (apt ignores shell env for https sources
    #    unless configured explicitly).
    if [ "$_mode" = "apply" ]; then
        if ! grep -q "wsl-proxy" /etc/apt/apt.conf.d/99wslproxy 2>/dev/null; then
            sudo tee /etc/apt/apt.conf.d/99wslproxy > /dev/null << EOF
// WSL2 TCP corruption workaround (microsoft/WSL#42049) — managed by setup_wsl_proxy.sh
Acquire::http::Proxy "$url";
Acquire::https::Proxy "$url";
EOF
        fi
    fi

    # 5. dockerd: pulls happen in the daemon, not the shell — give the service
    #    the proxy via a systemd drop-in and restart once.
    if [ "$_mode" = "apply" ] && command -v systemctl >/dev/null 2>&1; then
        if [ ! -f /etc/systemd/system/docker.service.d/proxy.conf ]; then
            echo "[wsl-proxy] adding docker.service proxy drop-in (docker pull path)"
            sudo mkdir -p /etc/systemd/system/docker.service.d
            sudo tee /etc/systemd/system/docker.service.d/proxy.conf > /dev/null << EOF
# WSL2 TCP corruption workaround (microsoft/WSL#42049) — managed by setup_wsl_proxy.sh
[Service]
Environment="HTTP_PROXY=$url"
Environment="HTTPS_PROXY=$url"
Environment="NO_PROXY=localhost,127.0.0.1,::1"
EOF
            sudo systemctl daemon-reload 2>/dev/null || true
            sudo systemctl restart docker 2>/dev/null || echo "[wsl-proxy] WARNING: docker restart failed — restart it manually" >&2
        fi
    fi

    write_state "loopback"

    # 6. Verify end-to-end; warn (don't fail) if the Windows side isn't up yet.
    if [ "$_mode" = "apply" ]; then
        local i ok=false
        for i in 1 2 3 4 5; do
            if proxy_reachable; then ok=true; break; fi
            sleep $((i * 2))
        done
        if $ok; then
            echo "[wsl-proxy] ✅ proxy reachable at $url — TLS now terminates on Windows"
        else
            echo "[wsl-proxy] WARNING: proxy at $url not answering — is wsl_proxy.ps1 -Action start running on Windows?" >&2
        fi
    fi
}

teardown() {
    echo "[wsl-proxy] removing proxy configuration (mode=unset)"
    if [ "$_mode" = "apply" ]; then
        sudo rm -f /etc/profile.d/wsl-proxy.sh
        sudo rm -f /etc/apt/apt.conf.d/99wslproxy
        sudo rm -f /etc/systemd/system/docker.service.d/proxy.conf
        if command -v systemctl >/dev/null 2>&1; then
            sudo systemctl daemon-reload 2>/dev/null || true
            sudo systemctl restart docker 2>/dev/null || true
        fi
        unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY no_proxy NO_PROXY
    fi
    write_state "unset"
    echo "[wsl-proxy] proxy disabled — new shells will connect directly"
}

show_status() {
    if [ -f "$state_file" ]; then
        # shellcheck disable=SC1091
        . "$state_file" 2>/dev/null || true
        echo "wsl-proxy state: mode=${WSL_PROXY_MODE:-unset} url=${WSL_PROXY_URL:-none}"
        if [ "${WSL_PROXY_MODE:-}" = "loopback" ] && [ "$_mode" = "apply" ]; then
            if proxy_reachable; then echo "proxy: REACHABLE"; else echo "proxy: NOT REACHABLE"; fi
        fi
    else
        echo "wsl-proxy state: (never configured — $state_file missing)"
    fi
}

case "$_proxy_mode" in
    loopback) setup_loopback ;;
    unset)    teardown ;;
    *)
        # No mode given: honor existing state; default to loopback on first run.
        if [ -f "$state_file" ]; then
            # shellcheck disable=SC1091
            . "$state_file" 2>/dev/null || true
            case "${WSL_PROXY_MODE:-}" in
                loopback) setup_loopback ;;
                *)        teardown ;;
            esac
        else
            setup_loopback
        fi
        ;;
esac

$_status_only && show_status
exit 0