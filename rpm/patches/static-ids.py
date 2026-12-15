#!/usr/bin/python3 -I
"""Pin static UID/GIDs in upstream's sysusers files.

Upstream uses dynamic ("-") IDs. On an image-based system that breaks: the
image build allocates IDs into the image /etc, but bootc/ostree keeps the
machine's locally-modified /etc/group, so systemd-sysusers allocates *new*
dynamic IDs on the host, possibly in a different order. File ownership baked
into /usr (vibepollo-host is root:vibepollo 0750) then resolves to the wrong
group and vibepollo-machine-host refuses to start ("private machine-host
executable is unsafe"). Static IDs make image and host agree.

Keep in sync with: rpm/overlay-spec.py (SYSUSERS_PRE), rpm/extra/vibepollo-firstboot,
scripts/verify-image.sh.

Usage: static-ids.py <upstream source root>
"""

import sys
from pathlib import Path
from typing import NoReturn

VIBEPOLLO_ID = 880
UINPUT_GID = 881
VKMS_GID = 882

FILES = {
    "packaging/linux/vibepollo.sysusers": [
        ('u vibepollo - "Vibepollo machine host"',
         f'u vibepollo {VIBEPOLLO_ID} "Vibepollo machine host"'),
        ("g vibepollo-uinput - -", f"g vibepollo-uinput {UINPUT_GID} -"),
    ],
    "third-party/libvirtualdisplay-linux/linux/packaging/vibeshine-vkms.sysusers": [
        ("g vibeshine-vkms - -", f"g vibeshine-vkms {VKMS_GID} -"),
    ],
}


def die(msg) -> NoReturn:
    sys.stderr.write(f"static-ids.py: {msg}\n")
    sys.exit(1)


def main():
    if len(sys.argv) != 2:
        die("usage: static-ids.py <source root>")
    root = Path(sys.argv[1])
    for rel, subs in FILES.items():
        f = root / rel
        if not f.is_file():
            die(f"missing {rel}")
        text = f.read_text()
        for old, new in subs:
            if text.count(old) != 1:
                die(f"{rel}: anchor {old!r} matched {text.count(old)} times")
            text = text.replace(old, new)
        if " - -\n" in text or "\nu vibepollo -" in text:
            die(f"{rel}: unpinned entry remains:\n{text}")
        f.write_text(text)
        print(f"static-ids: pinned {rel}")


if __name__ == "__main__":
    main()
