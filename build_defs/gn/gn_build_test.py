#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of gn_build.py: the pieces of a wrapped GN build that run without GN.

The source root of links, args.gn, an archive's objects from GN's
description, the archiver's commands and the count of what it wrote, and
the compile commands made relative -- with the paths and the object names
of a Windows build beside the others', on any host.
"""

# The tests are of the script's pieces, which it keeps to itself.
# pylint: disable=protected-access

import importlib
import importlib.util
import json
import ntpath
import os
import posixpath
import sys
import tempfile
import unittest
import unittest.mock

import gn_build
import gn_build_windows


def write_file(path, text='x'):
  """Writes a file with the directories above it; its path."""
  os.makedirs(os.path.dirname(path) or '.', exist_ok=True)
  with open(path, 'w', encoding='utf-8') as stream:
    stream.write(text)
  return path


def two_targets():
  """Two targets' files: one under a directory of the root, one file placed by itself."""
  return [
      {
          'path':
              'flutter/third_party/dart',
          'base':
              'external/dart',
          'files': [
              write_file('external/dart/runtime/vm/os.cc', 'os'),
              write_file('external/dart/BUILD.gn', 'gn'),
          ],
      },
      {
          'path': 'build/bazel_wrap/BUILD.gn',
          'base': 'pkg/BUILD.gn',
          'files': [write_file('pkg/BUILD.gn', 'root')],
      },
  ]


class LinkTreeTest(unittest.TestCase):

  def setUp(self):
    self.tmp = tempfile.TemporaryDirectory()
    self.addCleanup(self.tmp.cleanup)
    self.previous = os.getcwd()
    self.addCleanup(os.chdir, self.previous)
    # An execution root: the inputs' paths are relative to it.
    os.chdir(self.tmp.name)
    self.root = os.path.join('scratch', 'root')
    self.tree = two_targets()

  def test_a_link_per_input_file_where_gn_expects_it(self):
    links = gn_build._link_tree(self.root, self.tree)
    vm_link = os.path.join(self.root, 'flutter', 'third_party', 'dart', 'runtime', 'vm', 'os.cc')
    placed = os.path.join(self.root, 'build', 'bazel_wrap', 'BUILD.gn')
    self.assertEqual(
        links,
        {vm_link,
         os.path.join(self.root, 'flutter', 'third_party', 'dart', 'BUILD.gn'), placed}
    )
    for link, text in ((vm_link, 'os'), (placed, 'root')):
      self.assertTrue(os.path.islink(link), link)
      # Relative, so that no path outside the execution root is in the tree.
      self.assertFalse(os.path.isabs(os.readlink(link)), link)
      with open(link, encoding='utf-8') as stream:
        self.assertEqual(stream.read(), text)

  def test_a_file_outside_its_targets_directory_is_refused(self):
    tree = self.tree
    tree[0]['files'].append(write_file('external/other/x.cc'))
    with self.assertRaises(SystemExit):
      gn_build._link_tree(self.root, tree)

  def test_a_root_that_is_there_is_refreshed_and_pruned(self):
    tree = self.tree
    links = gn_build._link_tree(self.root, tree)
    vm_link = os.path.join(self.root, 'flutter', 'third_party', 'dart', 'runtime', 'vm', 'os.cc')
    kept = os.lstat(vm_link)
    # A link that leads elsewhere, a file where a link belongs, a link of an
    # input that is gone, and the build directory with what ninja left.
    gn_link = os.path.join(self.root, 'flutter', 'third_party', 'dart', 'BUILD.gn')
    os.unlink(gn_link)
    os.symlink('elsewhere', gn_link)
    placed = os.path.join(self.root, 'build', 'bazel_wrap', 'BUILD.gn')
    os.unlink(placed)
    write_file(placed, 'a copy')
    stale = os.path.join(self.root, 'flutter', 'gone', 'old.cc')
    os.makedirs(os.path.dirname(stale))
    os.symlink('nowhere', stale)
    built = write_file(os.path.join(self.root, 'out', 'bazel', 'obj', 'a.o'))
    again = gn_build._link_tree(self.root, tree)
    self.assertEqual(again, links)
    # The link that was right is the same link.
    self.assertEqual(os.lstat(vm_link).st_ino, kept.st_ino)
    with open(gn_link, encoding='utf-8') as stream:
      self.assertEqual(stream.read(), 'gn')
    self.assertTrue(os.path.islink(placed))
    removed = gn_build._prune_tree(self.root, again, keep=('out',))
    self.assertEqual(removed, 1)
    self.assertFalse(os.path.lexists(stale))
    self.assertFalse(os.path.exists(os.path.dirname(stale)))
    self.assertTrue(os.path.exists(built))

  def test_a_link_to_a_directory_says_so(self):
    # Windows makes a link to a directory another kind of link; the word is
    # handed over on every host.
    os.makedirs('external/sdk/Include')
    tree = [{'path': 'flutter/sdk', 'base': 'external/sdk', 'files': ['external/sdk']}]
    with unittest.mock.patch.object(gn_build.os, 'symlink') as symlink:
      gn_build._link_tree(self.root, tree)
    self.assertEqual(symlink.call_args.kwargs, {'target_is_directory': True})
    tree = self.tree
    with unittest.mock.patch.object(gn_build.os, 'symlink') as symlink:
      gn_build._link_tree(self.root, tree)
    self.assertEqual({call.kwargs['target_is_directory'] for call in symlink.call_args_list},
                     {False})

  def test_where_an_input_is_inside_the_root(self):
    tree = self.tree
    # As GN writes a path of its root: with `/`, on every host.
    self.assertEqual(
        gn_build._tree_path(tree, 'external/dart/runtime/vm/os.cc'),
        'flutter/third_party/dart/runtime/vm/os.cc'
    )
    self.assertEqual(gn_build._tree_path(tree, 'pkg/BUILD.gn'), 'build/bazel_wrap/BUILD.gn')
    self.assertIsNone(gn_build._tree_path(tree, 'external/python/bin/python3'))


