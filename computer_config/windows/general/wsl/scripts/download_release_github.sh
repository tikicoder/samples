#!/bin/bash
set -euo pipefail

# Download a file from a GitHub release.
# Usage: download_release_github.sh <repo_owner> <repo> <file_name> [version] [checksum_file]
#   version: "latest" (default) or an explicit tag
#   checksum_file: optional release asset used for sha256 verification

repo_owner=$1
repo=$2
file_name=$3
version="latest"
checksum_file=""
if [ $# -gt 3 ]; then
  version=$4
  version=$(echo "${version}" | tr '[:upper:]' '[:lower:]')
fi
if [ $# -gt 4 ]; then
  checksum_file=$5
fi

save_location="/tmp/github-release/${repo}"
mkdir -p "$save_location"

# Resolve "latest" with bounded retries and an API-independent fallback —
# never proceed with null/empty.
if [ "$version" == "latest" ]; then
  version=""
  attempt=0
  max_attempts=3
  while [ $attempt -lt $max_attempts ]; do
    if curl --retry 3 --max-time 300 -fsSL "https://api.github.com/repos/${repo_owner}/${repo}/releases/latest" -o "$save_location/latest.json" 2>/dev/null; then
      version=$(jq -r '.tag_name // empty' "$save_location/latest.json" 2>/dev/null || true)
    fi
    if [ -z "$version" ] || [ "$version" == "null" ]; then
      # Fallback: the /releases/latest page redirects to the tag URL
      # (not rate-limited like api.github.com).
      version=$(curl --retry 3 --max-time 300 -fsSL -o /dev/null -w '%{url_effective}' \
        "https://github.com/${repo_owner}/${repo}/releases/latest" 2>/dev/null \
        | sed -E 's#.*/tag/([^/]+)/?.*#\1#' || true)
    fi
    if [ -n "$version" ] && [ "$version" != "null" ]; then
      break
    fi
    attempt=$((attempt + 1))
    echo "WARNING: GitHub release lookup failed (attempt ${attempt}/${max_attempts}); retrying in 5s..." >&2
    sleep 5
  done
  if [ -z "$version" ] || [ "$version" == "null" ]; then
    echo "ERROR: could not resolve latest release for ${repo_owner}/${repo}" >&2
    exit 1
  fi
fi

echo "Download Version: $version"

if ! curl -fsSL "https://github.com/${repo_owner}/${repo}/releases/download/${version}/${file_name}" -o "${save_location}/${file_name}"; then
  echo "ERROR: failed to download ${file_name} from ${version}" >&2
  exit 1
fi

if [ -n "${checksum_file}" ]; then
  if curl -fsSL "https://github.com/${repo_owner}/${repo}/releases/download/${version}/${checksum_file}" -o "${save_location}/${checksum_file}"; then
    if (cd "$save_location" && sha256sum -c --status "$checksum_file"); then
      echo "Checksum verified: ${file_name}"
    else
      echo "ERROR: checksum verification FAILED for ${file_name}" >&2
      exit 1
    fi
  else
    echo "WARNING: failed to download checksum file ${checksum_file} — download left unverified" >&2
  fi
fi