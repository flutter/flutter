#!/usr/bin/env python3
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of compile_commands.py: the database's arguments, and how it spells a source.

    python3 compile_commands_test.py
"""

import json
import os
import shutil
import sys
import tempfile
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import compile_commands  # pylint: disable=wrong-import-position

CONFIG = '-Iengine/src/flutter/build/secondary/flutter/third_party/libcxx/config'
CLANG = 'engine/src/flutter/buildtools/linux-x64/clang/bin/clang++'
SOURCE = 'engine/src/flutter/shell/platform/linux/fl_view.cc'
OBJC_SOURCE = 'engine/src/flutter/fml/platform/darwin/paths_darwin.mm'


class FakeBazel:
  """A Bazel whose commands are recorded and answered here."""

  def __init__(self, answers):
    self.answers = answers
    self.commands = []

  def run(self, command, arguments, capture_output=False):
    self.commands.append((command, list(arguments), capture_output))
    return self.answers.get(command)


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
        aquery, '/exec', '/base', '/checkout', 'linux_x64_debug-dbg'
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
    self.assertEqual(entry['file'], '/checkout/' + SOURCE)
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


def write(path):
  """Writes a source file at `path`, with its directories; the path."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with open(path, 'w', encoding='utf-8') as stream:
    stream.write('// a source\n')
  return path


def entries_of(actions):
  """compile_commands' answer for a query's (mnemonic, target's id, source) actions."""
  aquery = {
      'configuration': [{'id': 1, 'mnemonic': 'macos_arm64_debug-opt'}],
      'targets': [{'id': 7, 'label': '//engine/src/flutter/fml:fml'},
                  {'id': 8, 'label': '//engine/src/flutter/fml:fml_objc'}],
      'actions': [{
          'mnemonic': mnemonic,
          'configurationId': 1,
          'targetId': target,
          'arguments': [CLANG, '-c', source, '-o', 'bazel-out/out.o'],
      } for mnemonic, target, source in actions],
  }
  return compile_commands.compile_commands(
      aquery, '/exec', '/base', '/checkout', 'macos_arm64_debug-opt'
  )


class CompilesTest(unittest.TestCase):
  """Which actions of a query are compiles: the C++ rules' and flutter_objc_library's."""

  def test_an_objective_c_compile_is_an_entry_like_a_cc_librarys(self):
    entries, left_out, owners = entries_of([
        ('CppCompile', 7, 'engine/src/flutter/fml/file.cc'),
        ('ObjcCompile', 8, OBJC_SOURCE),
    ])
    self.assertEqual(left_out, {})
    self.assertEqual([entry['file'] for entry in entries],
                     ['/checkout/engine/src/flutter/fml/file.cc', '/checkout/' + OBJC_SOURCE])
    self.assertEqual(
        entries[1]['arguments'], ['/exec/' + CLANG, '-c', OBJC_SOURCE, '-o', 'bazel-out/out.o']
    )
    # Its owner is built with the others', for the headers its compile includes.
    self.assertEqual(owners, ['//engine/src/flutter/fml:fml', '//engine/src/flutter/fml:fml_objc'])

  def test_an_action_of_another_kind_is_none(self):
    # A query for the compiles alone returns no other; one that does is not
    # taken for a compile by its arguments.
    entries, left_out, owners = entries_of([
        ('CppLink', 7, 'engine/src/flutter/fml/file.cc'),
        ('ObjcLink', 8, OBJC_SOURCE),
        ('Genrule', 7, 'engine/src/flutter/fml/generated.cc'),
    ])
    self.assertEqual((entries, left_out, owners), ([], {}, []))

  def test_the_query_asks_for_both_kinds(self):
    bazel = FakeBazel({'aquery': '{}'})
    self.assertEqual(
        compile_commands._aquery(bazel, ['//a:b', '//c:d']),  # pylint: disable=protected-access
        {},
    )
    query = 'mnemonic("CppCompile|ObjcCompile", deps(//a:b + //c:d))'
    self.assertEqual(bazel.commands, [('aquery', ['--output=jsonproto', query], True)])


