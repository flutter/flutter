#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of install_files.py: an install's files laid into a build directory."""

import contextlib
import io
import json
import os
import shutil
import stat
import tempfile
import unittest
import unittest.mock

import install_files

# The manifest's runfiles path in these tests, and the staging directory's.
MANIFEST = 'pkg/host_debug.install.json'
STAGING = 'host_debug.files'

# A Windows image's first bytes: what modes.py takes for a program.
PROGRAM = b'MZ\x90\x00 a program'


def can_symlink(directory):
  """Whether this host lets the test make a symbolic link in `directory`."""
  link = os.path.join(directory, 'probe_link')
  try:
    os.symlink('nothing', link)
  except (OSError, NotImplementedError):
    return False
  os.remove(link)
  return True


def write(path, content):
  """Writes a file of `content` at `path`, with the directories it needs."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with open(path, 'wb') as file:
    file.write(content)


def read_only(path):
  """Takes the write permission off `path`, as an action's output has none."""
  os.chmod(path, stat.S_IMODE(os.stat(path).st_mode) & ~0o222)


class InstallFilesTestCase(unittest.TestCase):
  """A runfiles tree and a checkout in a temporary directory."""

  def setUp(self):
    temp = tempfile.TemporaryDirectory()
    self.addCleanup(temp.cleanup)
    self.temp = temp.name
    self.stages = 0
    self.root = None
    self.checkout = os.path.join(temp.name, 'checkout')
    os.makedirs(self.checkout)
    self.environ = {'BUILD_WORKSPACE_DIRECTORY': self.checkout}

  def stage(self, entries):
    """Lays a runfiles tree for `entries` and writes its manifest; the manifest's path.

    An entry is (kind, path, content): a file's bytes, a directory's files
    by their paths in it, a symlink's target. Staged files are read-only,
    as the outputs of Bazel's actions are. Each call lays a tree of its
    own (`self.root`), as each run of an install has.
    """
    self.stages += 1
    self.root = os.path.join(self.temp, str(self.stages), 'host_debug.bat.runfiles', '_main')
    targets = []
    for index, (kind, _, content) in enumerate(entries):
      staged = os.path.join(self.root, STAGING, str(index))
      if kind == 'file':
        write(staged, content)
        read_only(staged)
      elif kind == 'directory':
        os.makedirs(staged)
        for name, data in content.items():
          write(os.path.join(staged, name), data)
          read_only(os.path.join(staged, name))
      else:
        targets.append(f'{index}\t{content}\n')
    manifest = {
        'name': 'host_debug',
        'manifest': MANIFEST,
        'default': 'engine/src/out/ci/host_debug',
        'staging': STAGING,
        'entries': [[kind, path] for kind, path, _ in entries],
    }
    if targets:
      manifest['symlink_targets'] = STAGING + '/symlink_targets'
      write(os.path.join(self.root, STAGING, 'symlink_targets'), ''.join(targets).encode())
    path = os.path.join(self.root, *MANIFEST.split('/'))
    write(path, json.dumps(manifest).encode())
    return path

  def install(self, entries, argument=None):
    """Runs the install of `entries`; the destination."""
    dest, count = install_files.install(self.stage(entries), argument, self.environ)
    self.assertEqual(count, len(entries))
    return dest

  def content(self, first, *rest):
    """The bytes of the file at the path the words make."""
    self.assertTrue(os.path.isfile(os.path.join(first, *rest)), rest)
    with open(os.path.join(first, *rest), 'rb') as file:
      return file.read()


