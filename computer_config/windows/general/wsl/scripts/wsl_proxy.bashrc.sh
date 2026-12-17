# WSL2 inbound-TCP corruption workaround (microsoft/WSL#42049) — managed snippet.
# Installed into ~/.bashrc.d/ (or appended to ~/.bashrc) by setup_wsl_proxy.sh.
#
# All proxy behavior lives in ~/.wslproxy.sh (generated on each proxy setup run):
#   * it exports the proxy env vars and, if the Windows-side mitmproxy is not
#     listening, starts it on demand
#   * 'unset' mode deletes ~/.wslproxy.sh — nothing else needs cleaning up
if [ -f "$HOME/.wslproxy.sh" ] && [ -z "${_WSL_PROXY_BOOTSTRAP_DONE:-}" ]; then
    _WSL_PROXY_BOOTSTRAP_DONE=1
    . "$HOME/.wslproxy.sh"
    unset _WSL_PROXY_BOOTSTRAP_DONE
fi
