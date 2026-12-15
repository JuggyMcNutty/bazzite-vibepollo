#!/usr/bin/env bash
# Fast drift check: apply both overlays to the latest upstream stable
# release without building anything.
set -euo pipefail
api=https://api.github.com/repos/Nonary/Vibepollo/releases/latest
auth=()
[[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
tag=${1:-$(curl -fsSL "${auth[@]}" "$api" | jq -r .tag_name)}
echo "upstream: $tag"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone -q --depth 1 --branch "$tag" \
  https://github.com/Nonary/Vibepollo.git "$work/up"
git -C "$work/up" submodule update --init --depth 1 \
  third-party/libvirtualdisplay-linux

python3 -I rpm/overlay-spec.py \
  "$work/up/packaging/linux/copr/Sunshine.spec" "$work/out.spec" \
  --version "$tag" --commit 0
vd=$work/up/third-party/libvirtualdisplay-linux/linux/packaging
python3 -I rpm/patches/static-ids.py "$work/up"
python3 -I rpm/patches/packaged-modules.py \
  "$vd/vibeshine-drm-install.in" \
  "$work/up/packaging/linux/vibeshine-ds5-install.in"
bash -n "$vd/vibeshine-drm-install.in"
bash -n "$work/up/packaging/linux/vibeshine-ds5-install.in"
echo "overlay OK for $tag"