class InterpreterTest(unittest.TestCase):
  """GN is told of its scripts' interpreter by the interpreter's place in the root."""

  @staticmethod
  def tree(host, program):
    """A root's own files at its top, and an interpreter's among the host's tools."""
    return [
        {
            'path': '',
            'base': 'engine/src',
            'files': ['engine/src/.gn'],
        },
        {
            'path': 'flutter/buildtools/%s/cpython3' % host,
            'base': 'external/cpython3',
            'files': ['external/cpython3/' + program, 'external/cpython3/bin/python311.dll'],
        },
    ]

  def test_an_interpreter_of_the_tree_is_a_file_of_gns_root(self):
    # A Windows host's GN looks for `..\..\flutter\...\python3.exe`, the
    # path from the build directory, in its own working directory and along
    # PATH, and runs its first script with nothing. A file of the root it
    # finds, and it writes the path from the build directory by itself.
    self.assertEqual(
        gn_build._script_executable(
            self.tree('windows-x64', 'bin/python3.exe'),
            'external/cpython3/bin/python3.exe',
            r'C:\b\output\cqbq7di6\gn\1a2b3c4d\root\out\bazel',
            path=ntpath
        ), '//flutter/buildtools/windows-x64/cpython3/bin/python3.exe'
    )
    # The other hosts name theirs the same way.
    self.assertEqual(
        gn_build._script_executable(
            self.tree('linux-x64', 'bin/python3'),
            'external/cpython3/bin/python3',
            'bazel-out/k8-opt/bin/pkg/dart_sdk.gn/root/out/bazel',
            path=posixpath
        ), '//flutter/buildtools/linux-x64/cpython3/bin/python3'
    )

  def test_a_file_at_the_top_of_the_root(self):
    self.assertEqual(
        gn_build._script_executable(
            self.tree('linux-x64', 'bin/python3'), 'engine/src/.gn', 'root/out/bazel'
        ), '//.gn'
    )

  def test_an_interpreter_outside_the_tree_is_named_as_before(self):
    self.assertEqual(
        gn_build._script_executable(
            self.tree('linux-x64', 'bin/python3'),
            'external/other/bin/python3',
            'bazel-out/k8-opt/bin/pkg/dart_sdk.gn/root/out/bazel',
            path=posixpath
        ), '../../../../../../../../external/other/bin/python3'
    )


