#!/bin/bash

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
user_aliases="${user_home}/.bashrc_alias"

mkdir -p "${user_home}/.local/bin"
source "${HOME}/.local/python/bin/activate" 

tmp_directory=$1

# Docker group ID for adding user to docker group
docker_groupid=$(grep '^docker:' /etc/group | cut -d: -f3 || echo "")

mkdir -p $tmp_directory
pushd $tmp_directory

if [ ! -f "${user_aliases}" ]; then
  touch "${user_aliases}"
fi

if [ $(grep -ic "bashrc_extra_FILES=" "${user_home}/.bashrc" ) -lt 1  ]; then
  echo "" >> "${user_home}/.bashrc"
  cat >> "${user_home}/.bashrc" << EOF
bashrc_extra_FILES="\${HOME}/.bashrc_*";
for bashrc_extra in \$bashrc_extra_FILES; do
   . "\$bashrc_extra"
done;
EOF
fi

# Allow GITHUB_USERNAME to be overridden (defaults to tikicoder)
github_user="${GITHUB_USERNAME:-tikicoder}"

if [ ! $(command -v "gh") ]; then
  if [ $(grep -ic "alias ghtikiauth='gh auth switch -u ${github_user};gh auth setup-git'" "${user_aliases}" ) -lt 1  ]; then
    echo "alias ghtikiauth='gh auth switch -u ${github_user};gh auth setup-git'" >> "${user_aliases}"
    echo "alias gittikiauth=ghtikiauth" >> "${user_aliases}"
  fi
  if [ $(grep -ic "alias ghtiki='gh auth switch -u ${github_user};gh auth setup-git;gh'" "${user_aliases}" ) -lt 1  ]; then
    echo "alias ghtiki='gh auth switch -u ${github_user};gh auth setup-git;gh'" >> "${user_aliases}"
  fi
  if [ $(grep -ic "alias gittiki='gh auth switch -u ${github_user};gh auth setup-git;git'" "${user_aliases}" ) -lt 1  ]; then
    echo "alias gittiki='gh auth switch -u ${github_user};gh auth setup-git;git'" >> "${user_aliases}"
  fi
fi


if [ ! $(command -v "terraform") ]; then
  if [ $(grep -ic "alias tf=terraform" "${user_aliases}" ) -lt 1  ]; then
    echo "alias tf=terraform" >> "${user_aliases}"
  fi
fi
if [ ! $(command -v "kubectl") ]; then
  if [ $(grep -ic "alias k=kubectl" "${user_aliases}" ) -lt 1  ]; then
    echo "alias k=kubectl" >> "${user_aliases}"
  fi
fi
if [ ! $(command -v "microsoft-edge") ]; then
  if [ $(grep -ic "ie-edge=" "${user_aliases}" ) -lt 1  ]; then
    echo "alias ie-edge='2>/dev/null 1>&2 microsoft-edge --enable-unsafe-swiftshader &'" >> "${user_aliases}"
  fi
fi
if [ ! $(command -v "google-chrome") ]; then
  if [ $(grep -ic "chrome-google=" "${user_aliases}" ) -lt 1  ]; then
    echo "alias chrome-google='2>/dev/null 1>&2 google-chrome --disable-gpu &'" >> "${user_aliases}"
  fi
fi
echo "" >> "${user_aliases}"

. "$user_home/.bashrc"
. "$user_home/.bashrc_alias"

az --version
aws --version


popd

