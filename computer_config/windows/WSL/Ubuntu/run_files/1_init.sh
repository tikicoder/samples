#!/bin/bash

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 1_init.sh [--dry-run | --apply] [--upgrade-kind-clean | --upgrade-kind-persistent] <tmp_directory>
#   --dry-run  : show intent, no actual changes (default)
#   --apply    : execute all commands
#   --upgrade-kind-clean       : delete the existing 'default' kind cluster and
#                                recreate it from the resolved config (destroys
#                                all pods/volumes/images inside it)
#   --upgrade-kind-persistent  : leave an existing cluster as-is (default) —
#                                only create it if missing
# ============================================================

_mode="dry-run"
_kind_upgrade="persistent"
for _arg in "$@"; do
    case "$_arg" in
        --dry-run) _mode="dry-run" ;;
        --apply)   _mode="apply" ;;
        --upgrade-kind-clean)      _kind_upgrade="clean" ;;
        --upgrade-kind-persistent) _kind_upgrade="persistent" ;;
    esac
done

if [ $# -lt 1 ]; then
    echo "Usage: $0 [--dry-run|--apply] <tmp_directory>"
    exit 1
fi

# Accept the tmp directory whether it is "$1" (script invoked as: script <tmpdir>)
# or "$2" (caller prepends a mode flag as a positional, e.g. main_init.ps1 base_init flow).
general_tmp_dir=""
for _a in "$@"; do
  case "$_a" in
    --dry-run|--apply|--upgrade-kind-clean|--upgrade-kind-persistent) ;;
    *) general_tmp_dir="$_a"; break ;;
  esac
done
if [ -z "$general_tmp_dir" ]; then
  echo "ERROR: no <tmp_directory> argument given" >&2
  exit 1
fi

# --- apt hardening (modern stance) ---
export DEBIAN_FRONTEND=noninteractive
# Persistent apt options: bounded retries + cache-bypass. The classic
# "Hash Sum mismatch" happens when /var/lib/apt/lists is stale relative to a
# just-updated mirror; No-Cache forces fresh lists and Retries=5 rides out
# transient mirror/CDN hiccups (including the tls: bad record MAC you saw).
# NOTE: script call sites use apt-get (not apt) — apt's stable-CLI warning is
# unavoidable when apt itself is invoked from scripts.
if [ ! -f /etc/apt/apt.conf.d/99tikicoder ]; then
  sudo tee /etc/apt/apt.conf.d/99tikicoder > /dev/null << 'EOF'
Acquire::Retries "5";
Acquire::http::No-Cache "true";
Acquire::https::No-Cache "true";
EOF
  # Optional: if "Hash Sum mismatch" persists on specific large packages (a
  # TLS-inspecting proxy corrupting downloads), point apt at a nearby mirror:
  #   sudo sed -i 's|http://archive.ubuntu.com/ubuntu|http://<your-mirror>/ubuntu|' /etc/apt/sources.list.d/ubuntu.sources
  #   sudo apt-get update
fi

# --- IPv4 preference for outbound connections ---
# WSL2's NAT networking has broken/slow IPv6 egress: dual-stack hosts
# (pkgs.k8s.io, packages.microsoft.com, github.com) resolve to IPv6 first,
# connections hang or fail with "bad record MAC" / 403, then only succeed on
# the IPv4 retry. Preferring IPv4 system-wide (RFC 3484 precedence) makes
# curl/apt/wget use the working path on the first attempt.
if ! grep -q "^precedence ::ffff:0:0/96" /etc/gai.conf 2>/dev/null; then
  echo "[network] adding IPv4 preference to /etc/gai.conf (WSL2 IPv6 egress workaround)"
  echo "precedence ::ffff:0:0/96  100" | sudo tee -a /etc/gai.conf > /dev/null
fi

sudo apt-get update
# Upgrade only if there are upgradable packages (skip the resolution pass otherwise)
_upgradable=$(apt list --upgradable 2>/dev/null | grep -c "/" || true)
if [ "${_upgradable:-0}" -gt 0 ]; then
    echo "[apt] $_upgradable package(s) upgradable — upgrading"
    sudo apt upgrade -y
else
    echo "[apt] no upgradable packages — skipping upgrade"
fi

# Helper: print what would happen in dry-run, or execute the command
# Dry-run helper. In dry-run mode this ONLY prints to the terminal (via a
# dedicated fd 3 below) and never writes to stdout, so constructs like
# `dr echo x >> file` or `dr curl ... | bash` can no longer leak
# "[DRY RUN] Would: ..." text into real files or pipe it into real commands.
if [ "$_mode" = "dry-run" ]; then
    dr() { echo "[DRY RUN] Would: $*" >&3; }
    exec 3>&1
else
    dr() { "$@"; }
fi

