#!/bin/bash
set -euo pipefail

# Grant passwordless sudo to a user, with validation so a bad argument can
# never lock everyone out of sudo on this distro.
# Usage: disable_sudo_pass.sh [username]   (defaults to the current user)

disable_sudo_user=$(whoami)
if [ $# -gt 0 ] && [ -n "${1:-}" ]; then
  disable_sudo_user=$1
fi

# Validate: the target must be an existing user with a safe name.
if ! id "$disable_sudo_user" &>/dev/null; then
  echo "ERROR: user '$disable_sudo_user' does not exist — refusing to write sudoers." >&2
  exit 1
fi
if ! printf '%s' "$disable_sudo_user" | grep -qE '^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$'; then
  echo "ERROR: user name '$disable_sudo_user' contains unsafe characters — refusing to write sudoers." >&2
  exit 1
fi

sudo_file="/etc/sudoers.d/$disable_sudo_user"
echo "$disable_sudo_user ALL=(ALL) NOPASSWD:ALL" | sudo tee "$sudo_file" > /dev/null
sudo chmod 0440 "$sudo_file"

# Verify the sudoers fragment parses; roll back on failure.
if ! sudo visudo -cf "$sudo_file"; then
  echo "ERROR: sudoers validation failed for $sudo_file — rolling back." >&2
  sudo rm -f "$sudo_file"
  exit 1
fi
echo "NOPASSWD sudo granted to '$disable_sudo_user' (validated)."