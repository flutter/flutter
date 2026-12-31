#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""What the build counts on in impeller/tools/xxd.py: the generated source names its header alone.

The source includes the header that is written beside it, and that include
must be the header's file name on every host. A source that names the header
by the build directory's absolute path compiles only where that directory
is: not on a remote worker. On a Windows host the script wrote such a path
(it took what follows the last `/` of an absolute path, which has none
there), and the compiles of the embedded shaders failed on the workers.

Run from this directory: `python3 xxd_test.py`; CI runs it as
//build_defs/impeller:xxd_test.
"""

import importlib.util
import ntpath
import os
import sys
import tempfile
import unittest
import unittest.mock

# The script, from this file's place in the checkout.
XXD = os.path.join(
    os.path.dirname(os.path.abspath(__file__)), '..', '..', 'engine', 'src', 'flutter', 'impeller',
    'tools', 'xxd.py'
)


def load_xxd():
  """The script as a module."""
  spec = importlib.util.spec_from_file_location('xxd', XXD)
  module = importlib.util.module_from_spec(spec)
  spec.loader.exec_module(module)
  return module


class GeneratedSourceTest(unittest.TestCase):
  """The files xxd.py writes for a blob of three bytes."""

  def setUp(self):
    self.xxd = load_xxd()
    self.directory = tempfile.mkdtemp(prefix='xxd_test')
    self.addCleanup(self.remove)
    self.blob = os.path.join(self.directory, 'blob.bin')
    with open(self.blob, 'wb') as stream:
      stream.write(bytes([1, 2, 255]))
    # The script takes its outputs' paths as they are given: relative ones
    # are the working directory's.
    before = os.getcwd()
    os.chdir(self.directory)
    self.addCleanup(os.chdir, before)

  def remove(self):
    """Removes the directory, whatever the names in it."""
    for parent, directories, files in os.walk(self.directory, topdown=False):
      for name in files:
        os.remove(os.path.join(parent, name))
      for name in directories:
        os.rmdir(os.path.join(parent, name))
    os.rmdir(self.directory)

  def written(self, header, source, paths=None):
    """Runs the script as the build does; the texts of the source and the header it wrote.

    `paths` stands in for the host's path module while the script runs.
    The two files are found by their names, wherever that module's
    separators put them under the test's directory.
    """
    arguments = [
        'xxd.py', '--symbol-name', 'blob', '--output-header', header, '--output-source', source,
        '--source', self.blob
    ]
    with unittest.mock.patch.object(sys, 'argv', arguments):
      if paths is None:
        self.xxd.main()
      else:
        with unittest.mock.patch.object(os, 'path', paths):
          self.xxd.main()
    texts = {}
    for parent, _, files in os.walk(self.directory):
      for name in files:
        for wanted in ('blob.cc', 'blob.h'):
          if name.endswith(wanted):
            with open(os.path.join(parent, name), encoding='utf-8') as stream:
              texts[wanted] = stream.read()
    return texts['blob.cc'], texts['blob.h']

  def test_the_source_includes_the_header_by_its_name(self):
    # On this host, whichever it is: on a Windows host this is the case
    # that failed.
    source, header = self.written('gen/blob.h', 'gen/blob.cc')
    self.assertEqual(source.splitlines()[0], '#include "blob.h"')
    self.assertIn('impeller_blob_data[] =\n{\n1,2,255,};\n', source)
    self.assertIn('const unsigned long impeller_blob_length = 3;\n', source)
    self.assertIn('extern const unsigned char impeller_blob_data[];\n', header)

  @unittest.skipIf(os.path is ntpath, "a Windows host's own run is the first case")
  def test_and_so_it_does_with_a_windows_hosts_paths(self):
    # A Windows host's path module on this host. Its absolute paths have no
    # forward slash; here each is one file name under the test's directory,
    # which is all the script's writes need.
    header, source = 'C:\\gen\\blob.h', 'C:\\gen\\blob.cc'
    self.assertEqual(ntpath.abspath(header), header)
    self.assertNotIn('/', ntpath.abspath(header))
    text, _ = self.written(header, source, paths=ntpath)
    self.assertEqual(text.splitlines()[0], '#include "blob.h"')
    self.assertTrue(os.path.isfile(os.path.join(self.directory, source)))


if __name__ == '__main__':
  unittest.main()
