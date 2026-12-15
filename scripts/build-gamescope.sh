#!/usr/bin/env bash
# Rebuild the base image's exact gamescope (Terra's terra-gamescope, OGC fork)
# with Vibepollo's HDR10 PipeWire capture patch.
#
# Runs in a throwaway stage FROM a clean fedora:<base release> image: the
# Bazzite base pins/excludes mesa and ships Terra's Xwayland, so gamescope's
# BuildRequires cannot be installed there. The exact EVR to rebuild is read
# from the base image by an earlier stage. The result is only the compositor
# binary, installed beside stock as /usr/libexec/vibepollo/gamescope; the
# final stage's ldd gate checks it against the real base image.
#
# Inputs (environment):
#   OVERLAY_DIR   repo checkout with gamescope/   (default /ctx)
#   OUT_DIR       output directory                  (default /out)
#   GAMESCOPE_EVR terra-gamescope EPOCH:VERSION-RELEASE of the base image
set -euo pipefail
export LC_ALL=C HOME=/var/tmp/gs-home
mkdir -p "$HOME"
OVERLAY_DIR=${OVERLAY_DIR:-/ctx}
OUT_DIR=${OUT_DIR:-/out}
log() { printf '\n==> %s\n' "$*"; }

evr=${GAMESCOPE_EVR:?base image terra-gamescope EVR}
[[ $evr =~ ^[0-9]+:[^-]+-[^-]+$ ]] || { echo "bad GAMESCOPE_EVR '$evr'" >&2; exit 1; }
log "base gamescope: terra-gamescope-$evr"

# Terra repos for this Fedora release, signature-checked. The main repo has
# anda-srpm-macros (%git_clone); the source lives in the extras-source repo.
fedver=$(rpm -E %fedora)
terra=https://repos.fyralabs.com/terra${fedver}
repo() { # repo ID PATH
  printf '%s\n' "--repofrompath=$1,$terra$2" "--setopt=$1.gpgcheck=1" "--setopt=$1.gpgkey=$terra$2/key.asc"
}
mapfile -t terra_main < <(repo terra-main "")
mapfile -t src_repo < <(repo terra-extras-src -extras-source)
mkdir -p /var/tmp/gs && cd /var/tmp/gs
dnf5 -y -q install dnf5-plugins
dnf5 -y -q "${src_repo[@]}" download --source --destdir . "terra-gamescope-$evr"
srpm=$(ls terra-gamescope-*.src.rpm)
# dnf5 download does not verify signatures; do it explicitly.
rpmkeys --import "${terra}-extras-source/key.asc"
sig=$(rpmkeys --checksig "$srpm" 2>&1) || :
[[ $sig == *': digests signatures OK' ]] ||
  { rpmkeys --checksig -v "$srpm" >&2; echo "source RPM signature check failed" >&2; exit 1; }
sha256sum "$srpm"

mkdir -p "$HOME/rpmbuild"/{SOURCES,SPECS}
rpm -i --define "_topdir $HOME/rpmbuild" "$srpm"
spec=$HOME/rpmbuild/SPECS/terra-gamescope.spec
patch=0001-vibeshine-hdr10-pipewire-capture-ogc.patch
install -m0644 "$OVERLAY_DIR/gamescope/$patch" "$HOME/rpmbuild/SOURCES/$patch"
grep -q '^%autopatch' "$spec" || { echo "terra spec no longer uses %autopatch" >&2; exit 1; }
sed -i "0,/^Patch[0-9]*:/s//Patch900:       $patch\n&/" "$spec"
grep -q "^Patch900: *$patch" "$spec" || { echo "could not add patch to spec" >&2; exit 1; }

log "build dependencies"
dnf5 -y -q --setopt=install_weak_deps=False install rpm-build 'dnf5-command(builddep)' git-core
# %git_clone comes from anda-srpm-macros (Terra).
dnf5 -y -q --setopt=install_weak_deps=False "${terra_main[@]}" install anda-srpm-macros
dnf5 -y -q --setopt=install_weak_deps=False builddep "$spec"

log "rpmbuild (patch must apply; fuzz from the spec is allowed)"
rpmbuild --define "_topdir $HOME/rpmbuild" --nocheck -bb "$spec"
rpm=$(ls "$HOME"/rpmbuild/RPMS/x86_64/terra-gamescope-[0-9]*.x86_64.rpm)

mkdir -p "$OUT_DIR/gamescope" && cd "$OUT_DIR/gamescope"
dnf5 -y -q install cpio
rpm2cpio "$rpm" | cpio -idm --quiet ./usr/bin/gamescope
install -Dm0755 usr/bin/gamescope "$OUT_DIR/vibepollo-gamescope"
rm -rf "$OUT_DIR/gamescope"
grep -q vibeshine_capture_v1 "$OUT_DIR/vibepollo-gamescope" ||
  { echo "patched gamescope lacks vibeshine_capture_v1" >&2; exit 1; }
printf 'GAMESCOPE_BASE=terra-gamescope-%s\nGAMESCOPE_PATCH_SHA256=%s\n' \
  "$evr" "$(sha256sum "$OVERLAY_DIR/gamescope/$patch" | cut -d' ' -f1)" > "$OUT_DIR/gamescope-info.env"
cat "$OUT_DIR/gamescope-info.env"