class SpellingTest(unittest.TestCase):
  """One file, one string: a link is recorded as a walk of the root meets it, on every host."""

  # A Windows host's roots: at the output base, where a build of Bazel's
  # layout has it, and beside the outputs as the rule names it, with `/`,
  # outside that layout.
  ROOTS = (
      r'C:\b\s\w\ir\x\t\bazel_ci\output\cqbq7di6\gn\1a2b3c4d\root',
      'bazel-out/x64_windows-dbg/bin/pkg/dart_sdk.gn\\root',
  )

  def test_a_windows_hosts_link_is_spelled_as_the_walk_spells_it(self):
    # Bazel writes a tree's places and its files with `/`. Left as they are
    # joined, no link's path is the string os.walk gives for it there, and
    # the pruning takes every link for a stale one.
    for root in self.ROOTS:
      link = gn_build._link_path(root, 'flutter/third_party/dart', 'runtime/vm/os.cc', path=ntpath)
      self.assertNotIn('/', link)
      self.assertTrue(link.endswith(r'\root\flutter\third_party\dart\runtime\vm\os.cc'), link)
      # The walk: the root as it was given, then the host's separator.
      directory = root + r'\flutter\third_party\dart\runtime\vm'
      self.assertEqual(gn_build._walked_path(directory, 'os.cc', path=ntpath), link)

  def test_a_file_placed_by_itself_and_the_root_itself(self):
    root = self.ROOTS[0]
    self.assertEqual(
        gn_build._link_path(root, 'build/bazel_wrap/BUILD.gn', path=ntpath),
        root + r'\build\bazel_wrap\BUILD.gn'
    )
    self.assertEqual(gn_build._link_path(root, '', '.gn', path=ntpath), root + r'\.gn')
    self.assertEqual(gn_build._link_path(root, '', path=ntpath), root)

  def test_the_other_hosts_paths_are_as_they_were_joined(self):
    root = 'bazel-out/k8-opt/bin/pkg/dart_sdk.gn/root'
    self.assertEqual(
        gn_build._link_path(root, 'flutter/third_party/dart', 'runtime/vm/os.cc', path=posixpath),
        root + '/flutter/third_party/dart/runtime/vm/os.cc'
    )
    self.assertEqual(
        gn_build._link_path(root, 'flutter/sdk', path=posixpath), root + '/flutter/sdk'
    )
    self.assertEqual(gn_build._link_path(root, '', path=posixpath), root)
    self.assertEqual(
        gn_build._walked_path(root + '/flutter', 'x.cc', path=posixpath), root + '/flutter/x.cc'
    )


class ArgsTest(unittest.TestCase):

  def test_args_gn_is_sorted_and_left_alone_when_it_is_right(self):
    with tempfile.TemporaryDirectory() as out_dir:
      gn_build._write_args(out_dir, {'target_os': '"win"', 'is_clang': 'true'})
      path = os.path.join(out_dir, 'args.gn')
      with open(path, encoding='utf-8') as stream:
        self.assertEqual(stream.read(), 'is_clang = true\ntarget_os = "win"\n')
      # GN regenerates when args.gn is newer than its build files.
      os.utime(path, (1, 1))
      gn_build._write_args(out_dir, {'is_clang': 'true', 'target_os': '"win"'})
      self.assertEqual(os.stat(path).st_mtime, 1)
      gn_build._write_args(out_dir, {'is_clang': 'false', 'target_os': '"win"'})
      self.assertNotEqual(os.stat(path).st_mtime, 1)


# GN's description of a small graph: two exported libraries, one of which
# depends on the other, a source set under each, a group between them, an
# executable, a boundary's library that no archive takes, and a library
# with nothing of its own.
DESC = {
    '//vm:libdart': {'type': 'static_library', 'deps': ['//vm:vm_set', '//vm:group(//tc:x64)']},
    '//vm:vm_set': {'type': 'source_set', 'deps': ['//icu:icuuc']},
    '//vm:group': {'type': 'group', 'deps': ['//platform:libplatform', '//bin:gen_snapshot']},
    '//platform:libplatform': {'type': 'static_library', 'deps': ['//platform:platform_set']},
    '//platform:platform_set': {'type': 'source_set', 'deps': []},
    '//bin:gen_snapshot': {'type': 'executable', 'deps': ['//bin:main_set']},
    '//bin:main_set': {'type': 'source_set', 'deps': []},
    '//icu:icuuc': {'type': 'static_library', 'deps': []},
    '//vm:empty': {'type': 'static_library', 'deps': ['//icu:icuuc']},
}


def source_outputs(suffix):
  """`gn desc * source_outputs` of DESC's targets, with objects of the suffix."""
  return {
      '//vm:libdart': {'source_outputs': {'//vm/api.cc': ['obj/vm/libdart.api' + suffix]}},
      '//vm:vm_set': {
          'source_outputs': {
              '//vm/os.cc': ['obj/vm/vm_set.os' + suffix],
              # Not an object: a compile's second output.
              '//vm/stub.S': ['obj/vm/vm_set.stub' + suffix, 'obj/vm/vm_set.stub.d'],
          }
      },
      '//platform:libplatform': {'source_outputs': {}},
      '//platform:platform_set': {
          'source_outputs': {'//platform/utils.cc': ['obj/platform/platform_set.utils' + suffix]}
      },
      '//bin:main_set': {'source_outputs': {'//bin/main.cc': ['obj/bin/main_set.main' + suffix]}},
      '//icu:icuuc': {'source_outputs': {'//icu/uc.cc': ['obj/icu/icuuc.uc' + suffix]}},
  }


