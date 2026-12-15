#!/usr/bin/env bash
# Build vibepollo + vibepollo-kmod RPMs inside the Bazzite rpmbuild stage.
#
# Inputs (environment):
#   VIBEPOLLO_VERSION   upstream tag, e.g. 2.18.9            (required)
#   MOK_KEY_FILE        PEM private key (secret mount)        (required)
#   MOK_DER_FILE        DER certificate (secret mount)        (required)
#   OVERLAY_DIR         repo checkout with rpm/ and scripts/   (default /ctx)
#   OUT_DIR             where to drop RPMs                     (default /out)
#   UPSTREAM_REPO       default https://github.com/Nonary/Vibepollo.git
set -euo pipefail
export LC_ALL=C

: "${VIBEPOLLO_VERSION:?set VIBEPOLLO_VERSION}"
: "${MOK_KEY_FILE:?set MOK_KEY_FILE}"
: "${MOK_DER_FILE:?set MOK_DER_FILE}"
OVERLAY_DIR=${OVERLAY_DIR:-/ctx}
OUT_DIR=${OUT_DIR:-/out}
UPSTREAM_REPO=${UPSTREAM_REPO:-https://github.com/Nonary/Vibepollo.git}
TOP=${RPM_TOPDIR:-/var/tmp/rpmbuild}
SRC=$TOP/upstream
# On Bazzite /root -> /var/roothome, which does not exist in a container
# build; npm/cmake need a writable HOME and cache dir.
export HOME=/var/tmp/build-home npm_config_cache=/var/tmp/build-home/.npm
mkdir -p "$npm_config_cache"

log() { printf '\n==> %s\n' "$*"; }

# ---------------------------------------------------------------- kernel
# Exactly one kernel in a bootc image; build modules for it.
mapfile -t kernels < <(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d -printf '%f\n')
[[ ${#kernels[@]} -eq 1 ]] || { echo "expected one kernel, found: ${kernels[*]}" >&2; exit 1; }
KVER=${kernels[0]}
[[ -f /usr/src/kernels/$KVER/Makefile ]] || {
  echo "kernel-devel for $KVER is not present in the base image" >&2; exit 1; }
log "kernel $KVER"

# ---------------------------------------------------------------- MOK
openssl x509 -inform DER -in "$MOK_DER_FILE" -noout >/dev/null
key_pub=$(openssl pkey -in "$MOK_KEY_FILE" -pubout -outform DER | sha256sum)
crt_pub=$(openssl x509 -inform DER -in "$MOK_DER_FILE" -pubkey -noout | openssl pkey -pubin -outform DER | sha256sum)
[[ "$key_pub" == "$crt_pub" ]] || { echo "MOK key and certificate do not match" >&2; exit 1; }

# ---------------------------------------------------------------- source
log "fetching upstream $VIBEPOLLO_VERSION"
rm -rf "$SRC"
git clone --quiet --depth 1 --branch "$VIBEPOLLO_VERSION" "$UPSTREAM_REPO" "$SRC"
COMMIT=$(git -C "$SRC" rev-parse HEAD)
# Windows/macOS/Flatpak-only submodules are skipped (depot_tools/libwebrtc are multi-GB).
skip='^(third-party/(depot_tools|libwebrtc|ViGEmClient|nvapi|nvapi-open-source-sdk|doxyconfig|libvirtualdisplay)|packaging/linux/flatpak/.*)$'
mapfile -t subs < <(git -C "$SRC" config -f .gitmodules --get-regexp '\.path$' | awk '{print $2}' | grep -Ev "$skip")
git -C "$SRC" -c submodule.fetchJobs=8 submodule update --init --recursive --depth 1 -- "${subs[@]}"

# ---------------------------------------------------------------- patch
log "applying Bazzite overlay"
python3 -I "$OVERLAY_DIR/rpm/patches/packaged-modules.py" \
  "$SRC/third-party/libvirtualdisplay-linux/linux/packaging/vibeshine-drm-install.in" \
  "$SRC/packaging/linux/vibeshine-ds5-install.in"
python3 -I "$OVERLAY_DIR/rpm/patches/source-fixes.py" "$SRC"
python3 -I "$OVERLAY_DIR/rpm/patches/static-ids.py" "$SRC"

mkdir -p "$TOP"/{SOURCES,SPECS,BUILD,RPMS,SRPMS}
python3 -I "$OVERLAY_DIR/rpm/overlay-spec.py" \
  "$SRC/packaging/linux/copr/Sunshine.spec" "$TOP/SPECS/vibepollo.spec" \
  --version "$VIBEPOLLO_VERSION" --commit "$COMMIT" --branch master

tar -C "$SRC" --exclude=.git -czf "$TOP/SOURCES/tarball.tar.gz" .
for f in vibepollo-firstboot vibepollo-firstboot.service vibepollo-bazzite-setup \
         60-custom.just 90-vibepollo.preset vibepollo-gamemode vibepollo-gamemode.service \
         vibepollo-gamemode-sync vibepollo-gamemode-sync.service vibepollo-gamemode-sync.path \
         vibepollo-gamescope-select; do
  install -m0644 "$OVERLAY_DIR/rpm/extra/$f" "$TOP/SOURCES/$f"
done
install -m0644 "$MOK_DER_FILE" "$TOP/SOURCES/vibepollo-mok.der"

# ---------------------------------------------------------------- deps
log "installing BuildRequires"
# Bazzite pins some packages to builds whose exact -devel twins have aged out
# of the Fedora repos, so a hard versionlock is unsatisfiable. Allow -devel
# installs to bump runtime libs *in this throwaway stage only*, record what
# moved, and rely on scripts/verify-image.sh (ldd incl. symbol versions) in
# the final stage to reject any binary that needs something newer.
rpm -qa --qf '%{NAME}.%{ARCH} %{VERSION}-%{RELEASE}\n' | sort > /var/tmp/image-pkgs.before
# Bazzite replaces mesa (Terra) and libva (negativo17) and excludes mesa-* from
# Fedora repos. Pull *headers only* for those from the vendor repos, without
# touching the image's runtime libraries (--nodeps / download+rpm -i).
vendor_devel=(mesa-libgbm-devel mesa-libGL-devel mesa-libEGL-devel libglvnd-devel)
mkdir -p /var/tmp/vendor-devel
dnf5 -y -q --setopt='terra-mesa.exclude=' \
  --setopt=install_weak_deps=False download --arch=x86_64 --arch=noarch \
  --destdir=/var/tmp/vendor-devel --repo=terra-mesa \
  mesa-libgbm-devel mesa-libGL-devel mesa-libEGL-devel
rpm -i --nodeps --replacefiles /var/tmp/vendor-devel/*.rpm
dnf5 -y --setopt=install_weak_deps=False install libglvnd-devel
for p in "${vendor_devel[@]}"; do rpm -q "$p" >/dev/null || { echo "missing $p" >&2; exit 1; }; done
# negativo17 ships libva; enable it so libva-devel matches the image exactly.
dnf5 -y --setopt=install_weak_deps=False --enablerepo=fedora-multimedia \
  builddep "$TOP/SPECS/vibepollo.spec"
# Upstream's spec under-declares; add every pkg-config module / find_package
# that CMake requires (derived from cmake/ pkg_check_modules + find_package).
dnf5 -y --setopt=install_weak_deps=False --enablerepo=fedora-multimedia install \
  nodejs npm git-core rpm-build systemd-rpm-macros desktop-file-utils \
  python3 elfutils-libelf-devel \
  'pkgconfig(sqlite3)' 'pkgconfig(gio-2.0)' 'pkgconfig(gio-unix-2.0)' \
  'pkgconfig(ayatana-appindicator3-0.1)' 'pkgconfig(libnotify)' \
  'pkgconfig(libpipewire-0.3)' 'pkgconfig(wayland-protocols)' \
  'pkgconfig(wayland-client)' 'pkgconfig(wayland-scanner)' 'pkgconfig(libsystemd)' \
  'pkgconfig(libudev)' 'pkgconfig(libevdev)' 'pkgconfig(libcap)' 'pkgconfig(miniupnpc)' \
  'pkgconfig(libva-drm)' 'pkgconfig(zlib)' 'pkgconfig(libpng)' 'pkgconfig(opus)' \
  libjpeg-turbo-devel openssl-devel vulkan-headers vulkan-loader-devel glslc glslang \
  libX11-devel libxcb-devel libXfixes-devel libXrandr-devel libXtst-devel \
  libwebp-devel numactl-devel pulseaudio-libs-devel nlohmann-json-devel \
  python3-jinja2 python3-setuptools libstdc++-static
# Upstream links Boost statically from a pinned FetchContent download; a
# system boost-devel (shared only) would be picked up and break the link.
if rpm -q boost-devel >/dev/null 2>&1; then dnf5 -y remove boost-devel; fi

rpm -qa --qf '%{NAME}.%{ARCH} %{VERSION}-%{RELEASE}\n' | sort > /var/tmp/image-pkgs.after
log "image packages changed in the build stage (checked again in the final stage):"
join /var/tmp/image-pkgs.before /var/tmp/image-pkgs.after | awk '$2 != $3 {print "  " $1 ": " $2 " -> " $3}'

RPMVER=$(rpmspec -q --srpm --qf '%{VERSION}' "$TOP/SPECS/vibepollo.spec")

# ---------------------------------------------------------------- build
log "rpmbuild vibepollo $RPMVER"
rpmbuild --define "_topdir $TOP" -bb "$TOP/SPECS/vibepollo.spec"

log "rpmbuild vibepollo-kmod for $KVER"
rpmbuild --define "_topdir $TOP" \
  --define "kver $KVER" --define "vp_version $VIBEPOLLO_VERSION" --define "vp_rpmver $RPMVER" \
  --define "vp_srcdir $SRC" --define "mok_key $MOK_KEY_FILE" --define "mok_der $MOK_DER_FILE" \
  -bb "$OVERLAY_DIR/rpm/vibepollo-kmod.spec"

mkdir -p "$OUT_DIR"
find "$TOP/RPMS" -name '*.rpm' ! -name '*-debug*' -exec cp -t "$OUT_DIR" {} +
printf 'VIBEPOLLO_VERSION=%s\nVIBEPOLLO_COMMIT=%s\nKERNEL=%s\nRPM_VERSION=%s\n' \
  "$VIBEPOLLO_VERSION" "$COMMIT" "$KVER" "$RPMVER" > "$OUT_DIR/build-info.env"

# ---------------------------------------------------------------- gates
log "package gates"
main=$(ls "$OUT_DIR"/vibepollo-[0-9]*.rpm)
caps=$(rpm -qp --filecaps "$main")
grep -q 'vibepollo-session-broker.*cap_kill,cap_setgid,cap_setuid[+=]p' <<<"$caps" || { echo "broker caps missing" >&2; exit 1; }
grep -q 'vibepollo-host.*cap_sys_admin,cap_sys_nice[+=]p' <<<"$caps" || { echo "host caps missing" >&2; exit 1; }
bridge_mode=$(rpm -qp --dump "$main" | awk '$1 ~ /libvibeshine-kwin-gpu\.so$/ {print $5}')
# rpm --dump prints the full st_mode in octal (e.g. 0104755); test S_ISUID.
if ! [[ $bridge_mode =~ ^[0-7]+$ ]] || (( (8#$bridge_mode & 8#4000) == 0 )); then
  echo "kwin bridge is not setuid ($bridge_mode)" >&2; exit 1
fi
if rpm -qpl "$main" | grep -E 'libalpm|package-preflight|arch-package-hooks|/truehdr/'; then
  echo "Arch-only or CUDA files leaked into the RPM" >&2; exit 1
fi
ls -l "$OUT_DIR"
