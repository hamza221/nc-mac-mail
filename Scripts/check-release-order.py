#!/usr/bin/env python3
# SPDX-FileCopyrightText: Hamza Mahjoubi
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Check that a release sorts the same way by version and by build number.

    Scripts/check-release-order.py <version> <build> <appcast.xml>

Sparkle compares build numbers only, and stable releases go to beta testers too. If a fix
from prod (1.0.1) got a higher build than a beta from main (1.1.0-beta), Sparkle would
"update" beta testers down to it. So against every item in the feed, the newer version must
have the higher build. A fix fits between two builds with a dot: 4 < 4.1 < 5 (ADR-0150).
"""

import re
import sys
import xml.etree.ElementTree as ET

SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def version_key(version):
    """Semantic version order: 1.1.0-beta < 1.1.0-beta.2 < 1.1.0."""
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?", version)
    if not match:
        sys.exit(f"error: version '{version}' is not like 1.2.3 or 1.2.3-beta.1")
    core = tuple(int(part) for part in match.group(1, 2, 3))
    suffix = match.group(4)
    if suffix is None:
        return core, 1, ()
    parts = tuple((0, int(p), "") if p.isdigit() else (1, 0, p) for p in suffix.split("."))
    return core, 0, parts


def build_key(build):
    if not re.fullmatch(r"\d+(\.\d+){0,2}", build):
        sys.exit(f"error: build '{build}' is not a number like 5 or 4.1")
    parts = [int(part) for part in build.split(".")]
    return tuple(parts + [0] * (3 - len(parts)))


def main():
    if len(sys.argv) != 4:
        sys.exit("usage: check-release-order.py <version> <build> <appcast.xml>")
    version, build, feed = sys.argv[1:]
    new_version, new_build = version_key(version), build_key(build)
    for item in ET.parse(feed).iter("item"):
        other = item.findtext(SPARKLE + "shortVersionString")
        other_build = item.findtext(SPARKLE + "version")
        old_version, old_build = version_key(other), build_key(other_build)
        if new_version == old_version:
            sys.exit(f"error: {version} is already in the feed")
        if new_build == old_build:
            sys.exit(f"error: build {build} is already used by {other}")
        if (new_version > old_version) != (new_build > old_build):
            wanted = "above" if new_version > old_version else "below"
            sys.exit(
                f"error: build {build} of {version} must be {wanted} build {other_build} of {other};"
                " change CURRENT_PROJECT_VERSION (a fix can use a dot, like 4.1)"
            )


if __name__ == "__main__":
    main()