class DestinationTest(InstallFilesTestCase):

  def test_the_default_is_under_the_checkout(self):
    dest = self.install([('file', 'a.txt', b'a')])
    self.assertEqual(dest, os.path.join(self.checkout, 'engine/src/out/ci/host_debug'))
    self.assertEqual(self.content(dest, 'a.txt'), b'a')

  def test_a_relative_argument_is_under_the_checkout(self):
    dest = self.install([('file', 'a.txt', b'a')], argument='engine/src/out/elsewhere')
    self.assertEqual(dest, os.path.join(self.checkout, 'engine/src/out/elsewhere'))
    self.assertEqual(self.content(dest, 'a.txt'), b'a')

  def test_an_absolute_argument_is_taken_as_it_is(self):
    elsewhere = os.path.join(os.path.dirname(self.checkout), 'elsewhere')
    dest = self.install([('file', 'a.txt', b'a')], argument=elsewhere)
    self.assertEqual(dest, elsewhere)
    self.assertEqual(self.content(elsewhere, 'a.txt'), b'a')

  def test_without_the_checkout_it_does_not_run(self):
    manifest = self.stage([('file', 'a.txt', b'a')])
    with self.assertRaisesRegex(install_files.InstallError, 'host_debug runs under bazel run'):
      install_files.install(manifest, None, {})

  def test_the_manifest_is_at_its_own_path_of_the_tree(self):
    manifest = self.stage([('file', 'a.txt', b'a')])
    moved = os.path.join(self.root, 'moved.json')
    os.replace(manifest, moved)
    with self.assertRaisesRegex(install_files.InstallError, 'is not at ' + MANIFEST):
      install_files.install(moved, None, self.environ)


class LayTest(InstallFilesTestCase):

  def test_files_and_a_directory_with_what_is_in_it(self):
    dest = self.install([
        ('file', 'zip_archives/windows-x64/artifacts.zip', b'archive'),
        ('directory', 'gen/pkg', {'lib/a.dart': b'a', 'pubspec.yaml': b'name'}),
        ('file', 'flutter_tester.exe', PROGRAM),
    ])
    self.assertEqual(self.content(dest, 'zip_archives/windows-x64/artifacts.zip'), b'archive')
    self.assertEqual(self.content(dest, 'gen/pkg/lib/a.dart'), b'a')
    self.assertEqual(self.content(dest, 'gen/pkg/pubspec.yaml'), b'name')
    self.assertEqual(self.content(dest, 'flutter_tester.exe'), PROGRAM)

  def test_what_it_lays_can_be_written(self):
    # The staged files have no write permission; the next install, and the
    # recipe's clobber, must be able to replace and remove the copies.
    dest = self.install([
        ('file', 'a.txt', b'a'),
        ('directory', 'gen/pkg', {'lib/a.dart': b'a'}),
        ('file', 'tool.exe', PROGRAM),
    ])
    for path in ('a.txt', 'gen/pkg', 'gen/pkg/lib', 'gen/pkg/lib/a.dart', 'tool.exe'):
      self.assertTrue(os.access(os.path.join(dest, path), os.W_OK), path)

  @unittest.skipIf(os.name == 'nt', "a file's mode on Windows is whether it is read-only")
  def test_a_plain_file_is_0644_and_a_directory_0755(self):
    dest = self.install([
        ('file', 'a.txt', b'a'),
        ('file', 'tool.exe', PROGRAM),
        ('directory', 'gen/pkg', {'a.dart': b'a'}),
    ])
    modes = {
        path: stat.S_IMODE(os.stat(os.path.join(dest, path)).st_mode)
        for path in ('a.txt', 'tool.exe', 'gen/pkg', 'gen/pkg/a.dart')
    }
    self.assertEqual(
        modes, {'a.txt': 0o644, 'tool.exe': 0o644, 'gen/pkg': 0o755, 'gen/pkg/a.dart': 0o644}
    )

  @unittest.skipIf(os.name == 'nt', "a file's mode on Windows is whether it is read-only")
  def test_an_executable_output_that_is_a_program_is_0755(self):
    manifest = self.stage([('file', 'tool.exe', PROGRAM), ('file', 'a.txt', b'a')])
    for index in (0, 1):
      os.chmod(os.path.join(self.root, STAGING, str(index)), 0o555)
    dest, _ = install_files.install(manifest, None, self.environ)
    self.assertEqual(stat.S_IMODE(os.stat(os.path.join(dest, 'tool.exe')).st_mode), 0o755)
    self.assertEqual(stat.S_IMODE(os.stat(os.path.join(dest, 'a.txt')).st_mode), 0o644)

  def test_a_symlink_is_the_link_the_targets_file_names(self):
    if not can_symlink(self.checkout):
      self.skipTest('this host makes no symbolic links for the test')
    dest = self.install([
        ('file', 'Versions/A/Flutter', b'binary'),
        ('symlink', 'Versions/Current', 'A'),
        ('symlink', 'Flutter', 'Versions/Current/Flutter'),
    ])
    self.assertEqual(os.readlink(os.path.join(dest, 'Versions', 'Current')), 'A')
    self.assertEqual(os.readlink(os.path.join(dest, 'Flutter')), 'Versions/Current/Flutter')
    # Where a link leads is the host's to say. A Windows machine that makes
    # links laid the two with these texts and did not follow the second to
    # the file (a CI machine's run of this test). No install there has a
    # link -- they are an Apple framework's -- so there the texts are all
    # that is held.
    if os.name != 'nt':
      self.assertEqual(self.content(dest, 'Flutter'), b'binary')


