#!/usr/bin/env bash
# Materialise the MOK pair on tmpfs and export MOK_DIR via $GITHUB_ENV.
#   mok.sh secrets   use MOK_KEY (PEM) and MOK_DER (base64 DER) env vars
#   mok.sh throwaway generate a 1-day key (PR builds without secrets)
set -euo pipefail
d=$(mktemp -d -p /dev/shm)
chmod 700 "$d"
case "${1:-}" in
  secrets)
    if [[ -z "${MOK_KEY:-}" || -z "${MOK_DER:-}" ]]; then
      echo "::error::MOK_KEY / MOK_DER repository secrets are not set"
      exit 1
    fi
    printf '%s\n' "$MOK_KEY" >"$d/mok.pem"
    printf '%s' "$MOK_DER" | base64 -d >"$d/mok.der"
    ;;
  throwaway)
    openssl req -new -x509 -nodes -days 1 \
      -subj "/CN=vibepollo PR test/" -newkey rsa:2048 \
      -keyout "$d/mok.pem" -addext extendedKeyUsage=codeSigning \
      -outform DER -out "$d/mok.der"
    ;;
  *)
    echo "usage: $0 secrets|throwaway" >&2
    exit 2
    ;;
esac
openssl x509 -inform DER -in "$d/mok.der" -noout -subject
echo "MOK_DIR=$d" >>"${GITHUB_ENV:-/dev/null}"
echo "MOK_DIR=$d"
