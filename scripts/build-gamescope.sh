#!/usr/bin/env bash
# Rebuild the base image's exact gamescope (Terra's terra-gamescope, OGC fork)
# with Vibepollo's HDR10 PipeWire capture patch.
#
# Runs in a throwaway stage FROM the same base image. The result is only the
# compositor binary, installed alongside stock as /usr/libexec/vibepollo/gamescope;
# /usr/bin/gamescope stays untouched as the fallback.
#
# Inputs (environment):
#   OVERLAY_DIR   repo checkout with gamescope/   (default /ctx)
#   OUT_DIR       output directory                  (default /out)
set -euo pipefail
export LC_ALL=C HOME=/var/tmp/gs-home
mkdir -p "$HOME"
OVERLAY_DIR=${OVERLAY_DIR:-/ctx}
OUT_DIR=${OUT_DIR:-/out}
log() { printf '\n==> %s\n' "$*"; }

evr=$(rpm -q --qf '%{EPOCH}:%{VERSION}-%{RELEASE}' terra-gamescope) ||
  { echo "base image has no terra-gamescope; cannot match its compositor" >&2; exit 1; }
log "base gamescope: terra-gamescope-$evr"

# Terra publishes sources in the per-subrepo "-source" repos; the image's
# terra.repo only enables the main one.
fedver=$(rpm -E %fedora)
repos=(--repofrompath="terra-extras-src,https://repos.fyralabs.com/terra${fedver}-extras-source"
       --setopt=terra-extras-src.gpgcheck=0)
mkdir -p /var/tmp/gs && cd /var/tmp/gs
dnf5 -y -q "${repos[@]}" download --source --destdir . "terra-gamescope-$evr"
srpm=$(ls terra-gamescope-*.src.rpm)
# The SRPM itself is unsigned in that repo; pin by the EVR we just read from
# the signed binary package and record the hash for the build log.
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
dnf5 -y -q --setopt=install_weak_deps=False install anda-srpm-macros
dnf5 -y -q --setopt=install_weak_deps=False builddep "$spec"

log "rpmbuild (patch must apply; fuzz from the spec is allowed)"
rpmbuild --define "_topdir $HOME/rpmbuild" --nocheck -bb "$spec"
rpm=$(ls "$HOME"/rpmbuild/RPMS/x86_64/terra-gamescope-[0-9]*.x86_64.rpm)

mkdir -p "$OUT_DIR/gamescope" && cd "$OUT_DIR/gamescope"
rpm2cpio "$rpm" | cpio -idm --quiet ./usr/bin/gamescope
install -Dm0755 usr/bin/gamescope "$OUT_DIR/vibepollo-gamescope"
rm -rf "$OUT_DIR/gamescope"
grep -q vibeshine_capture_v1 "$OUT_DIR/vibepollo-gamescope" ||
  { echo "patched gamescope lacks vibeshine_capture_v1" >&2; exit 1; }
printf 'GAMESCOPE_BASE=terra-gamescope-%s\nGAMESCOPE_PATCH_SHA256=%s\n' \
  "$evr" "$(sha256sum "$OVERLAY_DIR/gamescope/$patch" | cut -d' ' -f1)" > "$OUT_DIR/gamescope-info.env"
cat "$OUT_DIR/gamescope-info.env"