def archive_objects(suffix, archives, boundaries=('//icu',)):
  """_archive_objects over DESC, whose objects have the suffix."""
  params = {'archives': archives, 'archive_boundaries': list(boundaries)}
  described = [DESC, source_outputs(suffix)]
  with unittest.mock.patch.object(gn_build, '_gn_desc', side_effect=described):
    return gn_build._archive_objects(params, 'gn', [], 'out')


class ArchiveObjectsTest(unittest.TestCase):

  def test_an_archive_holds_its_closure_up_to_the_next_archive(self):
    archives = {
        'bin/libdart.a': {'label': '//vm:libdart'},
        'bin/libplatform.a': {'label': '//platform:libplatform(//tc:x64)'},
    }
    for suffix in ('.o', '.obj'):
      objects = archive_objects(suffix, archives)
      # Its own and its source set's, through the group but not into the
      # other archive, the executable or the boundary.
      self.assertEqual(
          objects['bin/libdart.a'], (
              '//vm:libdart', [
                  'obj/vm/libdart.api' + suffix, 'obj/vm/vm_set.os' + suffix,
                  'obj/vm/vm_set.stub' + suffix
              ]
          )
      )
      self.assertEqual(
          objects['bin/libplatform.a'],
          ('//platform:libplatform', ['obj/platform/platform_set.utils' + suffix])
      )

  def test_no_archive_no_description(self):
    with unittest.mock.patch.object(gn_build, '_gn_desc') as desc:
      self.assertEqual(
          gn_build._archive_objects({'archives': {}, 'archive_boundaries': []}, 'gn', [], 'out'), {}
      )
    desc.assert_not_called()

  def test_an_object_two_archives_reach_is_refused(self):
    # Without the platform's archive exported, nothing stops libdart's walk
    # there; a second archive of the source set alone claims its object too.
    archives = {
        'bin/libdart.a': {'label': '//vm:libdart'},
        'bin/libset.a': {'label': '//platform:platform_set'},
    }
    desc = dict(DESC)
    desc['//vm:group'] = {'type': 'group', 'deps': ['//platform:libplatform']}
    desc['//platform:libplatform'] = {'type': 'source_set', 'deps': ['//platform:other_set']}
    desc['//platform:other_set'] = {'type': 'source_set', 'deps': []}
    outputs = source_outputs('.o')
    outputs['//platform:other_set'] = outputs['//platform:platform_set']
    params = {'archives': archives, 'archive_boundaries': ['//icu']}
    with unittest.mock.patch.object(gn_build, '_gn_desc', side_effect=[desc, outputs]):
      with self.assertRaises(SystemExit) as refused:
        gn_build._archive_objects(params, 'gn', [], 'out')
    self.assertIn('is reached from both', str(refused.exception))

  def test_an_archive_without_objects_and_a_label_gn_does_not_have(self):
    # A library of nothing but a boundary's objects.
    with self.assertRaises(SystemExit) as refused:
      archive_objects('.o', {'bin/libempty.a': {'label': '//vm:empty'}})
    self.assertIn('no object files for //vm:empty', str(refused.exception))
    with self.assertRaises(SystemExit) as refused:
      archive_objects('.o', {'bin/libnone.a': {'label': '//vm:none'}})
    self.assertIn('is not in the GN build', str(refused.exception))


class ArchiverTest(unittest.TestCase):

  def archive(self, archiver, listed, returncode=0):
    """_make_archives of two objects, the archiver a stand-in that lists `listed`: its commands."""
    with tempfile.TemporaryDirectory() as directory:
      out_dir = os.path.join(directory, 'out')
      os.makedirs(os.path.join(out_dir, 'obj'))
      for name in ('a.o', 'b.o'):
        with open(os.path.join(out_dir, 'obj', name), 'w', encoding='utf-8'):
          pass
      output = os.path.join(directory, 'bin', 'libdart.a')
      os.makedirs(os.path.dirname(output))
      # A file of an earlier run goes first.
      with open(output, 'w', encoding='utf-8'):
        pass
      params = {'ar': archiver}
      objects = {output: ('//vm:libdart', ['obj/b.o', 'obj/a.o'])}
      listing = unittest.mock.Mock(returncode=returncode, stdout=listed.encode())
      with unittest.mock.patch.object(gn_build, '_run') as run, \
          unittest.mock.patch.object(gn_build.subprocess, 'run', return_value=listing) as lists, \
          unittest.mock.patch.object(gn_build, '_log'):
        gn_build._make_archives(params, objects, out_dir)
        self.assertFalse(os.path.lexists(output))
        with open(os.path.join(out_dir, 'libdart.a.objects'), encoding='utf-8') as stream:
          self.assertEqual(stream.read(), 'obj/a.o\nobj/b.o\n')
        self.assertEqual(run.call_args.kwargs, {'cwd': out_dir})
        self.assertEqual(lists.call_args.kwargs['cwd'], out_dir)
        return run.call_args.args[0], lists.call_args.args[0]

  def test_the_archive_is_made_in_the_build_directory_and_counted(self):
    archiver = os.path.abspath(os.path.join('clang', 'bin', 'llvm-ar'))
    write, lists = self.archive(archiver, 'a.o\nb.o\n')
    self.assertEqual(write[:2], [archiver, 'rcsD'])
    self.assertTrue(os.path.isabs(write[2]))
    self.assertEqual(write[3], '@libdart.a.objects')
    self.assertEqual(lists, [archiver, 't', write[2]])
    # A Windows host's llvm-ar says its members with that host's line ends.
    write, lists = self.archive(archiver + '.exe', 'a.obj\r\nb.obj\r\n')
    self.assertEqual(write[:2], [archiver + '.exe', 'rcsD'])
    self.assertEqual(lists[:2], [archiver + '.exe', 't'])

  def test_an_archive_that_lacks_a_member_is_refused(self):
    archiver = os.path.abspath(os.path.join('clang', 'bin', 'llvm-ar'))
    for listed, returncode in (('a.o\n', 0), ('', 0), ('a.o\nb.o\n', 1)):
      with self.assertRaises(SystemExit) as refused:
        self.archive(archiver, listed, returncode)
      self.assertIn('for 2 objects of //vm:libdart', str(refused.exception))


