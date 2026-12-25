#!/usr/bin/python3 -I
"""Print the newest NetBird version that its RPM repo can install.

That is the newest X.Y.Z with both netbird (the daemon) and netbird-ui in the
repo named by netbird.repo. GitHub's latest release is no guide: upstream
uploads the two RPMs from separate jobs, and 0.86.0 was announced while the
repo had its UI but no daemon.

Runs on the CI runner (resolve-versions.sh) and in the final image stage
(install-netbird.sh), so it needs nothing beyond the standard library.
"""
import gzip
import re
import sys
import time
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

ARCH = "x86_64"
REPO = "{http://linux.duke.edu/metadata/repo}"
COMMON = "{http://linux.duke.edu/metadata/common}"

repo_file = Path(__file__).with_name("netbird.repo").read_text()
base = re.search(r"^baseurl=(\S+?)/*$", repo_file, re.M)[1]


def fetch(path):
    url = f"{base}/{path}"
    for attempt in 1, 2, 3:
        try:
            with urllib.request.urlopen(url, timeout=30) as reply:
                return reply.read()
        except OSError as error:
            if attempt == 3:
                sys.exit(f"{url}: {error}")
            time.sleep(5)


def number(version):
    return [int(n) for n in version.split(".")]


repomd = ET.fromstring(fetch("repodata/repomd.xml"))
primary = repomd.find(f"{REPO}data[@type='primary']/{REPO}location").get("href")

versions = {"netbird": set(), "netbird-ui": set()}
for package in ET.fromstring(gzip.decompress(fetch(primary))).iter(f"{COMMON}package"):
    name = package.findtext(f"{COMMON}name")
    version = package.find(f"{COMMON}version").get("ver")
    if name in versions and package.findtext(f"{COMMON}arch") == ARCH:
        if re.fullmatch(r"\d+\.\d+\.\d+", version):  # no release candidates
            versions[name].add(version)

complete = versions["netbird"] & versions["netbird-ui"]
if not complete:
    sys.exit(f"{base}: no version has both netbird and netbird-ui for {ARCH}")
best = max(complete, key=number)
newest = max(versions["netbird"] | versions["netbird-ui"], key=number)
if newest != best:
    missing = next(name for name in versions if newest not in versions[name])
    print(f"::warning::NetBird {newest} has no {missing} RPM in the repo, using {best}", file=sys.stderr)
print(best)
