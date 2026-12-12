#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Writes a Robolectric test module's merged AndroidManifest.xml.

What the Android Gradle plugin's manifest merger makes of a module's source
manifest, as far as a unit test's manifest goes:

- the module's namespace becomes the manifest's `package`, and the SDK
  levels a `uses-sdk` element (the source file has neither; Robolectric
  reads both);
- the merger's own instructions are carried out and leave. An element
  marked `tools:node="remove"` takes away what a library's manifest would
  contribute; no library's manifest is merged here, so there is nothing to
  take away but the element itself -- which must go: left in, it would be
  the very entry it is there to remove. Every other `tools:` attribute goes
  too, with the namespace's declaration.

Any other `tools:node` instruction is refused: this is not the merger.

    python3 test_manifest.py --manifest src/main/AndroidManifest.xml --output AndroidManifest.xml \\
        --package io.flutter.app.test --min-sdk 24 --target-sdk 37
"""

import argparse
import sys
import xml.etree.ElementTree as ET

ANDROID = "http://schemas.android.com/apk/res/android"
TOOLS = "http://schemas.android.com/tools"
_TOOLS_PREFIX = "{%s}" % TOOLS
_NODE = _TOOLS_PREFIX + "node"


def merge(root, package, min_sdk, target_sdk):
    """Makes the parsed source manifest `root` the merged one, in place."""
    if root.tag != "manifest":
        raise ValueError("the root element is <%s>, not <manifest>" % root.tag)
    for parent in list(root.iter()):
        for child in list(parent):
            instruction = child.get(_NODE)
            if instruction == "remove":
                parent.remove(child)
            elif instruction is not None:
                raise ValueError(
                    '<%s> has tools:node="%s"; "remove" is the one instruction carried out here' % (child.tag, instruction),
                )
    for element in root.iter():
        for name in [name for name in element.attrib if name.startswith(_TOOLS_PREFIX)]:
            del element.attrib[name]
    root.set("package", package)
    root.insert(
        0,
        ET.Element(
            "uses-sdk",
            {
                "{%s}minSdkVersion" % ANDROID: min_sdk,
                "{%s}targetSdkVersion" % ANDROID: target_sdk,
            },
        ),
    )


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--manifest", required=True, help="The module's source AndroidManifest.xml.")
    parser.add_argument("--output", required=True, help="The merged manifest to write.")
    parser.add_argument("--package", required=True, help="The module's namespace.")
    parser.add_argument("--min-sdk", required=True, help="minSdkVersion.")
    parser.add_argument("--target-sdk", required=True, help="targetSdkVersion.")
    args = parser.parse_args(argv)

    ET.register_namespace("android", ANDROID)
    tree = ET.parse(args.manifest)
    try:
        merge(tree.getroot(), args.package, args.min_sdk, args.target_sdk)
    except ValueError as error:
        print("%s: %s" % (args.manifest, error), file=sys.stderr)
        return 1
    tree.write(args.output, encoding="utf-8", xml_declaration=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
