#!/usr/bin/env bash
# Install the NetBird CLI/daemon and desktop UI into the image (final stage).
#
# Uses NetBird's signed RPM repo. Package scriptlets are skipped because they
# call `netbird service install/start`, which needs a running systemd; the
# vendor unit in /usr/lib/systemd/system replaces what that would generate.
# Env: NETBIRD_VERSION  exact version to pin (default: latest in repo)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)

install -Dm0644 "$here/netbird.repo" /etc/yum.repos.d/netbird.repo
rpm --import https://pkgs.netbird.io/yum/repodata/repomd.xml.key

pkgs=(netbird netbird-ui)
if [[ -n "${NETBIRD_VERSION:-}" ]]; then
  pkgs=("netbird-$NETBIRD_VERSION" "netbird-ui-$NETBIRD_VERSION")
fi
dnf5 -y --enablerepo=netbird --setopt=install_weak_deps=False \
  --setopt=tsflags=noscripts install "${pkgs[@]}"

install -Dm0644 "$here/netbird.service" /usr/lib/systemd/system/netbird.service
# Upstream ships the env file under /etc; it may hold a PKCS#11 PIN.
[[ -f /etc/sysconfig/netbird ]] && chmod 0600 /etc/sysconfig/netbird
systemctl enable netbird.service

# Keep the repo definition (disabled) so `dnf`/`rpm-ostree` can inspect it,
# but updates arrive through image rebuilds, not on the host.
v=$(rpm -q --qf '%{VERSION}' netbird)
ui=$(rpm -q --qf '%{VERSION}' netbird-ui)
[[ $v == "$ui" ]] || { echo "netbird ($v) and netbird-ui ($ui) versions differ" >&2; exit 1; }
missing=$(ldd /usr/bin/netbird-ui | grep 'not found' || true)
[[ -z $missing ]] || { echo "netbird-ui unresolved libs: $missing" >&2; exit 1; }
/usr/bin/netbird version
echo "NETBIRD_VERSION=$v" >>/usr/share/vibepollo/build-info.env
