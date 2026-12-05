#!/bin/bash

# ============================================================
# Dry-run support: default is safe (no changes)
# Usage: bash 1_init.sh [--dry-run | --apply] <tmp_directory>
#   --dry-run  : show intent, no actual changes (default)
#   --apply    : execute all commands
# ============================================================

_mode="dry-run"
for _arg in "$@"; do
    case "$_arg" in
        --dry-run) _mode="dry-run" ;;
        --apply)   _mode="apply" ;;
    esac
done

if [ $# -lt 1 ]; then
    echo "Usage: $0 [--dry-run|--apply] <tmp_directory>"
    exit 1
fi

general_tmp_dir="$1"

# Helper: print what would happen in dry-run, or execute the command
dr() { if [ "$_mode" = "dry-run" ]; then echo "[DRY RUN] Would: $*"; else "$@"; fi }

if [ "$_mode" = "dry-run" ]; then
    echo "[DRY RUN] 1_init.sh: no changes will be written."
fi


# Source shared bash utilities (realpath fallback, download helpers)
sh_common='$(dirname $(realpath $0))/../../../general/wsl/bash-helpers/common.sh'
if [ -f "$sh_common" ]; then . "$sh_common"; fi

if [ ! $(command -v "realpath") ]; then
    realpath() {
    OURPWD=$PWD
    cd "$(dirname "$1")"
    LINK=$(readlink "$(basename "$1")")
    while [ "$LINK" ]; do
        cd "$(dirname "$LINK")"
        LINK=$(readlink "$(basename "$1")")
    done
    REALPATH="$PWD/$(basename "$1")"
    cd "$OURPWD"
    echo "$REALPATH"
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
source "${HOME}/.local/python/bin/activate" 

tmp_directory=$general_tmp_dir
apt_keyrings="/usr/local/share/keyrings/"

mkdir -p $tmp_directory
pushd $tmp_directory
dr sudo mkdir -p "$apt_keyrings"

dr sudo apt update
dr sudo apt upgrade -y

touch "${HOME}/.gtk-bookmarks"
chmod $user_name:$user_name "${HOME}/.gtk-bookmarks"
chmod 644 "${HOME}/.gtk-bookmarks"
# Base Packages Install
dr sudo apt install -y make bash-completion git pylint

echo "Installing GOLANG"
dr sudo apt install -y golang-go

if [ $(grep -ic "\"\$HOME/.local/bin\"" "${user_home}/.profile") -lt 1 ]; then
  cat >> "${user_home}/.profile" << EOF
# set PATH so it includes user's private bin if it exists
if [ -d "\$HOME/.local/bin" ]; then
    PATH="\$HOME/.local/bin:\$PATH"
fi
EOF
fi

if [ $(grep -ic "\"\$HOME/bin/go/bin\"" "${user_home}/.profile") -lt 1 ]; then
  cat >> "${user_home}/.profile" << EOF
# set PATH so it includes user's private golang bin if it exists
if [ -d "\$HOME/.local/bin/go/bin" ]; then
    PATH="\$HOME/.local/bin/go/bin:\$PATH"
fi
EOF
fi

echo "Ensuring base WSL.conf"
if [ -f ./wsl.conf ]; then
  if [ $(sudo ls /etc/ | grep -ic '^wsl.conf$') -gt 0  ]; then
    dr sudo mv /etc/wsl.conf /etc/wsl.conf.$(date +"%Y%m%d_%H%M%S")
  fi
fi
dr sudo cp  ./wsl.conf /etc/wsl.conf

# This will allow the docker host to see files here
dr sudo sh -c "echo \"/ /mnt/wsl/instances/Ubuntu none defaults,bind,X-mount.mkdir 0 0\" >> /etc/fstab"
dr sudo mount -a

if [ ! -z "$(command -v code)" ]; then
  # AI / Copilot
  dr code --install-extension github.copilot
  dr code --install-extension ms-azuretools.vscode-azure-github-copilot
  dr code --install-extension github.copilot-chat

  # Azure CLI
  dr code --install-extension ms-azuretools.vscode-azurecli

  # .NET / C#
  dr code --install-extension ms-dotnettools.vscode-dotnet-pack
  dr code --install-extension ms-dotnettools.csharp

  # AI Toolkit (formerly "AI Toolkit", now Foundry Toolkit)
  dr code --install-extension ms-windows-ai-studio.windows-ai-studio

  # Python
  dr code --install-extension ms-python.python
  # vscode-pylance — removed: bundled into ms-python.python
  # vscode-pytest    — removed: optional bundled component of ms-python.python

  # ARM templates / IaC
  dr code --install-extension bencoleman.armview
  # vscode-bicep     — removed: deprecated, use Bicep CLI or vscode-azureresourcegroups
  dr code --install-extension hashicorp.terraform
  dr code --install-extension redhat.vscode-yaml

  # Kubernetes (legacy tools still maintained)
  dr code --install-extension ms-kubernetes-tools.vscode-aks-tools
  # vscode-kubernetes-tools — removed: legacy, superseded by aka.kubernetes

  # Remote / Containers
  dr code --install-extension ms-vscode-remote.remote-containers
  dr code --install-extension ms-vscode-remote.remote-ssh
  # vscode-containers   — removed: deprecated, merged into remote-containers

  # Security scanning
  dr code --install-extension github.vscode-codeql

  # Language runtimes
  dr code --install-extension golang.go
  dr code --install-extension ms-vscode.powershell

  # Tools / utilities
  dr code --install-extension ms-vscode.hexeditor
  dr code --install-extension visualstudioexptteam.vscodeintellicode
  dr code --install-extension visualstudioexptteam.intellicode-api-usage-examples
  # mermaid extension for Markdown docs (complements GraphViz)
  dr code --install-extension bierner.markdown-mermaid

  # Jupyter suite
  dr code --install-extension ms-toolsai.jupyter
  dr code --install-extension ms-toolsai.jupyter-keymaps
  dr code --install-extension ms-toolsai.jupyter-renderers
  dr code --install-extension ms-toolsai.vscode-jupyter-cell-tags
  dr code --install-extension ms-toolsai.vscode-jupyter-slideshow

  # Python tooling (optional)
  dr code --install-extension ms-python.pylint
  dr code --install-extension ms-python.black-formatter
  dr code --install-extension ms-python.vscode-python-envs
fi

echo "install normal zip/unzip"
# adding the ability to zip/unzip
dr sudo apt-get install -y zip unzip

echo "Insall MS packages"
declare repo_version=$(if command -v lsb_release &> /dev/null; then lsb_release -r -s; else grep -oP '(?<=^VERSION_ID=).+' /etc/os-release | tr -d '"'; fi)
dr wget https://packages.microsoft.com/config/ubuntu/$repo_version/packages-microsoft-prod.deb -O packages-microsoft-prod.deb

dr sudo dpkg -i packages-microsoft-prod.deb
rm packages-microsoft-prod.deb
dr sudo apt-get update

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

echo "install genisoimage"
# Install genisoimage helpful for converting AWS Linux 2 to Azure
dr sudo apt install -y genisoimage

echo "install graphviz"
# GraphViz this is a useful tool for graphing and is used for Diagramming as Code.
# https://graphviz.gitlab.io/download/
dr sudo apt install -y graphviz

echo "install powershell"
dr sudo apt-get install -y powershell

# look into asds
# https://asdf-vm.com/

# Guard: ensure ca-certificates, apt-transport-https, and curl are installed (also used by Docker below)
for pkg in ca-certificates apt-transport-https curl; do
  if ! dpkg -l "$pkg" &>/dev/null | grep -q "^ii"; then
    dr sudo apt-get install -y "$pkg"
  fi
done

# This is designed to have Node use the Same CA as python so if something custom is there you should be good
if [ $(grep -ic "export NODE_EXTRA_CA_CERTS=" "${user_bash_file}" ) -lt 1  ]; then
  dr echo "" >> "${user_bash_file}"
  dr echo "export NODE_EXTRA_CA_CERTS='$(python3 -m certifi)'" >> "${user_bash_file}"
  dr echo "" >> "${user_bash_file}"
fi

# This is designed to have Node use the Same CA as python so if something custom is there you should be good
if [ $(grep -ic "source "\${HOME}/.local/python"" "${user_bash_file}" ) -lt 1  ]; then
  dr echo "" >> "${user_bash_file}"
  dr echo "# this is to use my venv for python" >> "${user_bash_file}"
  dr echo "source \"\${HOME}/.local/python/bin/activate\""  >> "${user_bash_file}"
  dr echo "" >> "${user_bash_file}"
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
dr sudo apt-get -y install \
  ca-certificates \
  curl \
  gnupg \
  lsb-release

dr curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --yes --dearmor -o /usr/share/keyrings/docker-archive-keyring.gpg
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/docker-archive-keyring.gpg] https://download.docker.com/linux/ubuntu \
  $(lsb_release -cs) stable" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null

# Install Docker engine — full package including containerd + compose plugin
apt-get update -y 2>/dev/null || {
  echo "Docker repo not yet available for this Ubuntu release — falling back to distro packages"
  dr sudo apt-get -y install docker.io docker-compose-plugin
  exit 0
}
dr sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin

# Add current user to docker group so no sudo needed for docker commands
if ! getent group docker | grep -qw "$USER"; then
  dr sudo usermod -aG docker $USER
fi

echo "Docker setup complete. Run 'newgrp docker' or re-login for group changes."

echo "JQ"
# JQ
# https://hub.docker.com/r/stedolan/jq
dr sudo apt install -y jq

echo "yamllint"
# yamllint
# https://github.com/adrienverge/yamllint
dr sudo apt-get install -y yamllint

echo "yq"
# mikefarah yaml (JQ but for yaml)
# https://github.com/mikefarah/yq
yq_version="latest"
yq_version=$(echo "${yq_version}" | tr '[:upper:]' '[:lower:]')
yq_binary="yq_linux_amd64"
download_release_github "mikefarah" "yq" "${yq_binary}" "${yq_version}"
# if [ $yq_version == "latest" ]; then
#   yq_version=$(curl -s https://api.github.com/repos/mikefarah/yq/releases/latest | jq -r '.tag_name')
# fi

# if [ -f "${user_home}/.local/bin/yq" ]; then
#   rm -f "${user_home}/.local/bin/yq"
# fi
# wget https://github.com/mikefarah/yq/releases/download/${yq_version}/yq_linux_amd64 -q -O ~/.local/bin/yq

mv "/tmp/github-release/yq/${yq_binary}" ~/.local/bin/yq
chmod +x ~/.local/bin/yq
dr sudo chown $user_name:$user_name

echo "7zip"
dr sudo apt install 7zip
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
nvm_version=$(echo "${nvm_version}" | tr '[:upper:]' '[:lower:]')
if [ $nvm_version == "latest" ]; then
  nvm_version=$(curl -s https://api.github.com/repos/nvm-sh/nvm/releases/latest | jq -r '.tag_name')
fi

dr curl -o- "https://raw.githubusercontent.com/nvm-sh/nvm/${nvm_version}/install.sh" | bash

echo "gh cli"
# GitHub CLI
# https://github.com/cli/cli/blob/trunk/docs/install_linux.md
dr curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo dd of=/usr/share/keyrings/githubcli-archive-keyring.gpg
dr echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" | sudo tee /etc/apt/sources.list.d/github-cli.list > /dev/null
dr sudo apt update -y
dr sudo apt install -y gh

echo "az cli"
# Azure CLI
# https://docs.microsoft.com/en-us/cli/azure/run-azure-cli-docker
# https://docs.microsoft.com/en-us/cli/azure/install-azure-cli-linux?pivots=apt
dr curl -sL https://aka.ms/InstallAzureCLIDeb | sudo bash
# Enables Auto Upgrade w/Prompt
# https://docs.microsoft.com/en-us/cli/azure/update-azure-cli
az config set auto-upgrade.enable=yes

# Install extensions automatically w/Prompt
# https://docs.microsoft.com/en-us/cli/azure/azure-cli-extensions-overview
az config set extension.use_dynamic_install=yes_prompt

# this will install and upgrade az bicep
dr az bicep upgrade

# Without Prompt
# az config set extension.use_dynamic_install=yes_without_prompt

# az CLI Extensions
dr az extension add --name account
dr az extension add --name ad
dr az extension add --name amg
dr az extension add --name azure-devops
dr az extension add --name bastion

pwsh -c {
  Register-ArgumentCompleter -Native -CommandName az -ScriptBlock {
    param($commandName, $wordToComplete, $cursorPosition)
    $completion_file = New-TemporaryFile
    $env:ARGCOMPLETE_USE_TEMPFILES = 1
    $env:_ARGCOMPLETE_STDOUT_FILENAME = $completion_file
    $env:COMP_LINE = $wordToComplete
    $env:COMP_POINT = $cursorPosition
    $env:_ARGCOMPLETE = 1
    $env:_ARGCOMPLETE_SUPPRESS_SPACE = 0
    $env:_ARGCOMPLETE_IFS = "\`n"
    $env:_ARGCOMPLETE_SHELL = 'powershell'
    az 2>&1 | Out-Null
    Get-Content $completion_file | Sort-Object | ForEach-Object {
      [System.Management.Automation.CompletionResult]::new($_, $_, "ParameterValue", $_)
    }
    Remove-Item $completion_file, Env:\_ARGCOMPLETE_STDOUT_FILENAME, Env:\ARGCOMPLETE_USE_TEMPFILES, Env:\COMP_LINE, Env:\COMP_POINT, Env:\_ARGCOMPLETE, Env:\_ARGCOMPLETE_SUPPRESS_SPACE, Env:\_ARGCOMPLETE_IFS, Env:\_ARGCOMPLETE_SHELL
  }
}

echo "Azure Powershell"
dr pwsh -Command Install-Module -Name Az -Scope CurrentUser -Repository PSGallery -Force

dr pwsh -Command Install-Module -Name PSRule -Scope CurrentUser -Repository PSGallery -Force
dr pwsh -Command "Find-Module -Repository PSGallery -Name 'PSRule.Rules.*' | ForEach-Object{ Install-Module -Name \$_.Name -Scope CurrentUser -Repository PSGallery -Force}"


echo "aws cli"
# AWS CLI
# https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html
# https://docs.aws.amazon.com/cli/latest/userguide/install-cliv2-docker.html
mkdir -p /tmp/aws
pushd /tmp/aws
dr curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o "awscliv2.zip"
dr unzip awscliv2.zip
dr sudo ./aws/install
popd
rm -Rf /tmp/aws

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
dr sudo apt-get install -y apt-transport-https ca-certificates curl
if [ ! -d "/etc/apt/keyrings" ]; then
  dr sudo mkdir -p -m 755 /etc/apt/keyrings
fi
dr curl -fsSL https://pkgs.k8s.io/core:/stable:/v1.29/deb/Release.key | sudo gpg --dearmor -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
echo 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/v1.29/deb/ /' | sudo tee /etc/apt/sources.list.d/kubernetes.list

dr sudo apt-get update
dr sudo apt-get install -y kubectl

# kind — run local Kubernetes clusters using Docker containers
# Official install: https://kind.sigs.k8s.io/docs/user/quick-start/
(
  set -x; cd "$(mktemp -d)" &&
  curl -Lo ./kind https://kind.sigs.k8s.io/dl/v0.25.0/kind-linux-$(uname -m) &&
  chmod +x ./kind &&
  dr sudo mv ./kind /usr/local/bin/kind
)

# This is designed to have Node use the Same CA as python so if something custom is there you should be good
if [ $(grep -ic "source <(kubectl completion bash)" "${user_bash_file}" ) -lt 1  ]; then
  dr echo "" >> "${user_bash_file}"
  dr echo "source <(kubectl completion bash)" >> "${user_bash_file}"
  dr echo "complete -o default -F __start_kubectl k" >> "${user_bash_file}"
  dr echo "" >> "${user_bash_file}"
fi

# kubectl convert install - Manually
mkdir -p /tmp/kube
pushd /tmp/kube
dr curl -LO "https://dl.k8s.io/release/$(curl -L -s https://dl.k8s.io/release/stable.txt)/bin/linux/amd64/kubectl-convert"
chmod 755 kubectl-convert
mv ./kubectl-convert ~/.local/bin/kubectl-convert
popd
rm -Rf /tmp/kube

# krew for kubectl - Plugins Manager
# https://krew.sigs.k8s.io/docs/user-guide/setup/install/
(
  set -x; cd "$(mktemp -d)" &&
  OS="$(uname | tr '[:upper:]' '[:lower:]')" &&
  ARCH="$(uname -m | sed -e 's/x86_64/amd64/' -e 's/\(arm\)\(64\)\?.*/\1\2/' -e 's/aarch64$/arm64/')" &&
  KREW="krew-${OS}_${ARCH}" &&
  curl -fsSLO "https://github.com/kubernetes-sigs/krew/releases/latest/download/${KREW}.tar.gz" &&
  tar zxvf "${KREW}.tar.gz" &&
  ./"${KREW}" install krew
)

dr echo 'export PATH="${KREW_ROOT:-$HOME/.krew}/bin:$PATH"' >> "${user_bash_file}"
dr echo "" >> "${user_bash_file}"


# attempting to refresh bash after krew install
exec bash 2>/dev/null || true
if [ "$_mode" = "apply" ]; then
  # Refresh bash to pick up krew plugins
  exec bash
fi

# kubectx + kubens: Power tools for kubectl (as separate binaries, not krew plugins)
# https://github.com/ahmetb/kubectx — installed as standalone scripts for reliability
(
  set -x; cd "$(mktemp -d)" &&
  dr curl -Lo ./kubectx https://raw.githubusercontent.com/ahmetb/kubectx/master/kubectx &&
  dr curl -Lo ./kubens https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens &&
  dr chmod +x ./kubectx ./kubens &&
  dr sudo mv ./kubectx /usr/local/bin/kubectx &&
  dr sudo mv ./kubens /usr/local/bin/kubens
)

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

  # Create default cluster if it doesn't already exist (idempotent)
  if ! kind get clusters 2>/dev/null | grep -q "^default$"; then
    echo "[kind] Creating default cluster (detected: CPU=$cpu_count, RAM=${mem_gb}GB)..."
    dr kind create cluster \
      --name default \
      --config "$kind_config_path" \
      --wait 120
  else
    echo "[kind] Default cluster already exists — skipping creation"
  fi

  rm -f /tmp/kind-config-*.yaml
)

# Cilium — eBPF-based CNI for kind clusters (replaces kube-proxy, enables native NetworkPolicy + service mesh)
# https://docs.cilium.io/ — zero-trust networking with visibility and performance
(
  set -x; cd "$(mktemp -d)" &&
  dr curl -Lo ./cilium.tar.gz https://github.com/cilium/cilium-cli/releases/latest/download/cilium-linux-amd64.tar.gz &&
  dr tar -xzf ./cilium.tar.gz &&
  dr sudo mv ./cilium /usr/local/bin/cilium
)

# Deploy Cilium to the default kind cluster if it exists (idempotent — safe to re-run)
if kind get clusters 2>/dev/null | grep -q "^default$"; then
  if ! kubectl get ns cilium-system &>/dev/null; then
    echo "[cilium] Deploying Cilium to 'default' cluster..."
    dr cilium install --version latest --set ipam.mode=kubernetes
    echo "[cilium] Verifying pods..."
    dr kubectl -n cilium-system rollout status daemonset/cilium --timeout=120s
  else
    echo "[cilium] Cilium already deployed — skipping"
  fi
else
  echo "[cilium] No default cluster yet — Cilium CLI installed, deployment deferred"
fi

# Radius — cloud-native application platform (monolith that feels like microservices)
# https://radapp.io — modular app composition with Dapr primitives, zero-trust networking, multi-cloud
(
  set -x; cd "$(mktemp -d)" &&
  dr curl -fsSL https://github.com/radius-project/radius/releases/latest/download/install.sh | bash &&
  # Move rad CLI to /usr/local/bin if it landed in a different spot
  dr sudo mv ~/.radius/bin/rad /usr/local/bin/rad 2>/dev/null || \
  dr sudo cp ./rad /usr/local/bin/rad 2>/dev/null || true
)

# Install Radius platform to the default kind cluster (idempotent — safe to re-run)
if kind get clusters 2>/dev/null | grep -q "^default$"; then
  if ! kubectl get ns app-platform-system &>/dev/null; then
    echo "[radius] Installing Radius platform to 'default' cluster..."
    dr rad init --wait
    # Set up default kubeconfig context for local dev
    export KUBECONFIG="$HOME/.kube/config"
    dr sudo cp "$KUBECONFIG" /etc/rancher/k3s/k3s.yaml 2>/dev/null || true
    echo "[radius] Radius platform installed and configured"
  else
    echo "[radius] Radius platform already installed — skipping init"
  fi
else
  echo "[radius] No default cluster yet — rad CLI installed, deployment deferred"
fi

# https://github.com/Azure/kubectl-aks
kubectl krew install aks

# https://github.com/stern/stern
# Stern allows you to tail multiple pods on Kubernetes and multiple containers within the pod. Each result is color coded for quicker debugging.
kubectl krew install stern

# https://github.com/kubepug/kubepug
# Downloads a data.json generated containing Kubernetes APIs deprecation information
# Verifies the current Kubernetes cluster or input files checking whether exists objects in this deprecated API Versions, allowing the user to check before migrating
kubectl krew install deprecations

# https://github.com/aquasecurity/kubectl-who-can
# Shows which subjects have RBAC permissions to VERB [TYPE | TYPE/NAME | NONRESOURCEURL] in Kubernetes.
kubectl krew install who-can

# https://github.com/corneliusweig/rakkess
# Review Access - kubectl plugin to show an access matrix for server resources
kubectl krew install access-matrix

# https://github.com/zegl/kube-score
# kube-score is a tool that performs static code analysis of your Kubernetes object definitions.
kubectl krew install score

# https://github.com/corneliusweig/ketall
# Kubectl plugin to show really all kubernetes resources
kubectl krew install get-all

# https://github.com/replicatedhq/outdated
# kubectl outdated is a kubectl plugin that displays all out-of-date images running in a Kubernetes cluster.
kubectl krew install outdated

# https://github.com/ahmetb/kubectl-tree
# A kubectl plugin to explore ownership relationships between Kubernetes objects through ownersReferences on the objects.
kubectl krew install tree

# k9s - desktop terminal UI for Kubernetes
k9_version="latest"
k9_version=$(echo "${k9_version}" | tr '[:upper:]' '[:lower:]')
k9_binary="k9s"
k9_filename="${k9_binary}_Linux_amd64.tar.gz"
download_release_github "derailed" "k9s" "${k9_filename}" "${k9_version}"

mkdir -p "/tmp/github-release/${k9_binary}"
pushd "/tmp/github-release/${k9_binary}"
tar -xzf ../$k9_filename
mv "./${k9_binary}" ~/.local/bin/k9s
chmod +x ~/.local/bin/k9s
popd
dr sudo rm -Rf "/tmp/github-release/${k9_binary}"
dr sudo rm -f "/tmp/github-release/${k9_filename}"

echo "steampipe"
# Install steampipe
# https://steampipe.io/downloads
dr sudo /bin/sh -c "$(curl -fsSL https://raw.githubusercontent.com/turbot/steampipe/main/install.sh)"
steampipe plugin install steampipe

echo "poetry"
# Install Poetry
# https://python-poetry.org/docs/master/#installing-with-the-official-installer
dr curl -sSL https://install.python-poetry.org | python3 -

echo "dotnet"
# Make sure things are removed
# https://learn.microsoft.com/en-us/dotnet/core/install/linux-package-mixup?pivots=os-linux-ubuntu#i-need-a-version-of-net-that-isnt-provided-by-my-linux-distribution

dr sudo apt remove 'dotnet*' 'aspnet*' 'netstandard*' 2>/dev/null || true
if [ ! -f "/etc/apt/preferences.d/dotnet" ]; then
  dr sudo touch /etc/apt/preferences.d/dotnet
fi

dr sudo tee /etc/apt/preferences.d/dotnet << EOF
Package: dotnet* aspnet* netstandard*
Pin: origin "archive.ubuntu.com"
Pin-Priority: -10
EOF

# Install dotNet
# https://learn.microsoft.com/en-us/dotnet/core/install/linux-ubuntu

dr sudo apt-get update;

echo "dotNet 8 (current LTS)"
# .NET 6 expired Dec 2024 — no patches
# .NET 7 expired May 2025 — no patches
dr sudo apt-get install -y dotnet-sdk-8.0
dr sudo apt-get install -y aspnetcore-runtime-8.0 dotnet-runtime-8.0

# Installing ClojureCLR as a dotnet tool
dotnet tool install --global Clojure.Main

popd

# --- Ollama alias (Windows host path) ---
ollama_path="/mnt/c/Users/$USER/AppData/Local/Programs/Ollama/ollama.exe"
if [ -f "$ollama_path" ] && ! grep -q "^alias ollama=" "${user_aliases}" 2>/dev/null; then
  dr echo "" >> "${user_aliases}"
  dr echo "alias ollama='${ollama_path}'" >> "${user_aliases}"
  echo "Ollama alias added to ${user_aliases}"
fi
