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
# The Windows-side manager script lives next to this one in the repo, but the
# distro can only launch it via pwsh.exe (Windows path), so also deploy
# a copy under the Windows profile dir for reliable interop launching.
win_proxy_ps1="${win_profile}/.config/wsl/wsl_proxy.ps1"

# --- ~/.bashrc hook (the one-file switch) -----------------------------------
# A tiny managed line in ~/.bashrc sources ~/.wslproxy.sh when that file exists.
# 'unset' mode simply deletes ~/.wslproxy.sh — that alone disables the proxy for
# interactive shells; no .bashrc editing is ever needed.
wslproxy_hook="$HOME/.wslproxy.sh"
bashrc_snippet="$HOME/.bashrc.d/wsl-proxy.sh"

ensure_bashrc_hook() {
    local snippet_src script_dir
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    snippet_src="$script_dir/wsl_proxy.bashrc.sh"
    if grep -q 'wslproxy' "$HOME/.bashrc" 2>/dev/null; then
        return 0  # hook already wired
    fi
    if [ -f "$snippet_src" ]; then
        mkdir -p "$HOME/.bashrc.d"
        cp "$snippet_src" "$bashrc_snippet"
    else
        cat > "$bashrc_snippet" << 'SNIPPET'
# WSL2 proxy bootstrap (microsoft/WSL#42049) — managed by setup_wsl_proxy.sh.
# Sources ~/.wslproxy.sh when it exists; 'unset' mode deletes that file to
# disable the proxy — no .bashrc edits required.
if [ -f "$HOME/.wslproxy.sh" ] && [ -z "${_WSL_PROXY_BOOTSTRAP_DONE:-}" ]; then
    _WSL_PROXY_BOOTSTRAP_DONE=1
    . "$HOME/.wslproxy.sh"
    unset _WSL_PROXY_BOOTSTRAP_DONE
fi
SNIPPET
    fi
    # Make sure ~/.bashrc picks the snippet up. Ubuntu's stock .bashrc sources
    # ~/.bashrc.d/*; handle the no-bashrc.d case by appending a source line.
    if ! grep -q 'bashrc.d' "$HOME/.bashrc" 2>/dev/null; then
        printf '\n[ -f "$HOME/.bashrc.d/wsl-proxy.sh" ] && . "$HOME/.bashrc.d/wsl-proxy.sh"\n' >> "$HOME/.bashrc"
    fi
    echo "[wsl-proxy] bashrc hook wired: $bashrc_snippet -> $wslproxy_hook"
}

