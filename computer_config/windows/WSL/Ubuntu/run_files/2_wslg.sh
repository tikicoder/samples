#!/bin/bash

source "${HOME}/.local/python/bin/activate" 

user_name=$(whoami)
user_home="/home/${user_name}"

cat >> "${user_home}/.bashrc_wslg" << 'EOF'
export LC_ALL=C
EOF

sudo chown "${user_name}:${user_name}" "${user_home}/.bashrc_wslg"
sudo chmod 644 "${user_home}/.bashrc_wslg"