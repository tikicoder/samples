#!/bin/bash
set -uo pipefail

# Harvest CA certificates presented by well-known endpoints and install the
# CA:TRUE ones into the system trust store.
#
# SECURITY NOTE: openssl s_client does NOT validate the presented chain against
# the system trust store — it installs whatever the TLS handshake serves. On an
# untrusted network this could trust a hostile CA for these domains. By default
# this script requires explicit confirmation unless TRUST_CERTS_AUTO=yes is set
# (or the script is run non-interactively, in which case it auto-proceeds —
# set TRUST_CERTS_AUTO=no to force an interactive prompt or abort).
if [ "${TRUST_CERTS_AUTO:-auto}" = "auto" ]; then
  if [ -t 0 ]; then
    TRUST_CERTS_AUTO="ask"
  else
    TRUST_CERTS_AUTO="yes"
  fi
fi

# Guard against TRUST_CERTS_AUTO being unset entirely (set -u would otherwise
# abort here when the var never crossed the wsl.exe boundary).
if [ "${TRUST_CERTS_AUTO:-yes}" != "yes" ]; then
  echo "WARNING: this script installs whatever CA certificates the TLS handshake"
  echo "presents for the domains below into the SYSTEM trust store."
  echo "Only continue if you trust the network (e.g. your corporate MITM proxy)."
  read -r -p "Proceed? [y/N] " reply
  case "$reply" in
    [yY]|[yY][eE][sS]) ;;
    *) echo "Aborted."; exit 1 ;;
  esac
fi

mkdir -p /tmp/missing_certs
pushd /tmp/missing_certs

function find_ssl_ca(){
  cert_domain=$1
  cert_domain_file=$2
  echo "Processing Cert Domain ${cert_domain}..."
  timeout 10 openssl s_client -showcerts -verify 5 -connect "${cert_domain}:443" < /dev/null 2>/dev/null | \
    awk -v awkcert="$cert_domain_file" '/BEGIN/,/END/{ if(/BEGIN/){a++}; out=awkcert a ".pem"; print > out }' || true
}

find_ssl_ca "dl.k8s.io" "dl_k8s_io"
# Zscaler (or any corporate TLS-inspecting proxy) CA harvesting is OPTIONAL:
# only runs with ZSCALER_SETUP=yes (set by main_init.ps1 -Zscaler). Without
# it, the script trusts only the public endpoints below.
if [ "${ZSCALER_SETUP:-no}" = "yes" ]; then
  find_ssl_ca "ip.zscaler.com" "ip_zscaler_com"
fi
find_ssl_ca "api.nuget.org" "api_nuget_org"
find_ssl_ca "update.code.visualstudio.com" "update_code_visualstudio_com"
find_ssl_ca "google.com" "google_com"
find_ssl_ca "raw.githubusercontent.com" "raw_githubusercontent_com"

missingcerts_user="$HOME/.local/missing_certs"
missingcerts_tmp="/tmp/missing_certs"

pem_path=""
os_type=""
if [ -f "/etc/redhat-release" ]; then
  pem_path="/etc/pki/ca-trust/source/anchors"
  os_type="rhel"
elif grep -qiE '^ID="?ubuntu"?' /etc/os-release 2>/dev/null; then
  pem_path="/usr/local/share/ca-certificates"
  os_type="ubuntu"
fi

if [ -z "$pem_path" ]; then
  echo "Could not determine cert save path for this OS" >&2
  popd >/dev/null
  exit 1
fi

if [ -d "${missingcerts_user}" ]; then
  for f in "${missingcerts_user}"/*; do
    [ -e "$f" ] || continue
    cp "$f" "${missingcerts_tmp}/$(basename "$f")"
  done
fi

# Dedup by fingerprint: the same CA is often presented by multiple endpoints
# (e.g. a Zscaler root appears for nuget, vscode AND zscaler domains), and
# s_client can serve duplicate chain entries. Track seen fingerprints so each
# CA is installed exactly once.
shopt -s nullglob
declare -A seen_fp
installed_count=0
for f in ${missingcerts_tmp}/*; do
  echo "Processing $f ..."

  if ! openssl x509 -noout -text -in "$f" 2>/dev/null | grep -A2 "X509v3 Basic Constraints" | grep -qi "CA:TRUE"; then
    rm -f "$f"
    continue
  fi

  openssl x509 -in "$f" -out "$f.pem" -outform PEM
  fingerprint=$(openssl x509 -in "$f.pem" -noout -fingerprint 2>/dev/null | awk -F'=' '{print $2}' | tr -d ':' | tr 'A-F' 'a-f')
  if [ -n "${seen_fp[$fingerprint]:-}" ]; then
    echo "  duplicate CA (fingerprint ${fingerprint:0:16}...) — skipping"
    rm -f "$f" "$f.pem"
    continue
  fi
  seen_fp[$fingerprint]=1
  installed_count=$((installed_count + 1))
  echo "$f is CA"
  echo "     $fingerprint"
  # Canonical name: fingerprint only. The old "<fp>-<endpoint>" scheme let the
  # same CA accumulate under multiple names across runs/endpoints.
  sudo mv -f "$f.pem" "$pem_path/$fingerprint.pem"
  sudo rm -f "$f"
done
shopt -u nullglob
echo "Installed $installed_count unique CA certificate(s)."

sudo chown -R root:root "$pem_path"
sudo chmod -R 755 "$pem_path"

if [ "$os_type" == "rhel" ]; then
  sudo update-ca-trust
else
  sudo update-ca-certificates --fresh
fi
popd >/dev/null
sudo rm -Rf /tmp/missing_certs

# Summary: report the custom CAs now in the trust store (fingerprint + count).
if [ "$os_type" = "ubuntu" ]; then
  custom_count=$(ls /usr/local/share/ca-certificates/*.pem 2>/dev/null | wc -l)
  echo "Trust store now has $custom_count custom CA file(s) in /usr/local/share/ca-certificates."
fi

# Make python requests/certifi aware of the newly trusted CAs.
adding_ca_path="${pem_path}/*.pem"
python_ca_path=""
python_version_match=0

if [ -n "$(command -v python 2>/dev/null)" ] && [ -n "$(command -v python3 2>/dev/null)" ]; then
  if [ "$(python3 --version 2>/dev/null)" == "$(python --version 2>/dev/null)" ]; then
    python_version_match=1
  fi
fi
if [ -n "$(command -v python 2>/dev/null)" ] && [ $python_version_match -eq 0 ]; then
  python_ca_path="$(python -m certifi 2>/dev/null || true)"
  if [ -n "$python_ca_path" ]; then
    echo "updating python path: $python_ca_path"
    sudo bash -c "cat $adding_ca_path >> '$python_ca_path'" 2>/dev/null || true
  fi
fi
if [ -n "$(command -v python3 2>/dev/null)" ]; then
  if [ "$python_ca_path" != "$(python3 -m certifi 2>/dev/null || true)" ]; then
    python_ca_path="$(python3 -m certifi 2>/dev/null || true)"
    if [ -n "$python_ca_path" ]; then
      echo "updating python path: $python_ca_path"
      sudo bash -c "cat $adding_ca_path >> '$python_ca_path'" 2>/dev/null || true
    fi
  fi
fi