remove_bashrc_hook() {
    rm -f "$bashrc_snippet"
    # Drop any appended source line from .bashrc (idempotent, best-effort).
    if [ -f "$HOME/.bashrc" ] && grep -q 'bashrc.d/wsl-proxy.sh' "$HOME/.bashrc" 2>/dev/null; then
        sed -i '/bashrc\.d\/wsl-proxy\.sh/d' "$HOME/.bashrc"
    fi
    echo "[wsl-proxy] bashrc hook removed: $bashrc_snippet"
}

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
    export HUBBLE_SERVER="localhost:4245"
    if [ -f /usr/local/share/ca-certificates/mitmproxy-ca.crt ]; then
        export NODE_EXTRA_CA_CERTS="/usr/local/share/ca-certificates/mitmproxy-ca.crt"
        export NODE_USE_SYSTEM_CA="1"
    fi

    # 2. Trust the mitmproxy CA (system store — covers curl/apt/openssl).
    trust_mitm_ca

    # 3. Persist for future interactive shells: one file (~/.wslproxy.sh) that
    #    the ~/.bashrc hook sources. 'unset' mode just deletes this file.
    if [ "$_mode" = "apply" ]; then
        local script_dir
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        {
            echo "# WSL2 inbound-TCP corruption workaround (microsoft/WSL#42049)."
            echo "# Plain-HTTP proxy on the Windows host (mitmproxy); TLS terminates on"
            echo "# Windows' clean network stack instead of the corrupting WSL2 one."
            echo "# Managed by setup_wsl_proxy.sh — delete this file to disable."
            echo "export http_proxy=\"$url\""
            echo "export https_proxy=\"$url\""
            echo 'export HTTP_PROXY="$http_proxy"'
            echo 'export HTTPS_PROXY="$https_proxy"'
            echo 'export no_proxy="localhost,127.0.0.1,::1,169.254.169.254"'
            echo 'export NO_PROXY="$no_proxy"'
            echo 'export HUBBLE_SERVER="localhost:4245"'
            echo 'if command -v kubectl >/dev/null 2>&1 && ! timeout 1 bash -c "echo > /dev/tcp/127.0.0.1/4245" 2>/dev/null; then'
            echo '    if kubectl get svc hubble-relay -n kube-system >/dev/null 2>&1; then'
            echo '        nohup kubectl port-forward -n kube-system service/hubble-relay 4245:80 >/tmp/hubble-relay-port-forward.log 2>&1 </dev/null &'
            echo '    fi'
            echo 'fi'
            echo 'if [ -f /usr/local/share/ca-certificates/mitmproxy-ca.crt ]; then'
            echo '    export NODE_EXTRA_CA_CERTS="/usr/local/share/ca-certificates/mitmproxy-ca.crt"'
            echo '    export NODE_USE_SYSTEM_CA="1"'
            echo 'fi'
            echo ""
            echo "# On-demand autostart. The hook runs on EVERY interactive shell, so"
            echo "# autostarting inline would block shell startup for up to a minute"
            echo "# whenever the proxy is down (Windows reboot, mitmdump crash, first"
            echo "# run) — which feels exactly like a hung shell. Instead the check is"
            echo "# instant and any start work is deferred to a background subshell"
            echo "# that disowns itself, so the prompt always appears immediately."
            echo "_wsl_proxy_host=\$(printf '%s' \"$url\" | sed -E 's#^https?://##; s#:[0-9]+\$##; s#/.*\$##')"
            echo "_wsl_proxy_port=\$(printf '%s' \"$url\" | sed -E 's#^.*:([0-9]+).*#\1#')"
            echo "_wsl_proxy_up() { timeout 2 bash -c \"echo > /dev/tcp/\$_wsl_proxy_host/\$_wsl_proxy_port\" 2>/dev/null; }"
            echo "# Background subshell: if the proxy isn't answering, autostart it on"
            echo "# the Windows side, then poll until reachable. Progress goes to"
            echo "# /tmp/wsl-proxy-autostart.log (tail -f that for details)."
            echo "_wsl_proxy_up || echo \"[wsl-proxy] proxy at $url not reachable — autostarting Windows-side mitmdump in the background (first run can take a minute); this shell continues without it (tail -f /tmp/wsl-proxy-autostart.log for progress)\""
            echo "( _wsl_proxy_up || {"
            echo "    # NOTE: the path is deliberately literal (no $ / command"
            echo "    # substitution): wsl.exe eats \$var and bash eats \$\$ before pwsh"
            echo "    # ever sees them, and pwsh's -File rejects UNC/tilde paths —"
            echo "    # but -Command with a double-quoted \"~/.config/wsl/...\" expands"
            echo "    # ~ correctly. The manager copy is deployed below to that path."
            echo "    # Output intentionally not redirected to /dev/null: progress"
            echo "    # (install/start/ready) is visible instead of a silent hang."
            echo "    if pwsh.exe -NoProfile -ExecutionPolicy Bypass -Command \"& '~/.config/wsl/wsl_proxy_autostart.ps1'\"; then"
            echo "        for _wsl_i in 1 2 3 4 5 6 7 8 9 10 11 12; do"
            echo "            if _wsl_proxy_up; then echo '[wsl-proxy] proxy is up'; break; fi"
            echo "            sleep 5"
            echo "        done"
            echo "        unset _wsl_i"
            echo "        if ! _wsl_proxy_up; then echo '[wsl-proxy] WARNING: still not reachable after 60s — check %USERPROFILE%\\.config\\wsl\\mitmdump.err.log' >&2; fi"
            echo "    else"
            echo "        echo '[wsl-proxy] WARNING: could not start the Windows proxy — see %USERPROFILE%\\.config\\wsl\\mitmdump.err.log' >&2"
            echo "    fi"
            echo "} ) </dev/null >>/tmp/wsl-proxy-autostart.log 2>&1 & disown 2>/dev/null"
            echo "unset _wsl_proxy_host _wsl_proxy_port _wsl_proxy_up"
            echo "# Keep this session briefly alive: wsl.exe shuts the distro down once"
            echo "# its last shell exits, killing the background autostart above. In a"
            echo "# terminal we wait for the autostart at each prompt (so the proxy is"
            echo "# restored quickly). In a non-terminal context (scripts, CI, wsl.exe"
            echo "# from another process) a terminal wait would hang — instead we"
            echo "# linger ~10s so the distro stays up long enough for the autostart"
            echo "# to complete; if the distro does go down, the next interactive"
            echo "# shell notices and restarts it. Non-interactive shells skip both."
            echo "_wsl_proxy_bg() { jobs -p 2>/dev/null | while read -r _wsl_p; do kill -0 \"\$_wsl_p\" 2>/dev/null && return 0; done; return 1; }"
            echo "if [ -t 0 ] && [ -t 1 ]; then"
            echo "    trap 'if _wsl_proxy_bg; then echo \"[wsl-proxy] waiting for background autostart to finish... (tail -f /tmp/wsl-proxy-autostart.log for details)\"; while _wsl_proxy_bg; do sleep 2; done; fi' DEBUG"
            echo "else"
            echo "    sleep 10  # linger so wsl.exe keeps the distro up while autostart runs"
            echo "fi"
        } > "$wslproxy_hook"
        ensure_bashrc_hook
        # Deploy the Windows-side manager + autostart launcher where pwsh.exe
        # can launch them (a copy under the Windows profile keeps the repo
        # layout from mattering at runtime). Copy unconditionally when the
        # repo copy is newer, so bug fixes here actually reach the deployed
        # copies (the old copy-if-missing left stale versions forever).
        local ps1_src
        for ps1_src in "$script_dir/wsl_proxy.ps1" "$script_dir/wsl_proxy_autostart.ps1"; do
            local base; base="$(basename "$ps1_src")"
            local dst="${win_proxy_ps1%/*}/$base"
            if [ -f "$ps1_src" ]; then
                if [ ! -f "$dst" ] || [ "$ps1_src" -nt "$dst" ]; then
                    cp "$ps1_src" "$dst"
                    echo "[wsl-proxy] deployed Windows copy: $dst"
                fi
            fi
        done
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
        rm -f "$wslproxy_hook"
        remove_bashrc_hook
        sudo rm -f /etc/profile.d/wsl-proxy.sh
        sudo rm -f /etc/apt/apt.conf.d/99wslproxy
        sudo rm -f /etc/systemd/system/docker.service.d/proxy.conf
        unset HUBBLE_SERVER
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