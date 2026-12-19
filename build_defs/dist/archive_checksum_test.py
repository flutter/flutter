#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of archive_checksum.py: the checksum file beside a Darwin archive."""

import hashlib
import os
import tempfile
import unittest

import archive_checksum

# What the tool downloads an engine's archive from, and from a mirror.
URL = 'https://storage.googleapis.com/flutter_infra_release/flutter/0123/darwin-x64/framework.zip'
MIRROR = 'https://storage.flutter-io.cn/flutter_infra_release/flutter/0123/ios/artifacts.zip'


class ArchiveChecksumTest(unittest.TestCase):

  def checksum_file(self, content, url=URL):
    """What the script writes for an archive of `content` downloaded from `url`."""
    with tempfile.TemporaryDirectory() as directory:
      archive = os.path.join(directory, 'framework.zip')
      output = os.path.join(directory, 'framework.zip.checksum.json')
      with open(archive, 'wb') as stream:
        stream.write(content)
      status = archive_checksum.main(['archive_checksum.py', archive, url, output])
      self.assertEqual(status, 0)
      with open(output, 'rb') as stream:
        return stream.read()

  def test_the_file_is_the_tools_encoding_of_the_url_and_the_sha256(self):
    # The tool's json.encode of {'url': ..., 'checksum': ...}: the keys in
    # that order, no spaces, no newline. The digest is SHA-256's of "abc".
    self.assertEqual(
        self.checksum_file(b'abc'),
        b'{"url":"' + URL.encode() + b'",'
        b'"checksum":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}',
    )

  def test_an_empty_archive(self):
    self.assertEqual(
        self.checksum_file(b''),
        b'{"url":"' + URL.encode() + b'",'
        b'"checksum":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"}',
    )

  def test_an_archive_of_more_than_one_block(self):
    # The script reads a mebibyte at a time.
    content = bytes(range(256)) * (3 * 4096) + b'the last block is short'
    self.assertGreater(len(content), 3 << 20)
    self.assertEqual(
        self.checksum_file(content),
        ('{"url":"%s","checksum":"%s"}' % (URL, hashlib.sha256(content).hexdigest())).encode(),
    )

  def test_the_url_is_written_as_given(self):
    self.assertEqual(
        self.checksum_file(b'abc', MIRROR),
        b'{"url":"' + MIRROR.encode() + b'",'
        b'"checksum":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}',
    )


if __name__ == '__main__':
  unittest.main()
