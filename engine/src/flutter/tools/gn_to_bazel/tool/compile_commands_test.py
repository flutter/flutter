#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of compile_commands.py: what the database's arguments are.

    python3 compile_commands_test.py
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import compile_commands  # pylint: disable=wrong-import-position

CONFIG = '-Iengine/src/flutter/build/secondary/flutter/third_party/libcxx/config'
CLANG = 'engine/src/flutter/buildtools/linux-x64/clang/bin/clang++'
SOURCE = 'engine/src/flutter/shell/platform/linux/fl_view.cc'


class StandardLibraryIncludesTest(unittest.TestCase):
  """libc++'s and libc++abi's directories: -isystem in a compile, -I in the database."""

  def test_the_two_trees_are_minus_i_as_gns_commands_have_them(self):
    # As the toolchain writes them, and as _lasting_argument leaves them:
    # from the execution root, or through the output base.
    self.assertEqual(
        compile_commands._standard_library_includes([  # pylint: disable=protected-access
            '-nostdinc++',
            CONFIG,
            '-isystemexternal/+synced_deps+libcxxabi/include',
            '-isystem/base/external/+synced_deps+libcxx/include',
            '-isystemexternal/libcxx/include',
        ]),
        [
            '-nostdinc++',
            CONFIG,
            '-Iexternal/+synced_deps+libcxxabi/include',
            '-I/base/external/+synced_deps+libcxx/include',
            '-Iexternal/libcxx/include',
        ],
    )

  def test_any_other_argument_is_left_as_it_is(self):
    arguments = [
        # The sysroot's pkg-config directories, which GN passes so too;
        # the sysroot repository's root and the output tree's twins.
        '-isystem/base/external/+synced_deps+sysroot_linux_x64/usr/include/gtk-3.0',
        '-isystemexternal/+synced_deps+sysroot_linux_x64',
        '-isystembazel-out/k8-dbg/bin/external/+synced_deps+sysroot_linux_x64/usr/include/gtk-3.0',
        # Not one of the two directories: a directory under one, a tree
        # whose name ends as the library's does, a tree of that name which
        # is no repository.
        '-isystemexternal/+synced_deps+libcxx/include/experimental',
        '-isystemexternal/+synced_deps+notlibcxx/include',
        '-isystemengine/src/libcxx/include',
        # Other flags with the same directories.
        '-Iexternal/+synced_deps+libcxx/include',
        '-iquote',
        'external/+synced_deps+libcxx',
        # The flag and the directory as two arguments, which the
        # toolchains do not write.
        '-isystem',
        'external/+synced_deps+libcxx/include',
    ]
    self.assertEqual(
        compile_commands._standard_library_includes(arguments),  # pylint: disable=protected-access
        arguments,
    )


class CompileCommandsTest(unittest.TestCase):
  """An action query's compile as the database's entry."""

  def entry(self, arguments):
    aquery = {
        'configuration': [{'id': 1, 'mnemonic': 'linux_x64_debug-dbg'}],
        'targets': [{'id': 7, 'label': '//engine/src/flutter/shell/platform/linux:flutter_linux'}],
        'actions': [{
            'mnemonic': 'CppCompile',
            'configurationId': 1,
            'targetId': 7,
            'arguments': [CLANG] + arguments + ['-c', SOURCE, '-o', 'bazel-out/fl_view.o'],
        }],
    }
    entries, left_out, owners = compile_commands.compile_commands(
        aquery, '/exec', '/base', 'linux_x64_debug-dbg'
    )
    self.assertEqual(left_out, {})
    self.assertEqual(owners, ['//engine/src/flutter/shell/platform/linux:flutter_linux'])
    self.assertEqual(len(entries), 1)
    return entries[0]

  def test_the_library_is_minus_i_and_the_sysroots_stay_system(self):
    entry = self.entry([
        '-nostdinc++',
        CONFIG,
        '-isystemexternal/+synced_deps+libcxxabi/include',
        '-isystemexternal/+synced_deps+libcxx/include',
        '-isystemexternal/+synced_deps+sysroot_linux_x64/usr/include/gtk-3.0',
    ])
    self.assertEqual(entry['directory'], '/exec')
    self.assertEqual(entry['file'], '/exec/' + SOURCE)
    self.assertEqual(
        entry['arguments'],
        [
            '/exec/' + CLANG,
            '-nostdinc++',
            CONFIG,
            # A repository's path through the output base, which lasts.
            '-I/base/external/+synced_deps+libcxxabi/include',
            '-I/base/external/+synced_deps+libcxx/include',
            '-isystem/base/external/+synced_deps+sysroot_linux_x64/usr/include/gtk-3.0',
            '-c',
            SOURCE,
            '-o',
            'bazel-out/fl_view.o',
        ],
    )


if __name__ == '__main__':
  unittest.main()
