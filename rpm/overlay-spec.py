#!/usr/bin/python3 -I
"""Apply the Bazzite overlay to upstream packaging/linux/copr/Sunshine.spec.

This is the "rpm/vibepollo.spec.patch" of the plan, implemented as anchored
transforms instead of a unified diff: upstream regenerates thousands of lines
of scriptlet between releases, so a context diff would rot quickly. Every
transform targets a stable anchor and aborts if it is missing, so upstream
drift fails CI loudly instead of producing a silently wrong package.

Usage: overlay-spec.py <in.spec> <out.spec> --version V --commit SHA --branch B
"""

import argparse
import datetime
import re
import sys
from pathlib import Path
from typing import NoReturn


def die(msg) -> NoReturn:
    sys.stderr.write(f"overlay-spec.py: {msg}\n")
    sys.exit(1)


class Spec:
    def __init__(self, text):
        self.text = text

    def sub(self, pattern, repl, what, count=1, flags=re.M):
        new, n = re.subn(pattern, repl, self.text, count=0 if count == 0 else count, flags=flags)
        if n == 0 or (count and n != count):
            die(f"anchor '{what}' matched {n} times (expected {count or '>=1'})")
        self.text = new

    def section_bounds(self, name):
        m = re.search(rf"^%{name}\b.*$", self.text, re.M)
        if not m:
            die(f"section %{name} not found")
        nxt = re.search(r"^%(pre|post|preun|postun|files|changelog|check|install|build|prep|description)\b",
                        self.text[m.end():], re.M)
        end = m.end() + nxt.start() if nxt else len(self.text)
        return m.end(), end

    def wrap_section(self, name, guard_open, guard_close):
        start, end = self.section_bounds(name)
        body = self.text[start:end]
        self.text = self.text[:start] + "\n" + guard_open + body.rstrip("\n") + "\n" + guard_close + "\n\n" + self.text[end:]


# Scriptlets must not try to drive systemd when there is none (image build,
# rpm-ostree compose, bootc container build). Upstream already checks
# rpm-ostree in %post; container builds have neither rpm-ostree nor a running
# systemd, so we key off "is systemd PID 1" instead.
GUARD_OPEN = r"""# vibepollo-bazzite: skip live-system lifecycle work during image builds.
vibepollo_live=0
if [ -d /run/systemd/system ] && [ ! -e /run/.containerenv ] && [ ! -e /.dockerenv ] &&
   ! command -v rpm-ostree >/dev/null 2>&1; then
  vibepollo_live=1
fi
[ -z "${VIBEPOLLO_FORCE_SCRIPTLETS:-}" ] || vibepollo_live=1
if [ "$vibepollo_live" = 1 ]; then
( # subshell: upstream scriptlet body
"""
GUARD_CLOSE = """\
) || exit $?
else
  echo "vibepollo: image build / rpm-ostree detected; deferring lifecycle steps to vibepollo-firstboot.service"
fi"""

EXTRA_SOURCES = """\
# vibepollo-bazzite overlay sources
Source100: vibepollo-firstboot
Source101: vibepollo-firstboot.service
Source102: vibepollo-bazzite-setup
Source103: 60-custom.just
Source104: 90-vibepollo.preset
Source105: vibepollo-mok.der
Source106: vibepollo-gamemode
Source107: vibepollo-gamemode.service
Source108: vibepollo-gamemode-sync
Source109: vibepollo-gamemode-sync.service
Source110: vibepollo-gamemode-sync.path
Source111: vibepollo-gamescope-select
"""

EXTRA_INSTALL = """\

# ---- vibepollo-bazzite overlay ----
install -Dm0755 %{SOURCE100} %{buildroot}%{_prefix}/libexec/vibeshine/vibepollo-firstboot
install -Dm0644 %{SOURCE101} %{buildroot}%{_unitdir}/vibepollo-firstboot.service
install -Dm0755 %{SOURCE102} %{buildroot}%{_bindir}/vibepollo-bazzite-setup
install -Dm0644 %{SOURCE103} %{buildroot}%{_datadir}/ublue-os/just/60-custom.just
install -Dm0644 %{SOURCE104} %{buildroot}%{_presetdir}/90-vibepollo.preset
install -Dm0644 %{SOURCE105} %{buildroot}%{_datadir}/vibepollo/mok/vibepollo-mok.der
# Gaming Mode (gamescope) user-session host.
install -Dm0755 %{SOURCE106} %{buildroot}%{_prefix}/libexec/vibeshine/vibepollo-gamemode
install -Dm0644 %{SOURCE107} %{buildroot}%{_userunitdir}/vibepollo-gamemode.service
install -Dm0755 %{SOURCE108} %{buildroot}%{_prefix}/libexec/vibeshine/vibepollo-gamemode-sync
install -Dm0644 %{SOURCE109} %{buildroot}%{_unitdir}/vibepollo-gamemode-sync.service
install -Dm0644 %{SOURCE110} %{buildroot}%{_unitdir}/vibepollo-gamemode-sync.path
install -Dm0644 %{SOURCE111} %{buildroot}%{_datadir}/vibepollo-bazzite/gamescope-select
# Ship upstream's DKMS sources only for reference; the image uses vibepollo-kmod.
# CUDA/TrueHDR are disabled; drop anything that slipped in.
rm -rf %{buildroot}%{_libdir}/vibeshine/truehdr
"""

