#!/usr/bin/python3 -I
"""Small, self-checking upstream source fixes (CUDA-off builds, Fedora Atomic).

Each fix is skipped automatically once upstream has fixed it, so this file can
stay in place across releases. A fix whose anchor *and* "already fixed" probe
both disappear aborts the build so it is reviewed.

Usage: source-fixes.py <upstream source root>
"""

import re
import sys
from pathlib import Path
from typing import NoReturn


def die(msg) -> NoReturn:
    sys.stderr.write(f"source-fixes.py: {msg}\n")
    sys.exit(1)


def fix_rtx_hdr_metadata(root: Path):
    """video.cpp: synthesize_rtx_hdr_metadata() is only defined under
    SUNSHINE_ENABLE_NV_TRUEHDR but pyrowave_session_colorspace() calls it
    unconditionally, so builds without CUDA/TrueHDR fail to compile.
    The helper is pure arithmetic; define it unconditionally."""
    f = root / "src/video.cpp"
    text = f.read_text()
    if "synthesize_rtx_hdr_metadata" not in text:
        print("rtx_hdr_metadata: helper gone upstream; nothing to do")
        return
    pattern = re.compile(
        r"#ifdef SUNSHINE_ENABLE_NV_TRUEHDR\n"
        r"(  /\*\*\n(?:   \*.*\n)*?   \*/\n"
        r"  SS_HDR_METADATA synthesize_rtx_hdr_metadata\(const int peak_nits\) \{\n"
        r"(?:.*\n)*?  \}\n)"
        r"#endif\n")
    new, n = pattern.subn(lambda m: m.group(1), text, count=1)
    if n == 1:
        f.write_text(new)
        print("rtx_hdr_metadata: helper made unconditional")
        return
    # Already fixed upstream? Look at the nearest preprocessor line above
    # the definition: if it still opens the TRUEHDR guard, we must not pass.
    lines = text.splitlines()
    idx = next(i for i, line in enumerate(lines)
               if line.startswith("  SS_HDR_METADATA synthesize_rtx_hdr_metadata("))
    guard = next((lines[i] for i in range(idx - 1, -1, -1) if lines[i].startswith("#")), "")
    if guard.strip() != "#ifdef SUNSHINE_ENABLE_NV_TRUEHDR":
        print(f"rtx_hdr_metadata: nearest guard is {guard!r}; assuming fixed upstream")
        return
    die("rtx_hdr_metadata: unexpected layout; review src/video.cpp")


def fix_tray_config_root(root: Path):
    """vibepollo-tray: Settings walks $XDG_CONFIG_HOME/vibepollo-tray/PORT
    from "/" with O_NOFOLLOW, so a symlink anywhere above it fails the walk.
    On Fedora Atomic /home is a root-owned symlink to var/home and HOME is
    /home/USER, so the tray opens a modal "Not a directory: 'home'" warning
    before its icon appears, and can never save its API token.
    Canonicalize the base once; vibepollo-tray/PORT below it keep the
    symlink and ownership checks."""
    f = root / "packaging/linux/vibepollo-tray.py"
    if not f.exists():
        print("tray_config_root: no desktop tray upstream; nothing to do")
        return
    text = f.read_text()
    old = '    config_root = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config"))\n'
    new = ('    # vibepollo-bazzite: canonical config root (/home -> var/home on Fedora Atomic).\n'
           '    config_root = Path(os.path.realpath(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")))\n')
    if text.count(old) == 1:
        f.write_text(text.replace(old, new))
        print("tray_config_root: config root canonicalized")
        return
    if re.search(r"^\s*config_root = .*(realpath|\.resolve\()", text, re.M):
        print("tray_config_root: config root already canonical; nothing to do")
        return
    die("tray_config_root: unexpected layout; review packaging/linux/vibepollo-tray.py")


# CMake switch the spec turns on (rpm/overlay-spec.py). scripts/build-rpms.sh
# looks for it in the patched file to know the KWin ABI check is required.
KWIN_BRIDGE_OPTION = "VIBEPOLLO_IMAGE_KWIN_BRIDGE_VERIFIED"


