#!/usr/bin/python3 -I
"""Small, self-checking upstream source fixes needed for CUDA-off builds.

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


def main():
    if len(sys.argv) != 2:
        die("usage: source-fixes.py <source root>")
    root = Path(sys.argv[1])
    fix_rtx_hdr_metadata(root)


if __name__ == "__main__":
    main()