class ReplaceTest(InstallFilesTestCase):

  def test_a_file_that_was_there_is_replaced(self):
    dest = self.install([('file', 'a.txt', b'old')])
    read_only(os.path.join(dest, 'a.txt'))
    self.install([('file', 'a.txt', b'new')])
    self.assertEqual(self.content(dest, 'a.txt'), b'new')

  def test_a_directory_is_replaced_whole(self):
    dest = self.install([('directory', 'gen/pkg', {'old.dart': b'old', 'lib/kept.dart': b'1'})])
    self.install([('directory', 'gen/pkg', {'lib/kept.dart': b'2'})])
    self.assertEqual(self.content(dest, 'gen/pkg/lib/kept.dart'), b'2')
    self.assertFalse(os.path.lexists(os.path.join(dest, 'gen/pkg/old.dart')))

  def test_a_read_only_tree_that_was_there_is_removed(self):
    dest = os.path.join(self.checkout, 'engine/src/out/ci/host_debug')
    stale = os.path.join(dest, 'gen', 'pkg', 'lib', 'stale.dart')
    write(stale, b'stale')
    for path in (stale, os.path.dirname(stale), os.path.dirname(os.path.dirname(stale))):
      read_only(path)
    self.install([('directory', 'gen/pkg', {'a.dart': b'a'})])
    self.assertFalse(os.path.lexists(os.path.join(dest, 'gen/pkg/lib')))
    self.assertEqual(self.content(dest, 'gen/pkg/a.dart'), b'a')

  def test_a_directory_may_hold_another_entrys_file(self):
    # The removals come before every copy: a directory's whole destination
    # goes, and the file another entry lays inside it is laid afterwards.
    entries = [
        ('file', 'gen/pkg/extra.txt', b'extra'),
        ('directory', 'gen/pkg', {'a.dart': b'a'}),
    ]
    dest = self.install(entries)
    self.install(entries)
    self.assertEqual(self.content(dest, 'gen/pkg/extra.txt'), b'extra')
    self.assertEqual(self.content(dest, 'gen/pkg/a.dart'), b'a')

  def test_a_link_to_a_directory_that_was_there_goes_alone(self):
    if not can_symlink(self.checkout):
      self.skipTest('this host makes no symbolic links for the test')
    dest = os.path.join(self.checkout, 'engine/src/out/ci/host_debug')
    write(os.path.join(dest, 'kept', 'file.txt'), b'kept')
    os.symlink('kept', os.path.join(dest, 'pkg'))
    self.install([('directory', 'pkg', {'a.dart': b'a'})])
    self.assertFalse(os.path.islink(os.path.join(dest, 'pkg')))
    self.assertEqual(self.content(dest, 'pkg/a.dart'), b'a')
    self.assertEqual(self.content(dest, 'kept/file.txt'), b'kept')

  def test_a_file_the_host_will_not_remove_is_made_writable_first(self):
    # Windows removes no read-only file. Any host takes that way here: the
    # first removal is refused as Windows refuses it.
    dest = self.install([('file', 'a.txt', b'old')])
    target = os.path.join(dest, 'a.txt')
    read_only(target)
    remove = os.remove
    writable = []

    def refuse_once(path):
      writable.append(bool(os.stat(path).st_mode & stat.S_IWUSR))
      if len(writable) == 1:
        raise PermissionError(13, 'Access is denied', path)
      remove(path)

    with unittest.mock.patch.object(install_files.os, 'remove', side_effect=refuse_once):
      install_files.remove_existing(dest, [('file', 'a.txt')])
    # Refused while read-only; removed once it could be written.
    self.assertEqual(writable, [False, True])
    self.assertFalse(os.path.lexists(target))

  def test_a_file_the_host_will_not_overwrite_is_removed_and_copied(self):
    # A copy onto a file that cannot be written is refused; the file goes
    # and the copy is made again.
    source = os.path.join(self.temp, 'source.txt')
    target = os.path.join(self.temp, 'target.txt')
    write(source, b'new')
    write(target, b'old')
    copy = shutil.copy
    there = []

    def refuse_once(one, other):
      there.append(os.path.lexists(other))
      if len(there) == 1:
        raise PermissionError(13, 'Access is denied', other)
      return copy(one, other)

    with unittest.mock.patch.object(install_files.shutil, 'copy', side_effect=refuse_once):
      install_files._copy_file(source, target)  # pylint: disable=protected-access
    # Refused with the old file there; made once it was gone.
    self.assertEqual(there, [True, False])
    self.assertEqual(self.content(target), b'new')

  def test_a_directory_where_a_file_goes_is_an_error(self):
    dest = os.path.join(self.checkout, 'engine/src/out/ci/host_debug')
    write(os.path.join(dest, 'a.txt', 'inside'), b'x')
    with self.assertRaises(OSError):
      self.install([('file', 'a.txt', b'a')])
    self.assertEqual(self.content(dest, 'a.txt', 'inside'), b'x')