EXTRA_FILES = """\

# vibepollo-bazzite overlay
%{_prefix}/libexec/vibeshine/vibepollo-firstboot
%{_unitdir}/vibepollo-firstboot.service
%{_bindir}/vibepollo-bazzite-setup
%{_datadir}/ublue-os/just/60-custom.just
%{_presetdir}/90-vibepollo.preset
%{_prefix}/libexec/vibeshine/vibepollo-gamemode
%{_prefix}/libexec/vibeshine/vibepollo-gamemode-sync
%{_userunitdir}/vibepollo-gamemode.service
%{_unitdir}/vibepollo-gamemode-sync.service
%{_unitdir}/vibepollo-gamemode-sync.path
%{_datadir}/vibepollo-bazzite/gamescope-select
# (mok cert is covered by upstream %{_datadir}/vibepollo/**)
"""

SYSUSERS_PRE = r"""%pre
# vibepollo-bazzite: create accounts before file ownership/caps resolve
# (vibepollo-host is root:vibepollo 0750 with file caps). In an image build
# the accounts land in the image /etc; firstboot re-runs sysusers so a
# long-lived /etc picks them up after bootc's /etc 3-way merge.
# IDs are static (rpm/patches/static-ids.py) so image and host /etc agree.
if command -v systemd-sysusers >/dev/null 2>&1; then
  systemd-sysusers --inline \
    'u vibepollo 880 "Vibepollo machine host" /var/lib/vibepollo /usr/sbin/nologin' \
    'g vibepollo-uinput 881 -' 'g vibeshine-vkms 882 -' || :
fi
"""

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--version", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--branch", default="master")
    a = ap.parse_args()

    s = Spec(Path(a.src).read_text())
    if "vibepollo-bazzite" in s.text:
        die("input already overlaid")

    # 1. Version stamping (upstream expects sed).
    s.sub(r"^%global build_version 0$", f"%global build_version {a.version}", "build_version")
    s.sub(r"^%global branch 0$", f"%global branch {a.branch}", "branch")
    s.sub(r"^%global commit 0$", f"%global commit {a.commit}", "commit")

    # 2. No CUDA; F45 has no gcc14 → build with the system gcc. Declare it:
    #    the base image need not ship g++ (Bazzite dropped it in 45.20261216).
    s.sub(r"^%global cuda_version .*$", "%global cuda_version %{nil}", "cuda_version", count=0)
    s.sub(r"^BuildRequires: gcc1[0-9](-c\+\+)?$", r"BuildRequires: gcc\1", "gccNN BuildRequires", count=0)
    s.sub(r"^%global gcc_version .*$", "%global gcc_version %{nil}", "gcc_version", count=0)
    s.sub(r"^export CC=gcc-%\{gcc_version\}$", "export CC=gcc", "export CC")
    s.sub(r"^export CXX=g\+\+-%\{gcc_version\}$", "export CXX=g++", "export CXX")
    s.sub(r'^  "-DBUILD_TESTS=ON"$', '  "-DBUILD_TESTS=OFF"', "BUILD_TESTS")
    # gcc 16 is newer than upstream CI; warnings must not fail release builds.
    # The KWin bridge is built with native routing (rpm/patches/source-fixes.py
    # adds the switch; scripts/build-rpms.sh checks KWin's declaration first).
    s.sub(r'^  "-DBUILD_WERROR=ON"$', '  "-DBUILD_WERROR=OFF"\n  "-DSUNSHINE_ENABLE_CUDA=OFF"\n'
          '  "-DSUNSHINE_ENABLE_NV_TRUEHDR=OFF"\n  "-DCUDA_FAIL_ON_MISSING=OFF"\n'
          '  "-DVIBEPOLLO_IMAGE_KWIN_BRIDGE_VERIFIED=ON"', "BUILD_WERROR")
    # Make the CUDA branch unreachable regardless of arch detection.
    s.sub(r'^if \[ -n "%\{cuda_version\}" \] && ', 'if false && [ -n "%{cuda_version}" ] && ', "cuda if")

    # 3. Bazzite runtime: no DKMS/compiler recommends (modules come from vibepollo-kmod).
    s.sub(r"^Recommends: (dkms|gcc|kernel-devel|make)\n", "", "Recommends", count=0)
    s.sub(r"^(Requires: python3 >= 3\.9)$",
          r"\1\nRequires: vibepollo-kmod = %{version}-%{release}\nRequires: mokutil\nRequires(pre): systemd",
          "python3 Requires")
    # 3b. The desktop tray (vibepollo-tray, autostarted at login) is a PySide6
    #     app that exits at once without it; upstream's spec leaves PySide6 to
    #     the user (Arch hard-depends on it). Fedora builds python3-pyside6 for
    #     one exact Qt release; the base image's dnf versionlock picks the build
    #     that matches the image's Qt.
    if re.search(r"^%\{_bindir\}/vibepollo-tray$", s.text, re.M) and \
            not re.search(r"^Requires:.*pyside6", s.text, re.M | re.I):
        s.sub(r"^(Requires: python3 >= 3\.9)$", r"\1\nRequires: python3-pyside6", "tray Requires")
    # 3c. The KWin bridge hooks a KWin function by symbol name and was checked
    #     against one KWin build (scripts/build-rpms.sh defines
    #     vibepollo_kwin_evr when it checked native routing). Tie the package
    #     to that build, also for the RPMs attached to the GitHub release.
    s.sub(r"^(Requires: python3 >= 3\.9)$",
          r"\1\n%if 0%{?vibepollo_kwin_evr:1}\nRequires: kwin = %{vibepollo_kwin_evr}\n%endif",
          "kwin Requires")

    # 4. Extra sources (after Source0).
    s.sub(r"^(Source0: .*)$", lambda m: m.group(1) + "\n" + EXTRA_SOURCES.rstrip("\n"), "Source0")

    # 5. %check: appstreamcli/appstream-util need network for some checks; keep
    #    desktop-file-validate only.
    s.sub(r"^appstreamcli validate .*\n", "", "appstreamcli")
    s.sub(r"^appstream-util validate .*\n", "", "appstream-util")

    # 6. Install extras right before %files... actually at end of %install.
    s.sub(r"^(rmdir %\{buildroot\}%\{_datadir\}/libalpm/hooks .*)$",
          lambda m: m.group(1) + EXTRA_INSTALL.rstrip("\n"), "alpm rmdir")

    # 7. Guard lifecycle scriptlets (they assume a live systemd host).
    for name in ("preun", "postun", "post", "pre"):
        s.wrap_section(name, GUARD_OPEN, GUARD_CLOSE)

    # 8. Prepend sysusers %pre (rename upstream's to stay a single %pre).
    s.sub(r"^%pre\n# vibepollo-bazzite: skip",
          SYSUSERS_PRE + "# vibepollo-bazzite: skip", "%pre header")

    # 8b. Upstream's spec lists only the /usr/bin/vibepollo symlink; CMake also
    #     installs the versioned binary it points to. Package it (exact match,
    #     no glob, so stray files still trip rpm's unpackaged-file check).
    s.sub(r"^(%\{_bindir\}/vibepollo)$", lambda m: m.group(1) + "\n%{_bindir}/vibepollo-%{build_semver}",
          "%files bindir vibepollo")

    # 9. %files additions.
    s.sub(r"^(%\{_datadir\}/vibepollo/\*\*)$", lambda m: m.group(1) + EXTRA_FILES.rstrip("\n"), "%files assets")

    # 10. Icon globs changed between releases; accept either naming.
    s.text = re.sub(r"^%\{_datadir\}/icons/hicolor/scalable/apps/[^\n]*\.svg$",
                    "%{_datadir}/icons/hicolor/scalable/apps/*.svg", s.text, flags=re.M)
    s.text = re.sub(r"^%\{_datadir\}/icons/hicolor/scalable/status/[^\n]*\.svg$",
                    "%{_datadir}/icons/hicolor/scalable/status/*.svg", s.text, flags=re.M)

    s.text = s.text.replace("%changelog",
                            f"%changelog\n* {datetime.date.today():%a %b %d %Y} vibepollo-bazzite CI - {a.version}-1\n"
                            "- Bazzite image build overlay\n", 1)
    Path(a.dst).write_text(s.text)
    print(f"overlay applied: {a.dst}")


if __name__ == "__main__":
    main()
