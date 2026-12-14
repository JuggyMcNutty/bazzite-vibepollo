#!/usr/bin/env bash
# Push tags to GHCR, cosign-sign the digest, and attach RPMs to a release.
# Env: IMAGE IMAGE_NAME VERSION BASE_VERSION VARIANT GH_TOKEN GH_ACTOR
#      COSIGN_PRIVATE_KEY (optional)
set -euo pipefail
: "${IMAGE:?}" "${IMAGE_NAME:?}" "${VERSION:?}" "${BASE_VERSION:?}"
: "${VARIANT:?}" "${GH_TOKEN:?}" "${GH_ACTOR:?}"

printf '%s' "$GH_TOKEN" |
  podman login ghcr.io -u "$GH_ACTOR" --password-stdin

tags=(stable "stable-$VERSION" "stable-$VERSION-$BASE_VERSION")
for t in "${tags[@]}"; do
  podman tag "$IMAGE_NAME:build" "$IMAGE:$t"
  podman push --digestfile digest "$IMAGE:$t"
done
digest=$(cat digest)
echo "pushed $IMAGE@$digest"

if [[ -n "${COSIGN_PRIVATE_KEY:-}" ]]; then
  printf '%s' "$GH_TOKEN" |
    cosign login ghcr.io -u "$GH_ACTOR" --password-stdin
  COSIGN_PASSWORD=${COSIGN_PASSWORD:-} \
    cosign sign -y --key env://COSIGN_PRIVATE_KEY "$IMAGE@$digest"
else
  echo "::warning::COSIGN_PRIVATE_KEY not set; image left unsigned"
fi

# shellcheck disable=SC1091
. out/build-info.env
tag="v$VERSION-$BASE_VERSION"
if ! gh release view "$tag" >/dev/null 2>&1; then
  gh release create "$tag" \
    --title "Vibepollo $VERSION for Bazzite $BASE_VERSION" \
    --notes "Upstream: https://github.com/Nonary/Vibepollo/releases/tag/$VERSION
Upstream commit: $VIBEPOLLO_COMMIT
Images: $IMAGE:stable (and the other variant)"
fi
# The kmod RPM is kernel-specific; prefix with the variant to avoid clashes.
for f in out/*.rpm; do
  cp "$f" "out/$VARIANT--$(basename "$f")"
done
gh release upload "$tag" out/"$VARIANT"--*.rpm --clobber
echo "kernel: $KERNEL"