class MainTest(InstallFilesTestCase):

  def run_main(self, arguments):
    """main's exit status and what it printed, with the test's checkout in the environment."""
    saved = os.environ.get('BUILD_WORKSPACE_DIRECTORY')
    os.environ['BUILD_WORKSPACE_DIRECTORY'] = self.checkout
    out = io.StringIO()
    err = io.StringIO()
    try:
      with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        status = install_files.main(['install_files.py'] + arguments)
    finally:
      if saved is None:
        del os.environ['BUILD_WORKSPACE_DIRECTORY']
      else:
        os.environ['BUILD_WORKSPACE_DIRECTORY'] = saved
    return status, out.getvalue(), err.getvalue()

  def test_it_says_how_many_files_went_where(self):
    manifest = self.stage([('file', 'a.txt', b'a'), ('file', 'b.txt', b'b')])
    status, out, _ = self.run_main([manifest, 'out/there'])
    self.assertEqual(status, 0)
    self.assertEqual(out, '2 files into ' + os.path.join(self.checkout, 'out/there') + '\n')
    self.assertEqual(self.content(self.checkout, 'out', 'there', 'b.txt'), b'b')

  def test_no_manifest_is_a_usage_error(self):
    status, out, err = self.run_main([])
    self.assertEqual(status, 2)
    self.assertEqual(out, '')
    self.assertIn('usage: install_files.py <manifest> [<destination>]', err)

  def test_a_manifest_out_of_place_is_said(self):
    manifest = self.stage([('file', 'a.txt', b'a')])
    moved = os.path.join(self.root, 'moved.json')
    os.replace(manifest, moved)
    status, out, err = self.run_main([moved])
    self.assertEqual(status, 1)
    self.assertEqual(out, '')
    self.assertIn('is not at ' + MANIFEST, err)


if __name__ == '__main__':
  unittest.main()
