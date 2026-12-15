#!/usr/bin/env bash
# In-image CI gates, run in the final Containerfile stage after the RPMs are
# installed. Any failure aborts the image build.
set -euo pipefail
export LC_ALL=C
fail() { echo "verify-image: FAIL: $*" >&2; exit 1; }
ok() { echo "verify-image: ok: $*"; }

kver=$(ls /usr/lib/modules)
[[ $(wc -w <<<"$kver") -eq 1 ]] || fail "expected one kernel, got: $kver"

# 1. Every ELF we ship resolves against the image's libraries.
missing=0
while IFS= read -r f; do
  [[ $(file -b "$f") == ELF* ]] || continue
  # "not found" covers both missing sonames and missing symbol versions
  # ("version `X' not found"), i.e. a link against newer build-stage libs.
  out=$(ldd "$f" 2>&1) || :
  if grep -q 'not found' <<<"$out"; then
    echo "$f:"; grep 'not found' <<<"$out"; missing=1
  fi
done < <(rpm -ql vibepollo | grep -E '^/usr/(bin/vibepollo|libexec/vibeshine/|lib64/libvibeshine)' | while read -r p; do [[ -f $p ]] && echo "$p"; done)
((missing == 0)) || fail "unresolved shared libraries"
ok "all ELF dependencies resolve"

# 1b. Patched Gaming Mode compositor: links, runs, carries the capture protocol.
gs=/usr/libexec/vibepollo/gamescope
[[ -x $gs ]] || fail "$gs missing"
if [[ $(ldd "$gs" 2>&1) == *"not found"* ]]; then fail "$gs has unresolved libraries"; fi
grep -q vibeshine_capture_v1 "$gs" || fail "$gs lacks vibeshine_capture_v1"
[[ $(getcap "$gs") == *cap_sys_nice=eip* ]] || fail "$gs lacks cap_sys_nice"
# A cap_sys_nice=eip file cannot exec inside a build container (the cap is
# outside its bounding set; stock /usr/bin/gamescope fails the same way), so
# run the smoke test on a capability-free copy.
gs_probe=$(mktemp)
cp "$gs" "$gs_probe" && chmod 0755 "$gs_probe"
"$gs_probe" --help >/dev/null 2>&1 || { rm -f "$gs_probe"; fail "$gs --help failed"; }
rm -f "$gs_probe"
[[ -x /usr/bin/gamescope ]] || fail "stock gamescope missing (fallback)"
ok "patched gamescope $(sed -n 's/^GAMESCOPE_BASE=//p' /usr/share/vibepollo/build-info.env)"

# 1c. The desktop tray (autostarted at login) needs PySide6 built for this
#     image's Qt; a mismatch fails to load or to create the application.
if [[ -e /usr/bin/vibepollo-tray ]]; then
  out=$(QT_QPA_PLATFORM=offscreen python3 -I -c \
    'from PySide6.QtWidgets import QApplication, QSystemTrayIcon; QApplication([])' 2>&1) ||
    { echo "$out" >&2; fail "vibepollo-tray cannot load PySide6 QtWidgets"; }
  ok "tray toolkit python3-pyside6 $(rpm -q --qf '%{VERSION}' python3-pyside6) on qt6-qtbase $(rpm -q --qf '%{VERSION}' qt6-qtbase)"
fi

# 2. Modules: right kernel, signed by our MOK, visible to modprobe.
want=$(openssl x509 -inform DER -in /usr/share/vibepollo/mok/vibepollo-mok.der -noout -serial |
  sed 's/^serial=//; s/://g' | tr a-f A-F)
