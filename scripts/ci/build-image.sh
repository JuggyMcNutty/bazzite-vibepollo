#!/usr/bin/env bash
# Build the final image and extract the RPMs from the rpmbuild stage.
# Env: MOK_DIR VERSION IMAGE_NAME BASE_IMAGE BASE_DIGEST BASE_VERSION
#      REPO_SHA SOURCE_URL
set -euo pipefail
: "${MOK_DIR:?}" "${VERSION:?}" "${IMAGE_NAME:?}" "${BASE_IMAGE:?}"
: "${BASE_DIGEST:?}"

# Bazzite's image version is "<fedora release>.<date>"; the gamescope stage
# builds on that Fedora release (and verifies it against the base).
BASE_VERSION=${BASE_VERSION:-$(skopeo inspect --no-tags --format \
  '{{index .Labels "org.opencontainers.image.version"}}' "docker://$BASE_IMAGE@$BASE_DIGEST")}
FEDORA_RELEASE=${BASE_VERSION%%.*}
[[ $FEDORA_RELEASE =~ ^[0-9]+$ ]] || { echo "cannot derive Fedora release from '$BASE_VERSION'" >&2; exit 1; }

common=(
  --secret "id=mok_key,src=$MOK_DIR/mok.pem"
  --secret "id=mok_der,src=$MOK_DIR/mok.der"
  --build-arg "BASE_IMAGE=$BASE_IMAGE@$BASE_DIGEST"
  --build-arg "FEDORA_RELEASE=$FEDORA_RELEASE"
  --build-arg "VIBEPOLLO_VERSION=$VERSION"
)

podman build "${common[@]}" \
  --build-arg "BASE_DIGEST=$BASE_DIGEST" \
  --build-arg "REPO_SHA=${REPO_SHA:-unknown}" \
  --build-arg "NETBIRD_VERSION=${NETBIRD_VERSION:-}" \
  --label "org.opencontainers.image.source=${SOURCE_URL:-}" \
  --label "org.opencontainers.image.version=${BASE_VERSION:-}-vp$VERSION" \
  -t "$IMAGE_NAME:build" .

# Same layers, served from cache; only used to copy the RPMs out.
podman build "${common[@]}" --target rpmbuild -t "$IMAGE_NAME:rpms" .
cid=$(podman create "$IMAGE_NAME:rpms")
mkdir -p out
podman cp "$cid:/out/." out/
podman rm "$cid" >/dev/null
ls -l out

podman run --rm "$IMAGE_NAME:build" bash -c '
  set -e
  rpm -q vibepollo vibepollo-kmod netbird netbird-ui
  systemctl is-enabled netbird.service
  cat /usr/share/vibepollo/build-info.env'
