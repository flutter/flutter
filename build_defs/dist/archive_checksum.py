#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Writes the checksum file the flutter tool records beside a Darwin archive (local_engine.bzl).

On a Mac the tool's cache, having downloaded and unpacked
darwin-x64*/framework.zip or ios*/artifacts.zip, writes
`<archive>.checksum.json` into the directory (flutter_cache.dart,
SwiftPackageChecksumArtifact): the URL it downloaded and the archive's Swift
package checksum, which is what `swift package compute-checksum` prints for
the file -- its SHA-256. This writes the same file for an archive of the
build, with the URL the tool would have had for it, in the form the tool's
`json.encode` gives a map of two strings: no spaces, no newline.

  archive_checksum.py <archive> <url> <output>
"""

import hashlib
import json
import sys


def main(argv):
  archive, url, output = argv[1:]
  digest = hashlib.sha256()
  with open(archive, 'rb') as stream:
    for block in iter(lambda: stream.read(1 << 20), b''):
      digest.update(block)
  with open(output, 'w', encoding='utf-8') as stream:
    stream.write(json.dumps({'url': url, 'checksum': digest.hexdigest()}, separators=(',', ':')))
  return 0


if __name__ == '__main__':
  sys.exit(main(sys.argv))