class CompileCommandsTest(unittest.TestCase):

  def test_the_execution_root_goes_from_the_commands(self):
    commands = [{
        'directory': '/work/execroot/scratch/root/out/bazel',
        'command': 'clang++ -fdebug-prefix-map=/work/execroot/scratch/root=. -c ../../a.cc',
        'file': '../../a.cc',
    }]
    with unittest.mock.patch.object(gn_build.os, 'sep', '/'):
      self.assertEqual(
          gn_build._relative_compile_commands(commands, 'scratch/root/out/bazel', '/work/execroot'),
          [{
              'directory': 'scratch/root/out/bazel',
              'command': 'clang++ -fdebug-prefix-map=scratch/root=. -c ../../a.cc',
              'file': '../../a.cc',
          }]
      )

  def test_a_windows_root_goes_in_either_spelling(self):
    commands = [{
        'directory': 'C:\\b\\execroot\\scratch\\root\\out\\bazel',
        'command': (
            'clang-cl.exe /c ../../a.cc /FoC:\\b\\execroot\\scratch\\root\\out\\bazel\\a.obj '
            '-IC:/b/execroot/scratch/root/gen'
        ),
        'file': '../../a.cc',
    }]
    with unittest.mock.patch.object(gn_build.os, 'sep', '\\'):
      relative = gn_build._relative_compile_commands(
          commands, 'scratch\\root\\out\\bazel', 'C:\\b\\execroot'
      )
    self.assertEqual(
        relative[0]['command'],
        'clang-cl.exe /c ../../a.cc /Foscratch\\root\\out\\bazel\\a.obj -Iscratch/root/gen'
    )
    self.assertEqual(relative[0]['directory'], 'scratch\\root\\out\\bazel')


class ScratchDirectoryTest(unittest.TestCase):
  """Where the GN root is made: beside the outputs, or at the output base on a Windows host."""

  SCRATCH = 'bazel-out/x64_windows-dbg/bin/engine/src/flutter/build/bazel/dart_wrap/dart_sdk.gn'
  # A CI machine's execution root for a test step, and the one a longer
  # home gives.
  EXECROOTS = (
      r'C:\b\s\w\ir\x\t\bazel_ci\output\cqbq7di6\execroot\_main',
      r'C:\b\s\w\ir\x\t\wpgxcjaiwk\b\output\cqbq7di6\execroot\_main',
  )

  def test_every_other_host_keeps_the_rules_directory(self):
    self.assertEqual(
        gn_build._scratch_directory(self.SCRATCH, '/base/execroot/_main', False), self.SCRATCH
    )

  def test_a_windows_host_gets_a_short_one_at_the_output_base(self):
    for execroot in self.EXECROOTS:
      base = ntpath.dirname(ntpath.dirname(execroot))
      directory = gn_build._scratch_directory(self.SCRATCH, execroot, True, path=ntpath)
      self.assertEqual(ntpath.dirname(directory), ntpath.join(base, 'gn'))
      self.assertRegex(ntpath.basename(directory), '^[0-9a-f]{8}$')
      # The same name, the same place; another configuration's, another.
      self.assertEqual(
          directory, gn_build._scratch_directory(self.SCRATCH, execroot, True, path=ntpath)
      )
      other = self.SCRATCH.replace('-dbg', '-opt')
      self.assertNotEqual(
          directory, gn_build._scratch_directory(other, execroot, True, path=ntpath)
      )
      # What it is for. Under the rule's directory the Dart tree's deepest
      # file (185 characters under the root) and the VM's longest object
      # file (126) are over what a Windows program opens; here they are not.
      beside = ntpath.join(execroot, ntpath.normpath(self.SCRATCH), 'root')
      self.assertGreater(len(ntpath.join(beside, 'x' * 185)), 259)
      self.assertGreater(len(ntpath.join(beside, 'x' * 126)), 259)
      self.assertLess(len(ntpath.join(directory, 'root', 'x' * 185)), 260)

  def test_outside_bazels_layout_the_rules_directory_stays(self):
    self.assertEqual(
        gn_build._scratch_directory(self.SCRATCH, r'C:\work\checkout', True, path=ntpath),
        self.SCRATCH
    )


