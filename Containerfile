# syntax=docker/dockerfile:1.7
# Bazzite + Vibepollo bootc image.
#
# Stage 1 builds the RPMs *inside the exact base image* so the KWin bridge,
# userspace libraries and kernel modules match what ships. Stage 2 installs
# them on a clean copy of the same base.
#
#   podman build --secret id=mok_key,src=... --secret id=mok_der,src=... \
#     --build-arg BASE_IMAGE=ghcr.io/ublue-os/bazzite:stable \
#     --build-arg VIBEPOLLO_VERSION=2.18.9 -t bazzite-vibepollo .

ARG BASE_IMAGE=ghcr.io/ublue-os/bazzite:stable

# ------------------------------------------------------------------ rpmbuild
FROM ${BASE_IMAGE} AS rpmbuild
ARG VIBEPOLLO_VERSION
COPY rpm /ctx/rpm
# Copy only what the compile needs so CI/doc edits keep the build cache.
COPY scripts/build-rpms.sh /ctx/scripts/build-rpms.sh
RUN --mount=type=secret,id=mok_key,required=true \
    --mount=type=secret,id=mok_der,required=true \
    --mount=type=cache,target=/root/.npm \
    --mount=type=cache,target=/var/cache/libdnf5 \
    test -n "${VIBEPOLLO_VERSION}" && \
    VIBEPOLLO_VERSION="${VIBEPOLLO_VERSION}" \
    MOK_KEY_FILE=/run/secrets/mok_key MOK_DER_FILE=/run/secrets/mok_der \
    OVERLAY_DIR=/ctx OUT_DIR=/out \
    bash /ctx/scripts/build-rpms.sh

# ------------------------------------------------------------------ final
FROM ${BASE_IMAGE}
ARG VIBEPOLLO_VERSION
ARG BASE_DIGEST=unknown
ARG REPO_SHA=unknown
# Pin NetBird (CI resolves the latest release); blank = newest in repo.
ARG NETBIRD_VERSION=

LABEL org.opencontainers.image.title="bazzite-vibepollo" \
      org.opencontainers.image.description="Bazzite with Vibepollo (Moonlight game-stream host) baked in" \
      io.github.vibepollo.version="${VIBEPOLLO_VERSION}" \
      io.github.vibepollo.base-digest="${BASE_DIGEST}" \
      io.github.vibepollo.repo-sha="${REPO_SHA}" \
      io.github.vibepollo.netbird-version="${NETBIRD_VERSION}" \
      containers.bootc=1

RUN --mount=type=bind,from=rpmbuild,source=/out,target=/tmp/rpms \
    --mount=type=bind,source=scripts/verify-image.sh,target=/tmp/verify-image.sh \
    --mount=type=bind,source=netbird,target=/tmp/netbird \
    set -euo pipefail && \
    dnf5 -y --setopt=install_weak_deps=False install /tmp/rpms/vibepollo-*.rpm && \
    kver=$(ls /usr/lib/modules) && depmod -a "$kver" && \
    systemctl enable vibepollo-firstboot.service && \
    install -Dm0644 /tmp/rpms/build-info.env /usr/share/vibepollo/build-info.env && \
    NETBIRD_VERSION="${NETBIRD_VERSION}" bash /tmp/netbird/install-netbird.sh && \
    bash /tmp/verify-image.sh && \
    dnf5 clean all && \
    rm -rf /var/lib/dnf /run/dnf && \
    find /var/cache /var/log /var/tmp -mindepth 1 -delete && \
    bootc container lint
