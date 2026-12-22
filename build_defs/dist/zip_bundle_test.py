#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of zip_bundle.py: the arguments it hands build/zip.py, the modes it has zipfile store."""

import os
import tempfile
import unittest
import zipfile

import zip_bundle


class ExpandedTest(unittest.TestCase):

  def params(self, content):
    """A params file of `content`, as bytes; its `@<path>` argument."""
    directory = tempfile.TemporaryDirectory()
    self.addCleanup(directory.cleanup)
    path = os.path.join(directory.name, 'archive.zip-0.params')
    with open(path, 'wb') as file:
      file.write(content)
    return '@' + path

  def test_a_params_files_lines_take_its_place(self):
    params = self.params(b'-o\nout/a.zip\n-i\nbazel-out/bin/a.dll\na.dll\n')
    self.assertEqual(
        zip_bundle.expanded([params]),
        ['-o', 'out/a.zip', '-i', 'bazel-out/bin/a.dll', 'a.dll'],
    )

  def test_the_other_arguments_stay_where_they_are(self):
    params = self.params(b'-i\na\nb\n')
    self.assertEqual(
        zip_bundle.expanded(['-o', 'out.zip', params, '-i', 'c', 'd']),
        ['-o', 'out.zip', '-i', 'a', 'b', '-i', 'c', 'd'],
    )

  def test_a_line_is_one_argument_whatever_is_in_it(self):
    # Nothing is quoted in the file: a name with a space, a quote or a
    # backslash is the line as it stands.
    params = self.params(b'-i\nexternal/sdk/a file.txt\ndart-sdk/a file.txt\n-i\n"q"\nb\\c\n')
    self.assertEqual(
        zip_bundle.expanded([params]),
        ['-i', 'external/sdk/a file.txt', 'dart-sdk/a file.txt', '-i', '"q"', 'b\\c'],
    )

  def test_a_file_written_with_windows_line_ends(self):
    params = self.params(b'-o\r\nout.zip\r\n-i\r\na\r\nb\r\n')
    self.assertEqual(zip_bundle.expanded([params]), ['-o', 'out.zip', '-i', 'a', 'b'])

  def test_a_last_line_without_its_end(self):
    params = self.params(b'-o\nout.zip')
    self.assertEqual(zip_bundle.expanded([params]), ['-o', 'out.zip'])

  def test_an_empty_file_adds_nothing(self):
    self.assertEqual(zip_bundle.expanded(['-o', 'out.zip', self.params(b'')]), ['-o', 'out.zip'])

  def test_no_params_file_changes_nothing(self):
    arguments = ['-o', 'out.zip', '-i', 'a', 'b']
    self.assertEqual(zip_bundle.expanded(arguments), arguments)

  def test_an_entry_count_beyond_a_windows_command_line(self):
    # The Dart SDK's archive: hundreds of entries, far more characters than
    # the 32,767 a Windows host starts a command with.
    lines = ['-o', 'out/dart-sdk.zip']
    for index in range(850):
      lines += [
          '-i',
          'external/dart_sdk/lib/library_%d.dart' % index,
          'dart-sdk/lib/%d.dart' % index
      ]
    params = self.params(('\n'.join(lines) + '\n').encode())
    self.assertGreater(sum(len(line) + 1 for line in lines), 32767)
    expanded = zip_bundle.expanded([params])
    # Piece by piece: two lists of this length that differ everywhere take
    # the test library minutes to describe.
    self.assertEqual(len(expanded), len(lines))
    self.assertEqual(expanded[:5], lines[:5])
    self.assertEqual(expanded[-3:], lines[-3:])
    self.assertTrue(all(one == other for one, other in zip(expanded, lines)))


class StoredModeTest(unittest.TestCase):
  """The mode zipfile stores for an entry once zip_bundle.py has had its say."""

  def stored(self, file_name, entry_name, windows, mode=0o555):
    """The mode of the entry `entry_name` made of a file `file_name` of `mode`."""
    directory = tempfile.TemporaryDirectory()
    self.addCleanup(directory.cleanup)
    path = os.path.join(directory.name, file_name)
    with open(path, 'wb') as file:
      file.write(b'text')
    os.chmod(path, mode)
    original = zipfile.ZipInfo.__dict__['from_file']
    try:
      zip_bundle._store_shipped_modes(windows=windows)  # pylint: disable=protected-access
      info = zipfile.ZipInfo.from_file(path, entry_name)
    finally:
      zipfile.ZipInfo.from_file = original
    self.assertEqual(info.filename, entry_name)
    return (info.external_attr >> 16) & 0o777

  def test_on_a_windows_host_the_entrys_name_decides(self):
    # The Dart build's gen_snapshot, which the archives hold under the name
    # Windows runs: GN's archives store 0777 for it.
    self.assertEqual(self.stored('gen_snapshot', 'gen_snapshot.exe', True), 0o777)
    self.assertEqual(
        self.stored('gen_snapshot', 'dart-sdk/bin/utils/gen_snapshot.exe', True), 0o777
    )
    # And not the file's: no entry of that name, no 0777.
    self.assertEqual(self.stored('tool.exe', 'data/tool', True), 0o666)
    self.assertEqual(self.stored('icudtl.dat', 'icudtl.dat', True), 0o666)
    self.assertEqual(self.stored('flutter_windows.dll', 'flutter_windows.dll', True), 0o666)

  def test_on_any_other_host_the_file_decides(self):
    # A file without an execute bit ships as 0644 under any name.
    self.assertEqual(self.stored('note', 'note.exe', False, mode=0o444), 0o644)
    self.assertEqual(self.stored('note.exe', 'note', False, mode=0o444), 0o644)


if __name__ == '__main__':
  unittest.main()