class ReproxyTest(unittest.TestCase):
  """reclient's proxy around a wrapped build: what each host's is given, without starting one."""

  def setUp(self):
    directory = tempfile.TemporaryDirectory()
    self.addCleanup(directory.cleanup)
    # A task's directory: the checkout, and Bazel's output user root with an
    # output base whose execution root is the action's working directory.
    self.task = os.path.realpath(directory.name)
    self.checkout = os.path.join(self.task, 'cache', 'builder', 'engine', 'src')
    self.user_root = os.path.join(self.task, 'x', 't', 'bazel_ci', 'output')
    self.execroot = os.path.join(self.user_root, 'base', 'execroot', '_main')
    self.scratch = os.path.join(self.user_root, 'base', 'gn', '0123abcd')
    self.root = os.path.join(self.scratch, 'root')
    os.makedirs(self.execroot)
    self.params = {
        'reclient_dir': os.path.join(self.execroot, 'external', 'reclient'),
        'bootstrap_cfg': os.path.join(self.execroot, 'external', 'cfgs', 'reclient-win.cfg'),
    }

  def package(self, record=True):
    """GN's script linked under the root from the checkout, where its record names the package."""
    script = write_file(os.path.join(self.checkout, 'build', 'vs_toolchain.py'))
    place = os.path.join(self.checkout, 'flutter', 'third_party', 'vs_files', '27370823e7')
    os.makedirs(place)
    if record:
      write_file(
          os.path.join(self.checkout, 'build', 'new_win_toolchain.json'),
          json.dumps({'path': place, 'version': '2022'})
      )
    os.makedirs(os.path.join(self.root, 'build'))
    os.symlink(script, os.path.join(self.root, 'build', 'vs_toolchain.py'))

  def linked_repository(self):
    """reclient's repository behind a link under the execution root, as Bazel lays it; its place."""
    place = os.path.join(self.user_root, 'base', 'external', 'reclient')
    os.makedirs(place)
    os.makedirs(os.path.dirname(self.params['reclient_dir']))
    os.symlink(place, self.params['reclient_dir'], target_is_directory=True)
    return place

  def compiler(self, place=None, headers=True):
    """clang-cl linked under the root from a package, the checkout's unless told; its place."""
    package = place or os.path.join(self.checkout, 'flutter', 'buildtools', 'windows-x64', 'clang')
    program = write_file(os.path.join(package, 'bin', 'clang-cl.exe'))
    if headers:
      write_file(os.path.join(package, 'lib', 'clang', '24', 'include', 'intrin0.h'))
    link = os.path.join(
        self.root, 'flutter', 'buildtools', 'windows-x64', 'clang', 'bin', 'clang-cl.exe'
    )
    os.makedirs(os.path.dirname(link))
    os.symlink(program, link)
    return package

  def test_a_windows_hosts_environment_file_is_at_the_user_root(self):
    execroot = r'C:\b\s\w\ir\x\t\bazel_ci\output\cqbq7di6\execroot\_main'
    self.assertEqual(
        gn_build_windows.wrap_rbe_env_path(execroot, path=ntpath),
        r'C:\b\s\w\ir\x\t\bazel_ci\output\wrap_rbe_env.json'
    )
    # Outside Bazel's layout there is no telling where it would be.
    self.assertIsNone(gn_build_windows.wrap_rbe_env_path(r'C:\work\checkout', path=ntpath))

  @unittest.skipIf(gn_build.pwd is None, 'a host without pwd has no such home directory')
  def test_the_other_hosts_environment_file_is_in_the_home(self):
    path = gn_build._wrap_rbe_env_path()
    self.assertTrue(path.endswith(os.path.join(os.sep, gn_build.WRAP_RBE_ENV_FILE)), path)

  def test_a_windows_hosts_exec_root_holds_the_root_and_the_package(self):
    self.package()
    self.assertEqual(gn_build_windows.rbe_exec_root(self.root), self.task)

  def test_without_the_packages_record_there_is_no_exec_root(self):
    self.assertIsNone(gn_build_windows.rbe_exec_root(self.root))
    self.package(record=False)
    self.assertIsNone(gn_build_windows.rbe_exec_root(self.root))
    # A record that is no record of a package.
    record = os.path.join(self.checkout, 'build', 'new_win_toolchain.json')
    for text in ('', '[]', '{"version": "2022"}'):
      write_file(record, text)
      self.assertIsNone(gn_build_windows.rbe_exec_root(self.root), text)

  def test_a_windows_hosts_proxy(self):
    self.package()
    # The file bazel_ci.py writes there, at the output user root.
    written = write_file(
        os.path.join(self.user_root, gn_build_windows.WRAP_RBE_ENV_NAME),
        json.dumps({'GCE_METADATA_HOST': '127.0.0.1:38553', 'RBE_use_gce_credentials': 'true'})
    )
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('GOOGLE_APPLICATION_CREDENTIALS', None)
      proxy = gn_build.Reproxy(self.params, self.scratch, windows=True, execroot=self.execroot)
    self.assertEqual(proxy.credentials, written)
    self.assertEqual(proxy.env['GCE_METADATA_HOST'], '127.0.0.1:38553')
    self.assertEqual(os.path.basename(proxy.bootstrap), 'bootstrap.exe')
    self.assertEqual(os.path.basename(proxy.reproxy), 'reproxy.exe')
    # A pipe of its own: the recipe's proxy has reproxy.pipe.
    self.assertRegex(proxy.address, r'^pipe://reproxy-[0-9]+\.pipe$')
    self.assertEqual(proxy.env['RBE_server_address'], proxy.address)
    logs = os.path.join(self.scratch, 'reproxy')
    self.assertEqual(proxy.env['RBE_log_dir'], logs)
    self.assertEqual(proxy.env['TMP'], os.path.join(logs, 'tmp'))
    self.assertEqual(proxy.env['TEMP'], proxy.env['TMP'])
    self.assertTrue(os.path.isdir(proxy.env['TMP']))
    # Its record of the compiles is the whole one there, with the files sent.
    self.assertEqual(proxy.env['RBE_log_format'], 'text')
    # GN is told the address and the exec root, the latter with slashes.
    self.assertEqual(
        proxy.gn_args(self.root), {
            'rbe_exec_root': '"%s"' % self.task.replace('\\', '/'),
            'rbe_server_address': '"%s"' % proxy.address,
        }
    )

  def test_gn_is_told_of_the_compiler_where_it_really_is(self):
    self.package()
    package = self.compiler()
    # The root has it by a link; its own headers are beside the real one,
    # and that is where a worker's compiler is to look for them.
    self.assertEqual(gn_build_windows.clang_base_path(self.root, self.task), package)
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('GOOGLE_APPLICATION_CREDENTIALS', None)
      proxy = gn_build.Reproxy(self.params, self.scratch, windows=True, execroot=self.execroot)
    args = proxy.gn_args(self.root)
    self.assertEqual(args['clang_base_path'], '"%s"' % package.replace('\\', '/'))
    self.assertEqual(sorted(args), ['clang_base_path', 'rbe_exec_root', 'rbe_server_address'])

  def test_a_compiler_that_cannot_be_placed_stays_gns_own(self):
    self.package()
    # Headers under the root and no compiler there.
    write_file(
        os.path.join(
            self.root, 'flutter', 'buildtools', 'windows-x64', 'clang', 'lib', 'clang', '24',
            'include', 'stddef.h'
        )
    )
    self.assertIsNone(gn_build_windows.clang_base_path(self.root, self.task))
    # A compiler whose real place has none of its own headers beside it.
    self.compiler(headers=False)
    self.assertIsNone(gn_build_windows.clang_base_path(self.root, self.task))
    self.assertNotIn('clang_base_path', gn_build_windows.gn_args(self.root, 'pipe://p'))

  def test_a_compiler_outside_the_exec_root_stays_gns_own(self):
    self.package()
    elsewhere = tempfile.TemporaryDirectory()
    self.addCleanup(elsewhere.cleanup)
    package = self.compiler(place=os.path.join(os.path.realpath(elsewhere.name), 'clang'))
    # reclient would take neither the compiler nor its headers from there.
    self.assertIsNone(gn_build_windows.clang_base_path(self.root, self.task))
    self.assertNotIn('clang_base_path', gn_build_windows.gn_args(self.root, 'pipe://p'))
    # Under an exec root that holds it too, it is named.
    wide = os.path.commonpath([self.task, package])
    self.assertEqual(gn_build_windows.clang_base_path(self.root, wide), package)

  def test_a_windows_hosts_programs_by_their_real_paths(self):
    # Started through the execution root's link, reproxy does not find the
    # scanner that is beside it.
    place = self.linked_repository()
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('GOOGLE_APPLICATION_CREDENTIALS', None)
      proxy = gn_build.Reproxy(self.params, self.scratch, windows=True, execroot=self.execroot)
    self.assertEqual(proxy.bootstrap, os.path.join(place, 'bootstrap.exe'))
    self.assertEqual(proxy.reproxy, os.path.join(place, 'reproxy.exe'))
    self.assertEqual(
        gn_build_windows.programs(self.params['reclient_dir']), (proxy.bootstrap, proxy.reproxy)
    )

  def test_a_windows_hosts_part_is_the_file_beside_the_script(self):
    # Loaded by its place, not by its name: an action's script has no
    # module path of its own.
    loaded = gn_build._windows_host()
    self.assertEqual(os.path.realpath(loaded.__file__), os.path.realpath(gn_build_windows.__file__))
    self.assertEqual(loaded.address(41), 'pipe://reproxy-41.pipe')
    self.assertEqual(loaded.environment('t'), {'TMP': 't', 'TEMP': 't', 'RBE_log_format': 'text'})

  def test_a_windows_hosts_proxy_without_exec_root_or_credentials(self):
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('GOOGLE_APPLICATION_CREDENTIALS', None)
      proxy = gn_build.Reproxy(self.params, self.scratch, windows=True, execroot=self.execroot)
      # No record of a package under the root: no arguments, and no proxy.
      self.assertIsNone(proxy.gn_args(self.root))
      # No file at the output user root: it does not start, and says where
      # the file would be.
      self.assertIsNone(proxy.credentials)
      with unittest.mock.patch.object(gn_build, '_log') as log:
        self.assertFalse(proxy.start())
      said = log.call_args[0][0]
      self.assertIn(os.path.join(self.user_root, gn_build_windows.WRAP_RBE_ENV_NAME), said)
      self.assertIn('the build runs without RBE', said)

  @unittest.skipIf(gn_build.pwd is None, "another host's proxy asks who runs it")
  def test_the_other_hosts_proxy(self):
    self.linked_repository()
    written = write_file(os.path.join(self.task, 'home', 'wrap_rbe_env.json'), '{"A": 1}')
    # A Windows host's part is none of theirs: it is not even loaded.
    loads = unittest.mock.patch.object(gn_build, '_windows_host', side_effect=AssertionError)
    with unittest.mock.patch.object(gn_build, '_wrap_rbe_env_path', return_value=written), loads:
      proxy = gn_build.Reproxy(self.params, self.scratch)
    self.assertIsNone(proxy.host)
    self.assertEqual(proxy.credentials, written)
    self.assertEqual(proxy.env['A'], '1')
    # The programs as the rule names them, through the execution root.
    self.assertEqual(proxy.bootstrap, os.path.join(self.params['reclient_dir'], 'bootstrap'))
    self.assertEqual(proxy.reproxy, os.path.join(self.params['reclient_dir'], 'reproxy'))
    self.assertEqual(proxy.address, 'unix:///tmp/reproxy-%d.sock' % os.getpid())
    self.assertEqual(proxy.env['RBE_server_address'], proxy.address)
    tmp = os.path.join(self.scratch, 'reproxy', 'tmp')
    self.assertEqual((proxy.env['GOMA_TMP_DIR'], proxy.env['TMPDIR']), (tmp, tmp))
    self.assertTrue(proxy.env['USER'])
    # The record without the files sent, as it was.
    self.assertEqual(proxy.env['RBE_log_format'], 'reducedtext')
    # The rewrapper takes the address from the environment there, and GN's
    # root is the exec root: no argument of the host's.
    self.assertEqual(proxy.gn_args(self.root), {})


class HostTest(unittest.TestCase):

  def test_the_module_loads_where_there_is_no_pwd(self):
    # Windows has no such module; only the reclient proxy asks it.
    with unittest.mock.patch.dict(sys.modules, {'pwd': None}):
      module = importlib.reload(gn_build)
      try:
        self.assertIsNone(module.pwd)
        with tempfile.TemporaryDirectory() as out_dir:
          module._write_args(out_dir, {'is_clang': 'true'})
          self.assertEqual(json.dumps(sorted(os.listdir(out_dir))), '["args.gn"]')
      finally:
        sys.modules.pop('pwd', None)
    # Back as the host has it: with the module where there is one.
    self.assertEqual(
        importlib.reload(gn_build).pwd is None,
        importlib.util.find_spec('pwd') is None
    )


if __name__ == '__main__':
  unittest.main()