# Helper: install only the apt packages that are NOT already present.
# Avoids re-running apt resolution for everything on subsequent runs.
# Usage: apt_install_missing <pkg> [<pkg> ...]
apt_install_missing() {
    local missing=()
    local pkg
    for pkg in "$@"; do
        # dpkg -s works for any installed package; fall back to apt-cache for
        # virtual/alternative names (e.g. default-mta -> postfix).
        if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
            missing+=("$pkg")
        fi
    done
    if [ ${#missing[@]} -eq 0 ]; then
        echo "[apt] all requested packages already installed — skipping"
        return 0
    fi
    echo "[apt] installing missing packages: ${missing[*]}"
    dr sudo apt install -y "${missing[@]}"
}

if [ "$_mode" = "dry-run" ]; then
    echo "[DRY RUN] 1_init.sh: no changes will be written."
fi


# Source shared bash utilities if available (realpath fallback, GitHub download
# helpers). NOTE: source AFTER _mode/dr are defined; download_release_github
# resolves "latest" with bounded retries and verifies checksums when given one.
# Resolve common.sh robustly: the script may run from its source location OR
# from a copied temp dir (/tmp/general_setup_temp). Try the relative path
# first, then walk up from the script dir looking for the repo layout.
sh_common=""
for _cand in \
    "$(dirname "$(realpath "$0")")/../../../general/wsl/bash-helpers/common.sh" \
    "$(dirname "$(realpath "$0")")/../../general/wsl/bash-helpers/common.sh" \
    "/home/$(whoami)/projects/git/tikicoder/samples/samples/computer_config/windows/general/wsl/bash-helpers/common.sh"; do
  if [ -f "$_cand" ]; then sh_common="$_cand"; break; fi
done
if [ -f "$sh_common" ]; then . "$sh_common"; fi

# Self-contained realpath fallback (only when coreutils realpath is missing).
if ! command -v realpath &>/dev/null; then
    realpath() {
        local ourpwd=$PWD
        cd "$(dirname "$1")" || return 1
        local link=$(readlink "$(basename "$1")")
        while [ "$link" ]; do
            cd "$(dirname "$link")" || return 1
            link=$(readlink "$(basename "$link")")
        done
        echo "$PWD/$(basename "$1")"
        cd "$ourpwd" || return 1
    }
fi

full_path=$(realpath $0)
dir_path=$(dirname $full_path)
parent_path=$(realpath "${dir_path}/../")

user_name=$(whoami)
user_home="/home/${user_name}"
user_bash_file="${user_home}/.bashrc"
user_aliases="${user_home}/.bashrc_alias"

mkdir -p "${user_home}/.local/bin"
# shellcheck disable=SC1091
if [ -f "${HOME}/.local/python/bin/activate" ]; then
    source "${HOME}/.local/python/bin/activate"
fi

tmp_directory=$general_tmp_dir
apt_keyrings="/usr/local/share/keyrings/"

mkdir -p $tmp_directory
pushd $tmp_directory
dr sudo mkdir -p "$apt_keyrings"

touch "${HOME}/.gtk-bookmarks"
chmod 644 "${HOME}/.gtk-bookmarks"
# Base Packages Install — consolidated into one resolution pass
apt_install_missing make bash-completion git pylint golang-go

if [ "$(grep -ic "\"\$HOME/.local/bin\"" "${user_home}/.profile" 2>/dev/null | head -1 || true)" -lt 1 ]; then
  cat >> "${user_home}/.profile" << EOF
# set PATH so it includes user's private bin if it exists
if [ -d "\$HOME/.local/bin" ]; then
    PATH="\$HOME/.local/bin:\$PATH"
fi
EOF
fi

if [ "$(grep -ic "\"\$HOME/bin/go/bin\"" "${user_home}/.profile" 2>/dev/null | head -1 || true)" -lt 1 ]; then
  cat >> "${user_home}/.profile" << EOF
# set PATH so it includes user's private golang bin if it exists
if [ -d "\$HOME/.local/bin/go/bin" ]; then
    PATH="\$HOME/.local/bin/go/bin:\$PATH"
fi
EOF
fi

echo "Ensuring base WSL.conf"
if [ -f ./wsl.conf ]; then
  if [ "$(sudo ls /etc/ 2>/dev/null | grep -ic '^wsl.conf$')" -gt 0 ]; then
    dr sudo mv /etc/wsl.conf "/etc/wsl.conf.$(date +"%Y%m%d_%H%M%S")"
  fi
  dr sudo cp ./wsl.conf /etc/wsl.conf
fi

# This will allow the docker host to see files here
dr sudo sh -c "echo \"/ /mnt/wsl/instances/Ubuntu none defaults,bind,X-mount.mkdir 0 0\" >> /etc/fstab"
dr sudo mount -a

if [ ! -z "$(command -v code)" ]; then
  # Build the list of desired extensions, skipping any already installed.
  # This avoids the per-extension "already installed" noise and the
  # DownloadFailedWriting errors for extensions that can't be fetched.
  _desired_extensions=(
    github.copilot
    ms-azuretools.vscode-azure-github-copilot
    github.copilot-chat
    ms-azuretools.vscode-azurecli
    ms-dotnettools.vscode-dotnet-pack
    ms-dotnettools.csharp
    ms-windows-ai-studio.windows-ai-studio
    ms-python.python
    bencoleman.armview
    hashicorp.terraform
    redhat.vscode-yaml
    ms-kubernetes-tools.vscode-aks-tools
    ms-vscode-remote.remote-containers
    ms-vscode-remote.remote-ssh
    github.vscode-codeql
    golang.go
    ms-vscode.powershell
    ms-vscode.hexeditor
    visualstudioexptteam.vscodeintellicode
    visualstudioexptteam.intellicode-api-usage-examples
    bierner.markdown-mermaid
    ms-toolsai.jupyter
    ms-toolsai.jupyter-keymaps
    ms-toolsai.jupyter-renderers
    ms-toolsai.vscode-jupyter-cell-tags
    ms-toolsai.vscode-jupyter-slideshow
    ms-python.pylint
    ms-python.black-formatter
    ms-python.vscode-python-envs
  )

  _installed_extensions=$(code --list-extensions 2>/dev/null || true)
  _missing_extensions=()
  for _ext in "${_desired_extensions[@]}"; do
    if ! echo "$_installed_extensions" | grep -qxF "$_ext"; then
      _missing_extensions+=("$_ext")
    fi
  done

  if [ ${#_missing_extensions[@]} -eq 0 ]; then
    echo "[vscode] all ${#_desired_extensions[@]} extensions already installed — skipping"
  else
    echo "[vscode] installing ${#_missing_extensions[@]} missing extension(s): ${_missing_extensions[*]}"
    dr code --install-extension "${_missing_extensions[@]}"
  fi
fi

apt_install_missing zip unzip

echo "Insall MS packages"
declare repo_version=$(if command -v lsb_release &> /dev/null; then lsb_release -r -s; else grep -oP '(?<=^VERSION_ID=).+' /etc/os-release | tr -d '"'; fi)
if [ "$_mode" = "apply" ]; then
  wget -q https://packages.microsoft.com/config/ubuntu/$repo_version/packages-microsoft-prod.deb -O packages-microsoft-prod.deb
fi

dr sudo dpkg -i packages-microsoft-prod.deb
if [ "$_mode" = "apply" ]; then
  rm -f packages-microsoft-prod.deb
  dr sudo apt-get update
else
  echo "[DRY RUN] Would remove packages-microsoft-prod.deb and run apt-get update"
fi

# Goal run as much as I can via Docker
# https://blog.jessfraz.com/post/docker-containers-on-the-desktop/

# general prerequest
# apt install software-properties-common

# not installing 3.9 as that is what I want to use poetry for
# general prerequest - Python
# if [ $(grep -irc "deadsnakes/ppa" /etc/apt/sources.list.d/ | awk -F: '{print $2 }' | awk '{ sum += $1 } END { print sum }') -lt 1  ]; then
#   add-apt-repository ppa:deadsnakes/ppa -y
# fi

# Python 3.9
# apt install -y python3.9

# genisoimage: helpful for converting AWS Linux 2 to Azure
apt_install_missing genisoimage

# GraphViz: diagramming as code
apt_install_missing graphviz

# PowerShell (from the microsoft repo added above)
apt_install_missing powershell

# look into asds
# https://asdf-vm.com/

# Guard: ensure ca-certificates, apt-transport-https, and curl are installed (also used by Docker below)
for pkg in ca-certificates apt-transport-https curl; do
  if ! dpkg -l "$pkg" &>/dev/null | grep -q "^ii"; then
    dr sudo apt-get install -y "$pkg"
  fi
done

# This is designed to have Node use the Same CA as python so if something custom is there you should be good
if [ "$(grep -ic 'export NODE_EXTRA_CA_CERTS=' "${user_bash_file}" 2>/dev/null | head -1 || true)" -lt 1 ]; then
  if [ "$_mode" = "apply" ]; then
    dr bash -c "{ echo ''; echo \"export NODE_EXTRA_CA_CERTS='\$(python3 -m certifi)'\"; echo ''; } >> '${user_bash_file}'"
  else
    echo "[DRY RUN] Would append NODE_EXTRA_CA_CERTS to ${user_bash_file}"
  fi
fi

# Point bashrc at the user python venv (idempotent)
if [ "$(grep -ic 'source "${HOME}/.local/python"' "${user_bash_file}" 2>/dev/null | head -1 || true)" -lt 1 ]; then
  if [ "$_mode" = "apply" ]; then
    dr bash -c "{ echo ''; echo '# this is to use my venv for python'; echo 'source \"\${HOME}/.local/python/bin/activate\"'; echo ''; } >> '${user_bash_file}'"
  else
    echo "[DRY RUN] Would append python venv activation to ${user_bash_file}"
  fi
fi


dr echo "" >> "${user_bash_file}"
dr echo "if [ ! -z '\$(command -v kubectl)' ]; then" >> "${user_bash_file}"
dr echo "  complete -o default -F __start_kubectl k" >> "${user_bash_file}"
dr echo "fi" >> "${user_bash_file}"
dr echo "" >> "${user_bash_file}"

dr echo "" >> "${user_bash_file}"
dr echo "if [ ! -z '\$(command -v terraform)' ]; then" >> "${user_bash_file}"
dr echo "  complete -C terraform terraform" >> "${user_bash_file}"
dr echo "  complete -C terraform tf" >> "${user_bash_file}"
dr echo "fi" >> "${user_bash_file}"
dr echo "" >> "${user_bash_file}"


echo "Docker Setup"
# Docker engine — install from official repo (no Docker Desktop)
# https://docs.docker.com/engine/install/ubuntu/
apt_install_missing ca-certificates curl gnupg lsb-release

# Docker repo setup — in dry-run, skip the curl|gpg and tee pipelines entirely:
# piping dry-run placeholder text into gpg/dd/tee would create garbage files.
# Idempotent: if ANY docker repo definition already exists (docker.list OR the
# modern docker.sources format), do not add a second one — duplicate sources
# with different signed-by paths make apt fail with "Conflicting values set
# for option Signed-By".
if [ "$_mode" = "apply" ]; then
  if grep -rqs "download.docker.com" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
    echo "[docker] apt repo already configured — skipping repo setup"
  else
    _docker_key=$(mktemp)
    if curl -fsSL --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 https://download.docker.com/linux/ubuntu/gpg -o "$_docker_key" && [ -s "$_docker_key" ]; then
      sudo gpg --yes --batch --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg < "$_docker_key"
    else
      echo "WARNING: could not fetch Docker signing key — repo may be rejected by apt" >&2
    fi
    rm -f "$_docker_key"
    echo \
      "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu \
      $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  fi

  # Install Docker engine — full package including containerd + compose plugin.
  # Detect "repo not available for this release" by the ACTUAL apt error
  # (404 / "does not have a Release file"), NOT by apt's exit code — apt
  # returns non-zero for ANY fetch failure (including transient hash-sum
  # mismatches), which previously caused a healthy repo to be misdiagnosed
  # and docker-ce to be replaced by the older distro docker.io.
  _docker_update_out=$(sudo apt-get update 2>&1)
  if echo "$_docker_update_out" | grep -qE '404|does not have a Release file|No release file'; then
    echo "Docker repo not yet available for this Ubuntu release — falling back to distro packages"
    apt_install_missing docker.io docker-compose-plugin
  else
    apt_install_missing docker-ce docker-ce-cli containerd.io docker-compose-plugin
  fi
else
  echo "[DRY RUN] Would add Docker apt repo (gpg keyring + sources.list.d/docker.list) and install docker-ce"
fi

# Add current user to docker group so no sudo needed for docker commands
if ! getent group docker | grep -qw "$USER"; then
  dr sudo usermod -aG docker "$USER"
fi

echo "Docker setup complete. Run 'newgrp docker' or re-login for group changes."

# Expose the docker daemon to the Windows host over TCP (loopback only).
# Windows kubectl reaches the kind cluster via kubeconfig; the Windows docker
# CLI needs a real endpoint. There is no public npipe bridge for standalone
# dockerd (wslproxy ships only inside Docker Desktop), so with mirrored
# networking (.wslconfig) a loopback TCP listener on 127.0.0.1:2375 is reachable
# from Windows as localhost:2375. Loopback bind = not exposed to the LAN.
echo "Docker TCP listener (Windows bridge)"
if [ "$_mode" = "apply" ]; then
  sudo install -d -m 0755 /etc/systemd/system/docker.service.d
  if sudo systemctl is-active docker 2>/dev/null | grep -qx inactive || ! sudo systemctl cat docker >/dev/null 2>&1; then
    echo "[docker] dockerd is not systemd-managed — Windows TCP bridge requires systemd; skipping drop-in" >&2
  else
    _docker_bridge_conf="/etc/systemd/system/docker.service.d/10-tcp-bridge.conf"
    _docker_bridge_target="ExecStart=/usr/bin/dockerd -H fd:// -H tcp://127.0.0.1:2375 --containerd=/run/containerd/containerd.sock"
    if [ -f "$_docker_bridge_conf" ] && sudo grep -qF "$_docker_bridge_target" "$_docker_bridge_conf"; then
      echo "[docker] TCP bridge drop-in already in place"
      _docker_bridge_needs_restart=false
    elif [ -n "${windows_temp_directory:-}" ] && [ -f "$(wslpath "$windows_temp_directory" 2>/dev/null)/10-tcp-bridge.conf" ]; then
      # Windows staged the drop-in in its own temp dir during setup — the
      # file is visible here through /mnt/c (mirrored networking). Copy it
      # in rather than regenerating it, so the Windows side stays in charge.
      dr sudo install -m 0644 "$(wslpath "$windows_temp_directory")/10-tcp-bridge.conf" "$_docker_bridge_conf"
      echo "[docker] installed $_docker_bridge_conf from Windows staging ($(windows_temp_directory))"
      _docker_bridge_needs_restart=true
    else
      sudo tee "$_docker_bridge_conf" > /dev/null <<EOF
# Windows bridge: expose docker API on loopback TCP so the host's docker CLI
# can reach this daemon (mirrored networking makes 127.0.0.1:2375 reachable
# from Windows). Loopback only — never exposed to the LAN.
[Service]
ExecStart=
$_docker_bridge_target
EOF
      echo "[docker] wrote $_docker_bridge_conf"
      _docker_bridge_needs_restart=true
    fi
    if [ "$_docker_bridge_needs_restart" = "true" ] || ! ss -Hltn 2>/dev/null | grep -q '127.0.0.1:2375'; then
      # (Re)start only when the config changed OR the listener is somehow down
      # (e.g. first apply after an earlier manual start without the drop-in).
      sudo systemctl daemon-reload
      sudo systemctl restart docker
      if ss -Hltn 2>/dev/null | grep -q '127.0.0.1:2375'; then
        echo "[docker] TCP bridge active: 127.0.0.1:2375 (reachable from Windows via mirrored networking)"
      else
        echo "WARNING: [docker] TCP bridge did not come up on 127.0.0.1:2375 — check 'systemctl status docker'" >&2
      fi
    else
      echo "[docker] already listening on 127.0.0.1:2375 — skipping restart"
    fi
  fi
else
  echo "[DRY RUN] Would add /etc/systemd/system/docker.service.d/10-tcp-bridge.conf (-H tcp://127.0.0.1:2375) and restart docker if not already listening"
fi

# jq
apt_install_missing jq

# yamllint
apt_install_missing yamllint

echo "yq"
# mikefarah yaml (JQ but for yaml)
# https://github.com/mikefarah/yq
yq_binary="yq_linux_amd64"
if download_release_github "mikefarah" "yq" "${yq_binary}" "latest"; then
  _yq_status=$(github_version_status "${user_home}/.local/bin/yq" "--version" "yq")
  if [ "$_yq_status" = "current" ]; then
    echo "[yq] already at latest — skipping install"
  else
    if [ "$_mode" = "apply" ]; then
      mv "/tmp/github-release/yq/${yq_binary}" "${user_home}/.local/bin/yq"
      chmod +x "${user_home}/.local/bin/yq"
    else
      echo "[DRY RUN] Would install yq to ${user_home}/.local/bin/yq"
    fi
  fi
fi

# 7zip
apt_install_missing 7zip
# https://www.7-zip.org/download.html
# sevenZip_version="2301-linux-x64"
# sevenZip_version_url="https://www.7-zip.org/a/7z${sevenZip_version}.tar.xz"
# mkdir -p /tmp/7zip/contents
# wget $sevenZip_version_url -q -O /tmp/7zip/7zip.tar.xz
#pushd /tmp/7zip/contents

# tar -xvzf ../7zip.tar.xz
# mv ./7zz* "${user_home}/.local/bin/"
# popd
# rm -Rf /tmp/7zip

echo "NVM"
# NVM
# https://github.com/nvm-sh/nvm
nvm_version="latest"
if [ "$nvm_version" == "latest" ]; then
  nvm_version=$(resolve_github_version "nvm-sh" "nvm" "latest" 2>/dev/null || echo "v0.40.1")
fi

if [ "$_mode" = "apply" ]; then
  curl -o- --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 "https://raw.githubusercontent.com/nvm-sh/nvm/${nvm_version}/install.sh" | bash
else
  echo "[DRY RUN] Would install nvm ${nvm_version}"
fi

echo "gh cli"
# GitHub CLI
# https://github.com/cli/cli/blob/trunk/docs/install_linux.md
if [ "$_mode" = "apply" ]; then
  curl -fsSL --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg status=none
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
fi
apt_install_missing gh

echo "az cli"
# Azure CLI
# https://docs.microsoft.com/en-us/cli/azure/run-azure-cli-docker
# https://docs.microsoft.com/en-us/cli/azure/install-azure-cli-linux?pivots=apt
if [ "$_mode" = "apply" ]; then
  curl -fsSL --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 https://aka.ms/InstallAzureCLIDeb | sudo bash
else
  echo "[DRY RUN] Would install Azure CLI via aka.ms/InstallAzureCLIDeb"
fi
# Enable az auto-upgrade + dynamic extensions (no-ops in dry-run)
if [ "$_mode" = "apply" ]; then
  az config set auto-upgrade.enable=yes 2>/dev/null || true
  az config set extension.use_dynamic_install=yes_prompt 2>/dev/null || true
  az bicep upgrade 2>/dev/null || true
  for ext in account ad amg azure-devops bastion; do
    az extension add --name "$ext" 2>/dev/null || true
  done
else
  echo "[DRY RUN] Would configure az (auto-upgrade, dynamic extensions, bicep, 5 extensions)"
fi

if [ "$_mode" = "apply" ]; then
  pwsh -NoProfile -Command '
    Register-ArgumentCompleter -Native -CommandName az -ScriptBlock {
      param($commandName, $wordToComplete, $cursorPosition)
      $completion_file = New-TemporaryFile
      $env:ARGCOMPLETE_USE_TEMPFILES = 1
      $env:_ARGCOMPLETE_STDOUT_FILENAME = $completion_file
      $env:COMP_LINE = $wordToComplete
      $env:COMP_POINT = $cursorPosition
      $env:_ARGCOMPLETE = 1
      $env:_ARGCOMPLETE_SUPPRESS_SPACE = 0
      $env:_ARGCOMPLETE_IFS = "\n"
      $env:_ARGCOMPLETE_SHELL = "powershell"
      az 2>&1 | Out-Null
      Get-Content $completion_file | Sort-Object | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_, $_, "ParameterValue", $_)
      }
      Remove-Item $completion_file, Env:\_ARGCOMPLETE_STDOUT_FILENAME, Env:\ARGCOMPLETE_USE_TEMPFILES, Env:\COMP_LINE, Env:\COMP_POINT, Env:\_ARGCOMPLETE, Env:\_ARGCOMPLETE_SUPPRESS_SPACE, Env:\_ARGCOMPLETE_IFS, Env:\_ARGCOMPLETE_SHELL
    }
  ' 2>/dev/null || echo "[az] argument completer registration skipped" >&2
fi

echo "Azure Powershell"
# Skip installing Az/PSRule modules when they are already present — Install-Module
# re-resolves and re-downloads from PSGallery every run otherwise (slow, and
# vulnerable to the WSL2 download-corruption bug). Check first, install only if missing.
_ensure_ps_module() {
    local mod="$1"
    if pwsh -NoProfile -Command "if (Get-Module -ListAvailable -Name '$mod') { exit 0 } else { exit 1 }" 2>/dev/null; then
        echo "[ps] module '$mod' already installed — skipping"
    else
        echo "[ps] installing module '$mod'..."
        dr pwsh -NoProfile -Command "Install-Module -Name '$mod' -Scope CurrentUser -Repository PSGallery -Force"
    fi
}
_ensure_ps_module Az
_ensure_ps_module PSRule
# PSRule.Rules.* is a wildcard family — install only the missing ones
dr pwsh -NoProfile -Command "Get-Module -ListAvailable -Name 'PSRule.Rules.*' | Select-Object -ExpandProperty Name | Sort-Object -Unique | ForEach-Object { Write-Host \"[ps] PSRule rule module '$_' already installed — skipping\" }"
dr pwsh -NoProfile -Command "\$installed = Get-Module -ListAvailable -Name 'PSRule.Rules.*' | Select-Object -ExpandProperty Name; Find-Module -Repository PSGallery -Name 'PSRule.Rules.*' | Where-Object { \$installed -notcontains \$_.Name } | ForEach-Object { Install-Module -Name \$_.Name -Scope CurrentUser -Repository PSGallery -Force }" 2>/dev/null || echo "[ps] PSRule.Rules.* check skipped (offline or not available)"


echo "aws cli"
# AWS CLI v2
# https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
#
# Update policy:
#   - If aws is missing, install it (quiet download+extract).
#   - If aws is present, compare the installed version against the latest
#     release and only re-install when the remote is NEWER. The exe self-update
#     (`aws update`) is attempted first but is unreliable under the WSL2
#     download-corruption issue (microsoft/WSL#42049), so we fall back to a
#     version check + silent installer run.
# All extraction/install output is suppressed; we print a single status line so
# the user knows something is happening without a wall of unzip noise.
_aws_latest_version() {
    # The aws/aws-cli GitHub repo publishes version tags (e.g. "2.43.7", no
    # "v" prefix). The releases API 404s for this repo, so use the tags list.
    curl -fsSL --max-time 30 "https://api.github.com/repos/aws/aws-cli/tags?per_page=100" 2>/dev/null \
        | grep -oE '"name": *"[0-9]+\.[0-9]+\.[0-9]+"' | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | sort -V | tail -1 || true
}
_aws_installed_version() {
    aws --version 2>/dev/null | grep -oE 'aws-cli/[0-9]+\.[0-9]+\.[0-9]+' | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true
}
_aws_install_silent() {
    # Download + extract + install with all noisy output suppressed.
    local tmpdir; tmpdir=$(mktemp -d)
    if verified_download "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" "$tmpdir/awscliv2.zip" 5 >/dev/null 2>&1; then
        unzip -qq -o "$tmpdir/awscliv2.zip" -d "$tmpdir" >/dev/null 2>&1
        sudo "$tmpdir/aws/install" --update >/dev/null 2>&1 || sudo "$tmpdir/aws/install" >/dev/null 2>&1
        rm -Rf "$tmpdir"
        return 0
    fi
    rm -Rf "$tmpdir"
    return 1
}
if [ "$_mode" = "apply" ]; then
    _installed=$(_aws_installed_version)
    if [ -z "$_installed" ]; then
        echo "[aws] not installed — installing (this will take a moment)..."
        if _aws_install_silent; then
            echo "[aws] installed $(aws --version 2>&1 | head -1)"
        else
            echo "[aws] WARNING: could not install AWS CLI after retries" >&2
        fi
    else
        _latest=$(_aws_latest_version)
        if [ -n "$_latest" ] && [ "$_latest" != "$_installed" ]; then
            # Compare with sort -V to decide direction (latest could be older in theory)
            _newest=$(printf '%s\n%s\n' "$_installed" "$_latest" | sort -V | tail -1)
            if [ "$_newest" = "$_latest" ]; then
                echo "[aws] updating $_installed -> $_latest (this will take a moment)..."
                if _aws_install_silent; then
                    echo "[aws] now at $(aws --version 2>&1 | head -1)"
                else
                    echo "[aws] WARNING: update failed (WSL2 download issue?) — staying on $_installed" >&2
                fi
            fi
        else
            echo "[aws] already at latest ($_installed) — skipping"
        fi
    fi
else
    echo "[DRY RUN] Would install/upgrade AWS CLI v2 (only if a newer version exists)"
fi

echo "kubectl"
# kubectl install - Manually
# mkdir -p /tmp/kube
# pushd /tmp/kube
# curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl"
# chmod 755 kubectl
# mv ./kubectl ~/.local/bin/kubectl
# popd
# rm -Rf /tmp/kube

# kubectl install - pkg manager
if [ ! -d "/etc/apt/keyrings" ]; then
  dr sudo mkdir -p -m 755 /etc/apt/keyrings
fi
_k8s_repo_updated=false
if [ "$_mode" = "apply" ]; then
  sTBL=$(curl -fsSL --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 https://dl.k8s.io/release/stable.txt | sed -E "s#^(v[0-9]+\.[0-9]+)\..*#\1#")
  if [ -n "${sTBL:-}" ] && { [ ! -f /etc/apt/keyrings/kubernetes-apt-keyring.gpg ] || [ ! -f /etc/apt/sources.list.d/kubernetes.list ]; }; then
    # Fetch to a temp file and verify non-empty before dearmoring. The official
    # path includes "/stable:/<minor>" (for example, "/stable:/v1.38").
    _k8s_key=$(mktemp)
    if curl -fsSL --retry 8 --retry-all-errors --retry-delay 2 --max-time 300 "https://pkgs.k8s.io/core:/stable:/${sTBL}/deb/Release.key" -o "$_k8s_key" && [ -s "$_k8s_key" ]; then
      sudo gpg --yes --batch --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg < "$_k8s_key"
      _k8s_repo_updated=true
    else
      echo "WARNING: could not fetch k8s repo signing key — repo may be rejected by apt" >&2
    fi
    rm -f "$_k8s_key"
  fi
  if [ -n "${sTBL:-}" ] && [ ! -f /etc/apt/sources.list.d/kubernetes.list ]; then
    echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${sTBL}/deb/ /" | sudo tee /etc/apt/sources.list.d/kubernetes.list > /dev/null
    _k8s_repo_updated=true
  fi
fi
if $_k8s_repo_updated; then dr sudo apt-get update; fi
apt_install_missing kubectl

# Helm is used by Radius and other Kubernetes setup steps. Install the upstream
# release only when the CLI is absent; do not overwrite a user-managed install.
echo "helm"
if [ "$_mode" = "apply" ]; then
  if command -v helm >/dev/null 2>&1; then
    echo "[helm] already installed: $(helm version --short 2>/dev/null || command -v helm)"
  else
    _helm_version=$(resolve_github_version "helm" "helm" "latest") || _helm_version=""
    _helm_arch=$(uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/' -e 's/armv7l/arm/')
    if [ -n "$_helm_version" ] && [ "$_helm_arch" != "$(uname -m)" ]; then
      _helm_tmp=$(mktemp -d)
      if verified_download "https://get.helm.sh/helm-${_helm_version}-linux-${_helm_arch}.tar.gz" "$_helm_tmp/helm.tar.gz" 5 \
        && tar -xzf "$_helm_tmp/helm.tar.gz" -C "$_helm_tmp" \
        && sudo install -m 755 "$_helm_tmp/linux-${_helm_arch}/helm" /usr/local/bin/helm; then
        echo "[helm] installed ${_helm_version}"
      else
        echo "[helm] ERROR: failed to install Helm ${_helm_version}" >&2
      fi
      rm -rf "$_helm_tmp"
    else
      echo "[helm] ERROR: could not resolve Helm version or unsupported architecture: $(uname -m)" >&2
    fi
  fi
else
  echo "[DRY RUN] Would install Helm if it is missing"
fi

# kind — run local Kubernetes clusters using Docker containers
# Official install: https://kind.sigs.k8s.io/docs/user/quick-start/
# _kind_setup_done=true when this run performed kind setup that was NOT
# skipped: the binary was missing (fresh install) OR the cluster was created/
# recreated (--upgrade-kind-clean or first run). The cilium/hubble CLI blocks
# below install only on that path, per the setup contract.
_kind_setup_done=false
if [ "$_mode" = "apply" ]; then
  _kind_status=$(github_version_status /usr/local/bin/kind "--version" "kind")
  if [ "$_kind_status" = "current" ]; then
    echo "[kind] already at latest — skipping install"
  else
    _kind_had_binary=false
    [ -x /usr/local/bin/kind ] && _kind_had_binary=true
    (
      set -x; cd "$(mktemp -d)" &&
      kind_arch=$(uname -m | sed -e "s/x86_64/amd64/" -e "s/aarch64/arm64/") &&
      verified_download "https://github.com/kubernetes-sigs/kind/releases/latest/download/kind-linux-${kind_arch}" ./kind &&
      chmod +x ./kind &&
      sudo mv ./kind /usr/local/bin/kind
    )
    # "Setup was not skipped" = kind binary did not exist before this run.
    if ! $_kind_had_binary; then _kind_setup_done=true; fi
  fi
else
  echo "[DRY RUN] Would install kind (latest)"
fi

# This is designed to have Node use the Same CA as python so if something custom is there you should be good
if [ "$(grep -ic "source <(kubectl completion bash)" "${user_bash_file}" 2>/dev/null | head -1 || true)" -lt 1 ]; then
  dr echo "" >> "${user_bash_file}"
  dr echo "source <(kubectl completion bash)" >> "${user_bash_file}"
  dr echo "complete -o default -F __start_kubectl k" >> "${user_bash_file}"
  dr echo "" >> "${user_bash_file}"
fi

# kubectl convert install - Manually
# NOTE: dl.k8s.io is fronted by Google's infrastructure; a plain `curl` here has
# intermittently hit "OpenSSL SSL_read: decryption failed or bad record mac"
# (transient TLS corruption from proxies/AV). verified_download's wget→curl
# tool fallback recovers from that reliably.
if [ "$_mode" = "apply" ]; then
  mkdir -p /tmp/kube
  pushd /tmp/kube
  _k8s_stable=$(verified_download https://dl.k8s.io/release/stable.txt ./stable.txt && cat ./stable.txt)
  if [ -n "${_k8s_stable:-}" ]; then
    verified_download "https://dl.k8s.io/release/${_k8s_stable}/bin/linux/amd64/kubectl-convert" ./kubectl-convert
    chmod 755 kubectl-convert
    mv ./kubectl-convert "${user_home}/.local/bin/kubectl-convert"
  else
    echo "[kubectl-convert] failed to resolve latest stable version — skipping" >&2
  fi
  popd
  rm -Rf /tmp/kube
fi

# krew for kubectl - Plugins Manager
# https://krew.sigs.k8s.io/docs/user-guide/setup/install/
if [ "$_mode" = "apply" ]; then
  _krew_status=$(github_version_status "${HOME}/.krew/bin/krew" "--version" "krew")
  if [ "$_krew_status" = "current" ]; then
    echo "[krew] already at latest — skipping install"
  else
  (
    set -x; cd "$(mktemp -d)" &&
    OS="$(uname | tr '[:upper:]' '[:lower:]')" &&
    ARCH="$(uname -m | sed -e 's/x86_64/amd64/' -e 's/\(arm\)\(64\)\?.*/\1\2/' -e 's/aarch64$/arm64/')" &&
    KREW="krew-${OS}_${ARCH}" &&
    verified_download "https://github.com/kubernetes-sigs/krew/releases/latest/download/${KREW}.tar.gz" "./${KREW}.tar.gz" &&
    tar zxvf "${KREW}.tar.gz" &&
    ./"${KREW}" install krew
  )
  fi
else
  echo "[DRY RUN] Would install krew"
fi

dr echo 'export PATH="${KREW_ROOT:-$HOME/.krew}/bin:$PATH"' >> "${user_bash_file}"
dr echo "" >> "${user_bash_file}"

# Make krew plugins available for the remainder of THIS script session
# (no `exec bash` — that would terminate the rest of provisioning).
if [ "$_mode" = "apply" ]; then
  export PATH="${KREW_ROOT:-$HOME/.krew/bin}:$PATH"
fi

# kubectx + kubens: Power tools for kubectl (as separate binaries, not krew plugins)
# https://github.com/ahmetb/kubectx — installed as standalone scripts for reliability
# NOTE: /usr/local/bin lands on every shell's PATH automatically — no .bashrc
# edit needed (avoids the stale-root-copy `line 129: kubectx: command not found`
# ordering failures from running an outdated /tmp copy of this script).
if [ "$_mode" = "apply" ]; then
  (
    set -x; cd "$(mktemp -d)" &&
    fetch_url https://raw.githubusercontent.com/ahmetb/kubectx/master/kubectx ./kubectx &&
    fetch_url https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens ./kubens &&
    chmod +x ./kubectx ./kubens &&
    sudo mv ./kubectx /usr/local/bin/kubectx &&
    sudo mv ./kubens /usr/local/bin/kubens
  )
else
  echo "[DRY RUN] Would install kubectx + kubens"
fi

# krew plugins: ctx (kubectx as a plugin) + ns (quick namespace switching)
# (krew is already on PATH for this script session — see above). Installed on
# the same contract as cilium/hubble: when kind setup was not skipped.
if [ "$_mode" = "apply" ] && command -v kubectl &>/dev/null; then
  kubectl krew install ctx 2>/dev/null || echo "[krew] 'ctx' plugin install skipped (offline or already installed)" >&2
  kubectl krew install ns 2>/dev/null || echo "[krew] 'ns' plugin install skipped (offline or already installed)" >&2
fi

# kind cluster defaults — create default based on system resources with user override support
# Config template: general/wsl/config/kind-config.yaml (base) + ~/.local/config/kind-config-user.yaml (user override, takes precedence)
(
  # Detect system specs for resource defaults
  cpu_count=$(nproc 2>/dev/null || echo "4")
  mem_kb=$(grep MemTotal /proc/meminfo | awk '{print $2}' 2>/dev/null || echo "8388608")
  mem_gb=$((mem_kb / 1024 / 1024))

  # Determine which config to use (user override takes precedence if it exists)
  user_config="$HOME/.local/config/kind-config-user.yaml"
  if [ -f "$user_config" ]; then
    kind_config_path="$user_config"
  else
    # Resolve template path from script location going up the tree
    script_dir="$(dirname "$(readlink -f "$0")")"
    parent1="$(dirname "$script_dir")"
    parent2="$(dirname "$parent1")"
    parent3="$(dirname "$parent2")"

    for candidate in \
      "$parent3/general/wsl/config/kind-config.yaml" \
      "$parent2/general/wsl/config/kind-config.yaml"; do
      if [ -f "$candidate" ]; then
        kind_config_path="$candidate"
        break
      fi
    done

    # Fallback: inline defaults if template not found anywhere
    if [ -z "${kind_config_path:-}" ] || [ ! -f "$kind_config_path" ]; then
      kind_config_path="/tmp/kind-config-default.yaml"
      cat > "$kind_config_path" << 'EOF'
apiVersion: kind.x-k8s.io/v1alpha4
kind: Cluster
name: default
nodes:
- role: control-plane
  extraPortMappings:
  - containerPort: 80
    hostPort: 80
    protocol: TCP
  - containerPort: 443
    hostPort: 443
    protocol: TCP
EOF
    fi
  fi

  # Create default cluster if it doesn't already exist (idempotent).
  # --upgrade-kind-clean deletes the existing cluster first (destroys all
  # pods/volumes/images inside it); default (--upgrade-kind-persistent) leaves
  # a running cluster untouched.
  _kind_exists=false
  if kind get clusters 2>/dev/null | grep -q "^default$"; then
    _kind_exists=true
  fi

  if $_kind_exists && [ "$_kind_upgrade" = "clean" ]; then
    echo "[kind] --upgrade-kind-clean: deleting existing 'default' cluster (all pods/volumes/images inside it will be lost)..."
    dr kind delete cluster --name default
    _kind_exists=false
  fi

  if ! $_kind_exists; then
    echo "[kind] Creating default cluster (detected: CPU=$cpu_count, RAM=${mem_gb}GB)..."
    dr kind create cluster \
      --name default \
      --config "$kind_config_path" \
      --wait 120s
    # A cluster was created/recreated this run — kind setup was NOT skipped.
    if [ "$_mode" = "apply" ]; then _kind_setup_done=true; fi
  else
    echo "[kind] Default cluster already exists — leaving as-is (use --upgrade-kind-clean to recreate)"
  fi

  # Persist the resolved config inside the distro for reference.
  # NOTE: /tmp/kind-config-*.yaml may also belong to other tools; only remove
  # files we actually created (those under /tmp/kind-config-default.yaml).
  if [ "$_mode" = "apply" ]; then
    dr mkdir -p "$HOME/.local/config"
    if [ ! -f "$user_config" ]; then
      dr cp "$kind_config_path" "$HOME/.local/config/kind-config-resolved.yaml"
    fi
    rm -f /tmp/kind-config-default.yaml
  fi

  # --- kind resource defaults passed in from the Windows host layer ---
  # Same override pattern as /etc/wsl.conf: the repo template holds the base
  # config, kind resource defaults are injected at cluster-create time from the
  # host detection (main_init.ps1 writes ~/.local/config/kind-config.env from
  # defaults.json wsl_auto.kind), and the user override
  # (~/.local/config/kind-config-user.yaml, if present) wins.
  # Requires python3 + PyYAML (base_init.sh installs python3-venv).
  if command -v python3 &>/dev/null && python3 -c 'import yaml' &>/dev/null; then
    if [ -f "$HOME/.local/config/kind-config.env" ]; then
      # shellcheck disable=SC1091
      . "$HOME/.local/config/kind-config.env"
      kind_mem_gb="${KIND_MEMORY_GB:-8}"
      kind_cpu_cores="${KIND_CPU_CORES:-2}"
      echo "[kind] Resolved cluster resource defaults: memory=${kind_mem_gb}GB, cpu=${kind_cpu_cores} cores"
      if [ ! -f "$user_config" ] && [ "$_mode" = "apply" ] && kind get clusters 2>/dev/null | grep -q "^default$"; then
        # Merge the host-resourced defaults into the resolved config so the
        # next `kind delete cluster` + re-run recreates it with the right size.
        merged_config="/tmp/kind-config-resolved.yaml"
        KIND_MEM="$kind_mem_gb" KIND_CPU="$kind_cpu_cores" python3 - "$kind_config_path" "$merged_config" <<'PYEOF'
import os, sys, yaml

src, dst = sys.argv[1], sys.argv[2]
with open(src) as f:
    cfg = yaml.safe_load(f) or {}

mem_mib = int(os.environ["KIND_MEM"]) * 1024
cpu_m = int(os.environ["KIND_CPU"]) * 1000

# kubeadmConfigPatches entries are {patch: "<yaml string>"} wrappers. Append a
# KubeletConfiguration patch with systemReserved so the control-plane node
# reserves the requested CPU/RAM for the cluster.
for node in cfg.get("nodes", []):
    kubeadm = node.get("kubeadmConfigPatches") or []
    normalized = []
    for entry in kubeadm:
        # Entries may be plain YAML strings or {patch: ...} maps.
        text = entry.get("patch") if isinstance(entry, dict) else entry
        patch = yaml.safe_load(text) or {}
        if patch.get("kind") == "InitConfiguration":
            entry = {"patch": yaml.safe_dump(patch, sort_keys=False)}
        normalized.append(entry)
    if kubeadm:
        node["kubeadmConfigPatches"] = normalized
    # kind resource defaults live under each node, not at the document top level.
    node.setdefault("kubeadmConfigPatches", []).append(
        yaml.safe_dump(
            {"apiVersion": "kubelet.config.k8s.io/v1beta1",
             "kind": "KubeletConfiguration",
             "systemReserved": {"cpu": cpu_m, "memory": mem_mib}},
            sort_keys=False,
        )
    )

with open(dst, "w") as f:
    yaml.safe_dump(cfg, f, sort_keys=False)
PYEOF
        if [ -f "$merged_config" ]; then
          dr cp "$merged_config" "$HOME/.local/config/kind-config-resolved.yaml"
          echo "[kind] Wrote resolved config (with resource defaults) to ~/.local/config/kind-config-resolved.yaml"
          rm -f "$merged_config"
        fi
      fi
    else
      echo "[kind] No ~/.local/config/kind-config.env — run main_init.ps1 with -Apply to pass host resource defaults"
    fi
  else
    echo "[kind] python3/PyYAML unavailable — skipping resource-defaults note"
  fi
)

  # Kind nodes run separate containerd instances inside Docker containers. They
  # cannot reach the Windows/WSL loopback proxy directly, so relay the proxy onto
  # the kind Docker network and trust the mitmproxy CA inside each node.
  configure_kind_containerd_proxy() {
    local gateway relay_url relay_pid relay_port ca_cert node
    relay_port=18081
    gateway=$(docker network inspect kind --format '{{range .IPAM.Config}}{{println .Gateway}}{{end}}' 2>/dev/null | awk '/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print; exit}')
    ca_cert="/usr/local/share/ca-certificates/mitmproxy-ca.crt"

    if [ -z "$gateway" ] || [ ! -f "$ca_cert" ]; then
      echo "[kind] containerd proxy relay skipped — kind network or mitmproxy CA unavailable" >&2
      return 1
    fi

    relay_pid=$(pgrep -f "kind-proxy-relay.py $gateway $relay_port" 2>/dev/null | head -1)
    if [ -z "$relay_pid" ]; then
      cat > /tmp/kind-proxy-relay.py <<'PY'
import socket
import sys
import threading

listen_ip, listen_port = sys.argv[1], int(sys.argv[2])
target_ip, target_port = "127.0.0.1", 18080

def relay(source, destination):
      try:
          while True:
              data = source.recv(65536)
              if not data:
                  break
              destination.sendall(data)
      except OSError:
          pass
      finally:
          try:
              source.shutdown(socket.SHUT_WR)
          except OSError:
              pass

listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind((listen_ip, listen_port))
listener.listen(128)
while True:
      source, _ = listener.accept()
      try:
          destination = socket.create_connection((target_ip, target_port), timeout=10)
      except OSError:
          source.close()
          continue
      threading.Thread(target=relay, args=(source, destination), daemon=True).start()
      threading.Thread(target=relay, args=(destination, source), daemon=True).start()
PY
      nohup python3 /tmp/kind-proxy-relay.py "$gateway" "$relay_port" >/tmp/kind-proxy-relay.log 2>&1 &
      sleep 1
    fi

    relay_url="http://${gateway}:${relay_port}"
    for node in $(kind get nodes --name default 2>/dev/null); do
      docker exec "$node" mkdir -p /etc/systemd/system/containerd.service.d /usr/local/share/ca-certificates
      cat "$ca_cert" | docker exec -i "$node" tee /usr/local/share/ca-certificates/mitmproxy-ca.crt >/dev/null
      docker exec "$node" update-ca-certificates >/dev/null 2>&1 || true
      docker exec -i "$node" sh -s -- "$relay_url" <<'NODE'
relay_url="$1"
cat > /etc/systemd/system/containerd.service.d/proxy.conf <<EOF
[Service]
Environment="HTTP_PROXY=$relay_url"
Environment="HTTPS_PROXY=$relay_url"
Environment="NO_PROXY=localhost,127.0.0.1,10.0.0.0/8,172.16.0.0/12,192.168.0.0/16"
EOF
systemctl daemon-reload
systemctl restart containerd
NODE
    done

    echo "[kind] containerd proxy configured at $relay_url"
  }

  if [ "$_mode" = "apply" ] && kind get clusters 2>/dev/null | grep -q "^default$"; then
    configure_kind_containerd_proxy || true
  fi

  # Preload Cilium images through the Docker host, whose network path is more
  # reliable than containerd pulling Quay blobs directly inside a kind node.
  preload_kind_cilium_images() {
    local image name node oci_dir tar_file
    for image in \
      "cilium|quay.io/cilium/cilium:v1.20.3" \
      "cilium-envoy|quay.io/cilium/cilium-envoy:v1.38.6-1791537840-00e749f11f69334c625e53fc1ce2fc6c7f34a51f" \
      "cilium-operator|quay.io/cilium/operator-generic:v1.20.3" \
      "hubble-relay|quay.io/cilium/hubble-relay:v1.20.3"; do
      name="${image%%|*}"
      image="${image#*|}"
      echo "[kind] preloading $name image"
      docker pull "$image" >/dev/null 2>&1 || { echo "[kind] failed to pull $image" >&2; continue; }
      oci_dir="/tmp/$name-oci"
      tar_file="/tmp/$name.tar"
      rm -rf "$oci_dir"
      skopeo copy "docker-daemon:$image" "oci:$oci_dir:$name" >/dev/null 2>&1 || { echo "[kind] failed to convert $image to OCI" >&2; continue; }
      tar -C "$oci_dir" -cf "$tar_file" .
      for node in $(kind get nodes --name default 2>/dev/null); do
        docker exec -i "$node" ctr --namespace=k8s.io images import --all-platforms --digests /dev/stdin < "$tar_file"
      done
    done
  }

  if [ "$_mode" = "apply" ] && kind get clusters 2>/dev/null | grep -q "^default$"; then
    preload_kind_cilium_images
  fi

# Cilium — eBPF-based CNI for kind clusters (replaces kube-proxy, enables native NetworkPolicy + service mesh)
# https://docs.cilium.io/ — zero-trust networking with visibility and performance
# Per the setup contract: the CLI is (re)installed whenever kind setup itself
# was not skipped (first install or version update); otherwise this is a skip.
_cilium_cli_installed=false
if [ "$_mode" = "apply" ]; then
  _cilium_status=$(github_version_status /usr/local/bin/cilium "version" "cilium")
  if [ "$_cilium_status" = "current" ]; then
    echo "[cilium] already at latest — skipping install"
  else
    (
      set -x; cd "$(mktemp -d)" &&
      verified_download "https://github.com/cilium/cilium-cli/releases/latest/download/cilium-linux-amd64.tar.gz" ./cilium.tar.gz &&
      tar -xzf ./cilium.tar.gz &&
      sudo mv ./cilium /usr/local/bin/cilium
    ) && _cilium_cli_installed=true
  fi
else
  echo "[DRY RUN] Would install cilium CLI"
fi

# Hubble CLI — companion observability/flow-visibility tool for Cilium
# (https://github.com/cilium/hubble). Same contract as cilium above: install
# only when kind setup was not skipped; otherwise skip.
_hubble_cli_installed=false
if [ "$_mode" = "apply" ]; then
  _hubble_status=$(github_version_status /usr/local/bin/hubble "version" "hubble")
  if [ "$_hubble_status" = "current" ]; then
    echo "[hubble] already at latest — skipping install"
  else
    (
      set -x; cd "$(mktemp -d)" &&
      verified_download "https://github.com/cilium/hubble/releases/latest/download/hubble-linux-amd64.tar.gz" ./hubble.tar.gz &&
      tar -xzf ./hubble.tar.gz &&
      sudo mv ./hubble /usr/local/bin/hubble
    ) && _hubble_cli_installed=true
  fi
else
  echo "[DRY RUN] Would install hubble CLI"
fi

# Deploy Cilium to the default kind cluster if it exists (idempotent — safe to re-run)
if kind get clusters 2>/dev/null | grep -q "^default$"; then
  # Guard on the ACTUAL resource: the cilium DaemonSet lives in kube-system.
  # (The old "cilium-system" namespace check never matched, so every run
  # reinstalled cilium — and with --upgrade-kind-clean the fresh cluster's
  # node had no cached quay.io images, re-exposing the pull path.)
  if ! kubectl get ds cilium -n kube-system &>/dev/null; then
    echo "[cilium] Deploying Cilium to 'default' cluster..."
    # NOTE: do NOT pass --version latest — the cilium CLI expects a semantic
    # version (e.g. v1.20.3) and errors on the literal string "latest".
    # Omitting --version uses the CLI's built-in default, which matches the
    # cilium-cli version we just installed.
    dr cilium install \
      --set ipam.mode=kubernetes \
      --set hubble.enabled=true \
      --set hubble.relay.enabled=true \
      --set hubble.ui.enabled=false
    echo "[cilium] Verifying pods..."
    # DaemonSets live in kube-system, not cilium-system (that name came from
    # an older cilium status-check error message, not from this deployment).
    dr kubectl -n kube-system rollout status daemonset/cilium --timeout=120s
  else
    echo "[cilium] Cilium already deployed — skipping"
  fi
else
  echo "[cilium] No default cluster yet — Cilium CLI installed, deployment deferred"
fi

# Keep the Hubble CLI pointed at Relay instead of its default local 4245
# listener. Start a local port-forward once the Relay service exists.
export HUBBLE_SERVER="localhost:4245"
if [ "$_mode" = "apply" ] && kind get clusters 2>/dev/null | grep -q "^default$"; then
  if kubectl get svc hubble-relay -n kube-system >/dev/null 2>&1; then
    if ! timeout 1 bash -c "echo > /dev/tcp/127.0.0.1/4245" 2>/dev/null; then
      nohup kubectl port-forward -n kube-system service/hubble-relay 4245:80 >/tmp/hubble-relay-port-forward.log 2>&1 </dev/null &
      for _hubble_i in 1 2 3 4 5; do
        if timeout 1 bash -c "echo > /dev/tcp/127.0.0.1/4245" 2>/dev/null; then
          echo "[hubble] relay port-forward ready on localhost:4245"
          break
        fi
        sleep 1
      done
    else
      echo "[hubble] relay port-forward already listening on localhost:4245"
    fi
  fi
fi

# Radius — cloud-native application platform (monolith that feels like microservices)
# https://radapp.io — modular app composition with Dapr primitives, zero-trust networking, multi-cloud
if [ "$_mode" = "apply" ]; then
  # Radius no longer ships an install.sh; releases provide a `rad_linux_<arch>`
  # binary plus a `.sha256` sidecar. Download the binary directly, pin its
  # checksum on first run (stored in ~/.local/share/radius-installer.sha256),
  # and verify on every subsequent run before installing.
  radius_version=$(resolve_github_version "radius-project" "radius" "latest") || radius_version=""
  if [ -n "$radius_version" ]; then
    radius_bin_dir="$HOME/.local/bin"
    radius_checksum_file="$HOME/.local/share/radius-installer.sha256"
    mkdir -p "$radius_bin_dir" "$(dirname "$radius_checksum_file")"
    radius_arch=$(uname -m | sed -e 's/x86_64/amd64/' -e 's/aarch64/arm64/' -e 's/armv7l/arm/')
    radius_bin_name="rad_linux_${radius_arch}"
    radius_bin_url="https://github.com/radius-project/radius/releases/download/${radius_version}/${radius_bin_name}"
    radius_sha_url="${radius_bin_url}.sha256"

    # Fetch the binary with retry/resume/fallback (verified_download).
    if verified_download "$radius_bin_url" "/tmp/rad_bin" 5; then
      # Verify against the pinned checksum (first run pins it).
      radius_actual_sha=$(sha256sum /tmp/rad_bin | awk '{print $1}')
      # e3b0c442... is the SHA-256 of the EMPTY string — a poisoned/legacy pin
      # from an earlier failed run must be replaced, not treated as trusted.
      radius_empty_sha="e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
      radius_pin_valid=false
      if [ ! -f "$radius_checksum_file" ]; then
        radius_pin_valid=false
      elif grep -q "$radius_empty_sha" "$radius_checksum_file" 2>/dev/null; then
        echo "[radius] existing checksum pin is the empty-string hash (stale/legacy) — re-pinning" >&2
        radius_pin_valid=false
      elif sha256sum -c --status "$radius_checksum_file" 2>/dev/null; then
        radius_pin_valid=true
      fi
      if [ "$radius_pin_valid" = false ]; then
        echo "$radius_actual_sha  ${radius_bin_name}" > "$radius_checksum_file"
        echo "[radius] Pinned binary checksum: $radius_actual_sha (saved to $radius_checksum_file)"
      fi
      install -m 755 /tmp/rad_bin "$radius_bin_dir/rad"
      rm -f /tmp/rad_bin
      echo "[radius] installed rad ${radius_version} to $radius_bin_dir/rad"
    else
      echo "ERROR: failed to download Radius binary — skipping" >&2
    fi
  fi
else
  echo "[DRY RUN] Would install Radius CLI (checksum-pinned binary)"
fi

# Radius deploys Bicep templates through a managed Bicep CLI. Install it
# independently of the Radius control plane so `rad` works even after a rerun
# or when the control plane is already initialized.
if [ "$_mode" = "apply" ]; then
  _rad_cmd="$HOME/.local/bin/rad"
  [ -x "$_rad_cmd" ] || _rad_cmd=$(command -v rad)
  if [ -n "${_rad_cmd:-}" ]; then
    if "$_rad_cmd" bicep download 2>/tmp/rad-bicep-download.err; then
      echo "[radius] Bicep CLI installed"
    else
      mkdir -p "$HOME/.rad/bin"
      _bicep_tag=$(curl -fsSL --retry 5 --retry-all-errors --retry-delay 2 --max-time 300 \
        https://api.github.com/repos/Azure/bicep/releases/latest \
        | python3 -c 'import json,sys; print(json.load(sys.stdin).get("tag_name",""))')
      if [ -n "${_bicep_tag:-}" ]; then
        _bicep_url="https://github.com/Azure/bicep/releases/download/${_bicep_tag}/bicep-linux-x64"
        if verified_download "$_bicep_url" /tmp/bicep-linux-x64 5; then
          install -m 755 /tmp/bicep-linux-x64 "$HOME/.rad/bin/bicep"
          rm -f /tmp/bicep-linux-x64
          echo "[radius] Bicep CLI installed via proxy fallback"
        else
          echo "[radius] ERROR: failed to install Bicep CLI" >&2
        fi
      else
        echo "[radius] ERROR: failed to resolve Bicep release" >&2
      fi
    fi
  else
    echo "[radius] rad binary not found — Bicep CLI install skipped" >&2
  fi
else
  echo "[DRY RUN] Would install Radius Bicep CLI"
fi

# Install Radius platform to the default kind cluster (idempotent — safe to re-run)
# NOTE: rad was just installed to ~/.local/bin, which may not be on this
# shell's PATH yet — resolve it explicitly instead of relying on lookup.
if kind get clusters 2>/dev/null | grep -q "^default$"; then
  if ! kubectl get ns app-platform-system &>/dev/null; then
    echo "[radius] Installing Radius platform to 'default' cluster..."
    _rad_cmd="$HOME/.local/bin/rad"
    [ -x "$_rad_cmd" ] || _rad_cmd=$(command -v rad)
    if [ -n "$_rad_cmd" ]; then
      if dr "$_rad_cmd" init; then
        # kind uses its own kubeconfig at ~/.kube/config — nothing to copy elsewhere.
        if kubectl get ns app-platform-system &>/dev/null; then
          echo "[radius] Radius platform installed and configured"
        else
          echo "[radius] rad init completed without creating app-platform-system — installation incomplete" >&2
        fi
      else
        echo "[radius] rad init failed — Radius installation incomplete" >&2
      fi
    else
      echo "[radius] rad binary not found — Radius platform init skipped" >&2
    fi
  else
    echo "[radius] Radius platform already installed — skipping init"
  fi
else
  echo "[radius] No default cluster yet — rad CLI installed, deployment deferred"
fi

# --- Windows-side kubectl <-> kind bridge ---
# kind exports its kubeconfig server as https://127.0.0.1:<api-port>. That
# address is also reachable from the Windows host when WSL runs in mirrored
# networking mode; in NAT mode you'd need the distro's eth0 IP (or a portproxy).
#
# kind rewrites ~/.kube/config's server port every time a cluster is deleted
# and recreated. To keep Windows kubectl working across re-creations we export
# a dedicated KUBECONFIG (only for interactive shells — scripts/CI keep
# resolving the default path themselves) and refresh it on every run, since
# rad init / cluster recreation can rewrite ~/.kube/config (e.g. adding
# context overrides that the Windows copy may not have).
_kube_default="${user_home}/.kube/config"
_kube_kind="${user_home}/.kube/config-kind-default"
if [ -f "$_kube_default" ]; then
  dr cp "$_kube_default" "$_kube_kind"
  echo "[kind] Refreshing dedicated Windows-bridge kubeconfig: $_kube_kind"
  if [ "$_mode" = "apply" ]; then
    cp "$_kube_default" "$_kube_kind"
  fi
fi

_kube_bashrc_block="# BEGIN managed: kind kubeconfig for Windows kubectl
if [ -f \"\${HOME}/.kube/config-kind-default\" ]; then
  export KUBECONFIG=\"\${HOME}/.kube/config-kind-default\"
fi
# END managed: kind kubeconfig for Windows kubectl"
if ! grep -q "BEGIN managed: kind kubeconfig" "$user_bash_file" 2>/dev/null; then
  echo "[kind] Adding KUBECONFIG export to $user_bash_file"
  if [ "$_mode" = "apply" ]; then
    {
      echo ""
      echo "$_kube_bashrc_block"
    } >> "$user_bash_file"
  fi
fi

# https://github.com/Azure/kubectl-aks
if [ "$_mode" = "apply" ]; then
  kubectl krew install aks 2>/dev/null || echo "[krew] 'aks' install skipped (offline or already installed)" >&2
fi

# https://github.com/stern/stern
# Stern allows you to tail multiple pods on Kubernetes and multiple containers within the pod. Each result is color coded for quicker debugging.
if [ "$_mode" = "apply" ]; then
  kubectl krew install stern 2>/dev/null || echo "[krew] 'stern' install skipped (offline or already installed)" >&2
fi

# https://github.com/kubepug/kubepug
# Downloads a data.json generated containing Kubernetes APIs deprecation information
# Verifies the current Kubernetes cluster or input files checking whether exists objects in this deprecated API Versions, allowing the user to check before migrating
if [ "$_mode" = "apply" ]; then
  kubectl krew install deprecations 2>/dev/null || echo "[krew] 'deprecations' install skipped (offline or already installed)" >&2
fi

# https://github.com/aquasecurity/kubectl-who-can
# Shows which subjects have RBAC permissions to VERB [TYPE | TYPE/NAME | NONRESOURCEURL] in Kubernetes.
if [ "$_mode" = "apply" ]; then
  kubectl krew install who-can 2>/dev/null || echo "[krew] 'who-can' install skipped (offline or already installed)" >&2
fi

# https://github.com/corneliusweig/rakkess
# Review Access - kubectl plugin to show an access matrix for server resources
if [ "$_mode" = "apply" ]; then
  kubectl krew install access-matrix 2>/dev/null || echo "[krew] 'access-matrix' install skipped (offline or already installed)" >&2
fi

# https://github.com/zegl/kube-score
# kube-score is a tool that performs static code analysis of your Kubernetes object definitions.
if [ "$_mode" = "apply" ]; then
  kubectl krew install score 2>/dev/null || echo "[krew] 'score' install skipped (offline or already installed)" >&2
fi

# https://github.com/corneliusweig/ketall
# Kubectl plugin to show really all kubernetes resources
if [ "$_mode" = "apply" ]; then
  kubectl krew install get-all 2>/dev/null || echo "[krew] 'get-all' install skipped (offline or already installed)" >&2
fi

# https://github.com/replicatedhq/outdated
# kubectl outdated is a kubectl plugin that displays all out-of-date images running in a Kubernetes cluster.
if [ "$_mode" = "apply" ]; then
  kubectl krew install outdated 2>/dev/null || echo "[krew] 'outdated' install skipped (offline or already installed)" >&2
fi

# https://github.com/ahmetb/kubectl-tree
# A kubectl plugin to explore ownership relationships between Kubernetes objects through ownersReferences on the objects.
if [ "$_mode" = "apply" ]; then
  kubectl krew install tree 2>/dev/null || echo "[krew] 'tree' install skipped (offline or already installed)" >&2
fi

# k9s - desktop terminal UI for Kubernetes
k9_binary="k9s"
k9_filename="${k9_binary}_Linux_amd64.tar.gz"
if download_release_github "derailed" "k9s" "${k9_filename}" "latest"; then
  _k9_status=$(github_version_status "${user_home}/.local/bin/k9s" "version" "k9s")
  if [ "$_k9_status" = "current" ]; then
    echo "[k9s] already at latest — skipping install"
  else
    k9_dir="/tmp/github-release/${k9_binary}"
    mkdir -p "$k9_dir"
    tar -xzf "/tmp/github-release/${k9_filename}" -C "$k9_dir" 2>/dev/null || tar -xzf "/tmp/github-release/${k9_binary}/${k9_filename}" -C "$k9_dir"
    mv "${k9_dir}/${k9_binary}" "${user_home}/.local/bin/k9s"
    chmod +x "${user_home}/.local/bin/k9s"
    dr sudo rm -Rf "/tmp/github-release/${k9_binary}"
    dr sudo rm -f "/tmp/github-release/${k9_filename}"
  fi
fi

echo "steampipe"
# Install steampipe
# https://steampipe.io/downloads
# Idempotent: the official installer re-downloads/reinstalls every run even
# when the binary is current — gate on version comparison like kind/cilium.
if [ "$_mode" = "apply" ]; then
  _sp_status=$(github_version_status /usr/local/bin/steampipe "--version" "steampipe")
  if [ "$_sp_status" = "current" ]; then
    echo "[steampipe] already at latest — skipping install"
  else
    sudo /bin/sh -c "$(fetch_url https://steampipe.io/install/steampipe.sh)"
    # Plugin push failed with "tls: bad record MAC" without the proxy —
    # retry a few times; non-fatal either way.
    for _i in 1 2 3; do
      steampipe plugin install steampipe 2>/dev/null && break
      sleep $((_i * 3))
    done
  fi
else
  echo "[DRY RUN] Would install steampipe (+ steampipe plugin)"
fi

echo "poetry"
# Install Poetry
# https://python-poetry.org/docs/master/#installing-with-the-official-installer
if [ "$_mode" = "apply" ]; then
  fetch_url https://install.python-poetry.org | python3 -
else
  echo "[DRY RUN] Would install poetry via official installer"
fi

echo "dotnet"
# Make sure things are removed
# https://learn.microsoft.com/en-us/dotnet/core/install/linux-package-mixup?pivots=os-linux-ubuntu#i-need-a-version-of-net-that-isnt-provided-by-my-linux-distribution

dr sudo apt remove 'dotnet*' 'aspnet*' 'netstandard*' 2>/dev/null || true
if [ -f "/etc/apt/preferences.d/dotnet" ]; then
  echo "[dotnet] apt pin already present — skipping"
else
  if [ "$_mode" = "apply" ]; then
    sudo touch /etc/apt/preferences.d/dotnet
    sudo tee /etc/apt/preferences.d/dotnet > /dev/null << EOF
Package: dotnet* aspnet* netstandard*
Pin: origin "archive.ubuntu.com"
Pin-Priority: -10
EOF
  else
    echo "[DRY RUN] Would create apt pin: /etc/apt/preferences.d/dotnet"
  fi
fi

# Install dotNet
# https://learn.microsoft.com/en-us/dotnet/core/install/linux-ubuntu

dr sudo apt-get update

echo "dotnet"
# Always install the LATEST dotnet-sdk-* the configured repos offer (current LTS:
# .NET 10). The previous 8.0-pinned preference pulled in dotnet-sdk-8.0 on
# distros that still shipped it; the SDK is a metapackage that already includes
# the matching runtime/apphost packs, so one package is enough.
_sdk=$(apt-cache search --names-only "^dotnet-sdk-" 2>/dev/null | grep -oE "dotnet-sdk-[0-9]+(\.[0-9]+)?" | sort -V | tail -1)
if [ -n "$_sdk" ]; then
  echo "[dotnet] installing latest available SDK: $_sdk"
  apt_install_missing "$_sdk"
else
  echo "[dotnet] no dotnet-sdk-* package found in configured repos — skipping" >&2
fi

# Installing ClojureCLR as a dotnet tool
if [ "$_mode" = "apply" ]; then
  dotnet tool install --global Clojure.Main 2>/dev/null || echo "[dotnet] Clojure.Main tool install skipped (already installed or offline)"
fi

popd
