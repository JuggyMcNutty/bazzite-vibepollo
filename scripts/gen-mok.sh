#!/usr/bin/env bash
# One-time: create the MOK module-signing key pair and (optionally) the cosign
# key, and print the commands that upload them as GitHub Actions secrets.
#
#   scripts/gen-mok.sh [OUTDIR]     default: ~/.local/share/vibepollo-mok
#
# The private keys are written OUTSIDE the repository and never committed.
# Keep a backup: losing MOK_KEY means re-enrolling a new key on every machine.
set -euo pipefail

out=${1:-${XDG_DATA_HOME:-$HOME/.local/share}/vibepollo-mok}
repo_root=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
case "$(realpath -m "$out")/" in
  "$(realpath "$repo_root")"/*) echo "refusing to write keys inside the repository" >&2; exit 1 ;;
esac

umask 077
mkdir -p "$out"

if [[ -e $out/mok.pem ]]; then
  echo "MOK key already exists in $out (not overwriting)"
else
  openssl req -new -x509 -nodes -days 36500 -sha256 \
    -subj "/CN=Vibepollo Bazzite image module signing key/" \
    -newkey rsa:2048 -keyout "$out/mok.pem" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=digitalSignature" \
    -addext "extendedKeyUsage=codeSigning,1.3.6.1.4.1.2312.16.1.2" \
    -outform DER -out "$out/mok.der"
  echo "created $out/mok.pem and $out/mok.der"
fi
openssl x509 -inform DER -in "$out/mok.der" -noout -subject -fingerprint -sha256

if command -v cosign >/dev/null 2>&1; then
  if [[ ! -e $out/cosign.key ]]; then
    (cd "$out" && COSIGN_PASSWORD="" cosign generate-key-pair)
  fi
  cp "$out/cosign.pub" "$repo_root/cosign.pub"
  echo "copied cosign.pub into the repo (commit it)"
else
  echo "cosign not installed; skipping image-signing key (images will be unsigned)"
fi

cat <<EOF

Upload the secrets (requires the GitHub CLI, run inside the repo):

  gh secret set MOK_KEY < "$out/mok.pem"
  base64 -w0 "$out/mok.der" | gh secret set MOK_DER
EOF
if [[ -e $out/cosign.key ]]; then
  cat <<EOF
  gh secret set COSIGN_PRIVATE_KEY < "$out/cosign.key"
  gh secret set COSIGN_PASSWORD --body ""
EOF
fi