class CheckoutPathTest(unittest.TestCase):
  """A source as the checkout spells it, whatever the execution root holds."""

  def setUp(self):
    # A Mac's temporary directory is itself behind a link: every path here
    # is spelled as the file system resolves it.
    self.directory = os.path.realpath(tempfile.mkdtemp(prefix='compile_commands_test'))
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    self.workspace = os.path.join(self.directory, 'checkout')
    self.base = os.path.join(self.directory, 'base')
    # An output base whose server has analysed and built nothing: the
    # repositories are there, the execution root is not.
    self.root = os.path.join(self.base, 'execroot', '_main')
    write(os.path.join(self.workspace, SOURCE))

  def path(self, relative):
    return compile_commands._checkout_path(  # pylint: disable=protected-access
        self.root, self.base, self.workspace, relative
    )

  def test_a_main_repository_source_without_the_roots_links(self):
    self.assertFalse(os.path.lexists(self.root))
    self.assertEqual(self.path(SOURCE), os.path.join(self.workspace, SOURCE))

  def test_the_same_spelling_once_a_build_has_planted_the_links(self):
    before = self.path(SOURCE)
    os.makedirs(self.root)
    os.symlink(os.path.join(self.workspace, 'engine'), os.path.join(self.root, 'engine'))
    self.assertEqual(self.path(SOURCE), before)
    # What the path through the execution root resolves to, when it does.
    self.assertEqual(os.path.realpath(os.path.join(self.root, SOURCE)), before)

  def test_a_link_inside_the_checkout_is_resolved(self):
    real = write(os.path.join(self.directory, 'elsewhere', 'tree', 'a.cc'))
    os.symlink(os.path.dirname(real), os.path.join(self.workspace, 'linked'))
    self.assertEqual(self.path('linked/a.cc'), real)

  def test_a_synced_repositorys_source_through_the_output_base(self):
    # The repository is a directory of links into the checkout; the
    # execution root's own link to it is one command's.
    real = write(os.path.join(self.workspace, 'engine', 'src', 'third_party', 'lib', 'a.cc'))
    repository = os.path.join(self.base, 'external', '+synced_deps+lib')
    os.makedirs(os.path.dirname(repository))
    os.symlink(os.path.dirname(real), repository)
    self.assertEqual(self.path('external/+synced_deps+lib/a.cc'), real)
    # Not a file of that path in the workspace, were there one.
    write(os.path.join(self.workspace, 'external', '+synced_deps+lib', 'a.cc'))
    self.assertEqual(self.path('external/+synced_deps+lib/a.cc'), real)

  def test_a_generated_source_stays_under_the_execution_root(self):
    relative = 'bazel-out/linux_x64_debug-opt/bin/engine/src/flutter/assets/_fixtures.cc'
    self.assertEqual(self.path(relative), os.path.join(self.root, relative))
    # Not a file of that path in the workspace, were there one.
    write(os.path.join(self.workspace, relative))
    self.assertEqual(self.path(relative), os.path.join(self.root, relative))


# `bazel info`, the lines this tool reads among those Bazel prints.
INFO = """bazel-bin: %(base)s/execroot/_main/bazel-out/linux_x64_debug-opt/bin
bazel-testlogs: %(base)s/execroot/_main/bazel-out/linux_x64_debug-opt/testlogs
character-encoding: file.encoding = ISO-8859-1, defaultCharset = ISO-8859-1
execution_root: %(base)s/execroot/_main
output_base: %(base)s
output_path: %(base)s/execroot/_main/bazel-out
package_path: %%workspace%%
release: release 8.8.1
workspace: %(workspace)s
"""


class InfoTest(unittest.TestCase):

  def test_the_roots_the_workspace_and_the_builds_directory(self):
    bazel = FakeBazel({'info': INFO % {'base': '/base', 'workspace': '/checkout'}})
    self.assertEqual(
        compile_commands._info(bazel),  # pylint: disable=protected-access
        ('/base/execroot/_main', '/base', '/checkout', 'linux_x64_debug-opt'),
    )
    self.assertEqual(bazel.commands, [('info', [], True)])


class MainTest(unittest.TestCase):
  """The database as the tool writes it, with Bazel's answers given here."""

  def setUp(self):
    self.directory = os.path.realpath(tempfile.mkdtemp(prefix='compile_commands_test'))
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    self.workspace = os.path.join(self.directory, 'checkout')
    self.base = os.path.join(self.directory, 'base')
    write(os.path.join(self.workspace, SOURCE))
    self.aquery = {
        'configuration': [{'id': 1, 'mnemonic': 'linux_x64_debug-opt'}],
        'targets': [{'id': 7, 'label': '//engine/src/flutter/shell/platform/linux:flutter_linux'}],
        'actions': [{
            'mnemonic': 'CppCompile',
            'configurationId': 1,
            'targetId': 7,
            'arguments': [CLANG, '-c', SOURCE, '-o', 'bazel-out/fl_view.o'],
        }],
    }

  def test_a_new_output_bases_database_names_the_checkouts_file(self):
    # Bazel has answered the query and built nothing: no execution root.
    bazel = FakeBazel({
        'aquery': json.dumps(self.aquery),
        'info': INFO % {'base': self.base, 'workspace': self.workspace},
    })
    out = os.path.join(self.directory, 'out')
    with unittest.mock.patch.object(compile_commands, 'Bazel', return_value=bazel), \
        unittest.mock.patch.object(compile_commands, '_bazel', return_value='bazel'), \
        unittest.mock.patch('builtins.print'):
      self.assertEqual(compile_commands.main(['--out', out]), 0)
    self.assertFalse(os.path.lexists(os.path.join(self.base, 'execroot')))
    with open(os.path.join(out, 'compile_commands.json'), encoding='utf-8') as stream:
      entries = json.load(stream)
    self.assertEqual([entry['file'] for entry in entries], [os.path.join(self.workspace, SOURCE)])
    self.assertEqual(entries[0]['directory'], os.path.join(self.base, 'execroot', '_main'))
    self.assertEqual([command[0] for command in bazel.commands], ['aquery', 'info'])


if __name__ == '__main__':
  unittest.main()