def kwin_bridge_switched(text: str) -> bool:
    """The patched layout: the switch sits next to the Arch one in exactly the
    two conditions (native allocator, verified render hook) and nowhere else."""
    guarded = re.findall(
        rf"^ *if\(VIBESHINE_ARCH_KWIN_BRIDGE_REFRESH OR {KWIN_BRIDGE_OPTION}"
        r"(?: OR CMAKE_PROJECT_NAME STREQUAL PROJECT_NAME)?\)\n"
        r" *target_compile_definitions\(vibeshine_kwin_gpu PRIVATE "
        r"VIBESHINE_KWIN_(NATIVE_ALLOCATOR|VERIFIED_RENDER_HOOK)=1\)\n", text, re.M)
    return (sorted(guarded) == ["NATIVE_ALLOCATOR", "VERIFIED_RENDER_HOOK"]
            and text.count(KWIN_BRIDGE_OPTION) == 2
            and text.count("VIBESHINE_ARCH_KWIN_BRIDGE_REFRESH") == 2
            and text.count("VIBESHINE_KWIN_NATIVE_ALLOCATOR=1") == 1
            and text.count("VIBESHINE_KWIN_VERIFIED_RENDER_HOOK=1") == 1)


def hdr_needs_high_precision(root: Path) -> bool:
    """Vibepollo 2.24.12+ refuses HDR capture from a scanout that is not high
    precision: its high_precision_scanout test, in src/platform/linux/ today.
    All of src/ is searched, so moving the file does not hide it."""
    return any("high_precision_scanout" in p.read_text(errors="replace")
               for p in (root / "src").rglob("*") if p.is_file())


def fix_kwin_bridge_native(root: Path):
    """libvirtualdisplay: build the KWin GPU bridge with native routing.
    KWin 6.8 chooses an output's render device in
    GpuManager::findCompatibleRenderDevice(), and the bridge only hooks that
    when built with VIBESHINE_KWIN_NATIVE_ALLOCATOR. Without the hook the
    virtual display has no render device: KWin scans it out of 8-bit dumb
    buffers, and Vibepollo 2.24.12+ refuses HDR on a scanout that is not
    high precision, so every HDR launch on the virtual display fails.
    Upstream enables the hook only for Arch, where a pacman hook re-checks
    KWin's declaration on every KWin update. Here the image build is that
    transaction: scripts/build-rpms.sh checks the declaration in the image's
    exact KWin and scripts/verify-image.sh checks the pair that ships. Add a
    switch for that case next to the Arch one."""
    f = root / "third-party/libvirtualdisplay-linux/src/driver/CMakeLists.txt"
    text = f.read_text()
    if KWIN_BRIDGE_OPTION in text:
        if not kwin_bridge_switched(text):
            die("kwin_bridge_native: switch present in an unexpected layout; review "
                "third-party/libvirtualdisplay-linux/src/driver/CMakeLists.txt")
        print("kwin_bridge_native: switch already present; nothing to do")
        return
    if "VIBESHINE_KWIN_VERIFIED_RENDER_HOOK" not in text:
        # Releases before the verified hook (2.18.x) ship an older bridge that
        # was never run natively here; they keep upstream's legacy routing.
        # A release that refuses HDR on 8-bit scanout needs the hook, so there
        # its absence means upstream renamed or moved it: stop for review.
        # If upstream ever compiles the hook in unconditionally,
        # verify-image.sh rejects the unchecked library.
        if hdr_needs_high_precision(root):
            die("kwin_bridge_native: this release refuses HDR on a scanout that is not "
                "high precision, but its KWin bridge has no verified render hook "
                "(legacy routing would break HDR on the virtual display); review "
                "third-party/libvirtualdisplay-linux/src/driver/CMakeLists.txt")
        print("kwin_bridge_native: no verified render hook in this release; keeping legacy routing")
        return
    pattern = re.compile(
        r"^( *if\(VIBESHINE_ARCH_KWIN_BRIDGE_REFRESH)((?: OR CMAKE_PROJECT_NAME STREQUAL PROJECT_NAME)?\)\n"
        r" *target_compile_definitions\(vibeshine_kwin_gpu PRIVATE "
        r"VIBESHINE_KWIN_(?:NATIVE_ALLOCATOR|VERIFIED_RENDER_HOOK)=1\)\n)", re.M)
    new, n = pattern.subn(rf"\1 OR {KWIN_BRIDGE_OPTION}\2", text)
    if n != 2 or not kwin_bridge_switched(new):
        die("kwin_bridge_native: unexpected layout; review "
            "third-party/libvirtualdisplay-linux/src/driver/CMakeLists.txt")
    f.write_text(new)
    print("kwin_bridge_native: native routing switch added")


def main():
    if len(sys.argv) != 2:
        die("usage: source-fixes.py <source root>")
    root = Path(sys.argv[1])
    fix_rtx_hdr_metadata(root)
    fix_tray_config_root(root)
    fix_kwin_bridge_native(root)


if __name__ == "__main__":
    main()