for m in vibeshine_drm vibeshine_ds5; do
  path=$(modinfo -k "$kver" -n "$m") || fail "$m not found by modinfo for $kver"
  [[ $(realpath "$path") == /usr/lib/modules/$kver/extra/vibeshine/* ]] || fail "$m resolves to unexpected $path"
  vm=$(modinfo -F vermagic "$path" | cut -d' ' -f1)
  [[ $vm == "$kver" ]] || fail "$m vermagic $vm != $kver"
  got=$(modinfo -F sig_key "$path" | tr -d ':' | tr a-f A-F)
  [[ -n $got && $got == "$want" ]] || fail "$m not signed by the Vibepollo MOK"
  ok "$m vermagic=$vm signer=$(modinfo -F signer "$path")"
done

# 3. Capabilities / ownership survived image packaging.
caps_broker=$(getcap /usr/libexec/vibeshine/vibepollo-session-broker)
[[ $caps_broker == *cap_kill,cap_setgid,cap_setuid=p ]] || fail "broker caps: $caps_broker"
caps_host=$(getcap /usr/libexec/vibeshine/vibepollo-host)
[[ $caps_host == *cap_sys_admin,cap_sys_nice=p ]] || fail "host caps: $caps_host"
[[ $(stat -c '%U:%G:%a' /usr/libexec/vibeshine/vibepollo-host) == root:vibepollo:750 ]] ||
  fail "vibepollo-host ownership $(stat -c '%U:%G:%a' /usr/libexec/vibeshine/vibepollo-host)"
# Ownership in /usr is numeric; it must match the static IDs firstboot
# enforces on the host (rpm/patches/static-ids.py).
[[ $(stat -c '%u:%g' /usr/libexec/vibeshine/vibepollo-host) == 0:880 ]] ||
  fail "vibepollo-host GID is not the static 880: $(stat -c '%u:%g' /usr/libexec/vibeshine/vibepollo-host)"
for e in passwd:vibepollo:880 group:vibepollo:880 group:vibepollo-uinput:881 group:vibeshine-vkms:882; do
  IFS=: read -r db name id <<<"$e"
  [[ $(getent "$db" "$name" | cut -d: -f3) == "$id" ]] || fail "$db $name is not $id"
  grep -q "^[ug] $name $id " /usr/lib/sysusers.d/vibepollo.conf /usr/lib/sysusers.d/vibeshine-vkms.conf ||
    fail "sysusers entry for $name is not pinned to $id"
done
[[ -u /usr/lib64/libvibeshine-kwin-gpu.so ]] || fail "kwin bridge not setuid"
[[ -z $(getcap /usr/bin/vibepollo 2>/dev/null) ]] || fail "public vibepollo binary has caps"
ok "file capabilities and modes"

# 4. Packaged-module mode is wired in.
grep -q 'vibepollo-bazzite: packaged-module mode' /usr/libexec/vibeshine/vibeshine-drm-install ||
  fail "drm installer missing packaged-module mode"
grep -q 'vibepollo-bazzite: packaged-module mode' /usr/libexec/vibeshine/vibeshine-ds5-install ||
  fail "ds5 installer missing packaged-module mode"
ok "installers use packaged modules"

# 5. Services.
systemctl is-enabled vibepollo-firstboot.service >/dev/null || fail "firstboot not enabled"
[[ $(systemctl is-enabled vibeshine-drm-setup.service 2>/dev/null || true) != enabled ]] ||
  fail "vibeshine-drm-setup.service must not be enabled (DKMS path)"
ok "units"

# 6. NetBird CLI + UI.
rpm -q netbird netbird-ui >/dev/null || fail "netbird packages missing"
systemctl is-enabled netbird.service >/dev/null || fail "netbird.service not enabled"
[[ ! -e /etc/systemd/system/netbird.service ]] || fail "netbird unit generated in /etc (scriptlets ran)"
nb_missing=$(ldd /usr/bin/netbird-ui 2>&1 | grep 'not found' || true)
[[ -z $nb_missing ]] || fail "netbird-ui unresolved libraries: $nb_missing"
ok "netbird $(rpm -q --qf '%{VERSION}' netbird) + UI"

# 7. No secrets or Arch leftovers in the image.
leaked=$(find / -xdev \( -path /proc -o -path /sys -o -path /run \) -prune -o \
  \( -name 'mok.key' -o -name '*vibepollo*.key' -o -name 'mok_key' \) -print)
[[ -z $leaked ]] || fail "private key material found in image: $leaked"
[[ ! -e /usr/share/libalpm ]] || fail "libalpm hooks present"
ok "no private key material"
