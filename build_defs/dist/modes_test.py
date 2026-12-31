#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of modes.py: the mode a file of the build ships with."""

import os
import stat
import tempfile
import unittest

import modes


def elf(kind, big=False):
  """The first bytes of an ELF file of type `kind`, little-endian unless `big`.

  1 is an object file, 2 an executable, 3 a shared library, 4 a core.
  """
  order = 'big' if big else 'little'
  return b'\x7fELF' + bytes([2, 2 if big else 1]) + bytes(10) + kind.to_bytes(2, order) + bytes(8)


def mach_o(kind):
  """A 64-bit little-endian Mach-O header of file type `kind`.

  1 is an object file, 2 an executable, 6 a dynamic library, 8 a bundle,
  10 a dSYM's DWARF file.
  """
  return b'\xcf\xfa\xed\xfe' + bytes(8) + kind.to_bytes(4, 'little') + bytes(16)


def universal(inner, offset=64):
  """A universal file of one architecture: the Mach-O file `inner` at `offset`."""
  entry = bytes(8) + offset.to_bytes(4, 'big') + len(inner).to_bytes(4, 'big') + bytes(4)
  head = b'\xca\xfe\xba\xbe' + (1).to_bytes(4, 'big') + entry
  return head + bytes(offset - len(head)) + inner


def can_symlink(directory):
  """Whether this host lets the test make a symbolic link in `directory`."""
  link = os.path.join(directory, 'probe_link')
  try:
    os.symlink('nothing', link)
  except (OSError, NotImplementedError):
    return False
  os.remove(link)
  return True


class ModesTestCase(unittest.TestCase):
  """Files in a temporary directory."""

  def setUp(self):
    temp = tempfile.TemporaryDirectory()
    self.addCleanup(temp.cleanup)
    self.directory = temp.name

  def file(self, name, content=b'text', mode=None):
    """A file `name` of `content`, with `mode` if one is given; its path."""
    path = os.path.join(self.directory, *name.split('/'))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as file:
      file.write(content)
    if mode is not None:
      os.chmod(path, mode)
    return path


class IsProgramTest(ModesTestCase):

  def test_what_a_system_runs_or_loads(self):
    programs = {
        'an ELF executable': elf(2),
        'an ELF shared library': elf(3),
        'a big-endian ELF executable': elf(2, big=True),
        'a Mach-O executable': mach_o(2),
        'a Mach-O dynamic library': mach_o(6),
        'a Mach-O bundle': mach_o(8),
        'a universal binary': universal(mach_o(6)),
        'a Windows image': b'MZ\x90\x00\x03\x00',
        'a WebAssembly module': b'\x00asm\x01\x00\x00\x00',
        'a script': b'#!/bin/sh\nexit 0\n',
    }
    for what, content in programs.items():
      with self.subTest(what):
        self.assertTrue(modes.is_program(self.file('file', content)))

  def test_what_is_none(self):
    others = {
        'text': b'a licence\n',
        'an empty file': b'',
        'an ELF object file': elf(1),
        'an ELF core': elf(4),
        'a Mach-O object file': mach_o(1),
        "a dSYM's DWARF file": mach_o(10),
        "a universal dSYM's DWARF file": universal(mach_o(10)),
        'a Java class file': b'\xca\xfe\xba\xbe\x00\x00\x00\x34' + bytes(32),
        'a cut-off ELF header': b'\x7fELF\x02\x01',
    }
    for what, content in others.items():
      with self.subTest(what):
        self.assertFalse(modes.is_program(self.file('file', content)))


@unittest.skipIf(os.name == 'nt', 'a Windows host keeps no mode to read')
class ShippedModeTest(ModesTestCase):

  def test_a_file_with_no_execute_bit_is_0644(self):
    self.assertEqual(modes.shipped_mode(self.file('licence', mode=0o444)), 0o644)
    self.assertEqual(modes.shipped_mode(self.file('private', mode=0o600)), 0o644)
    self.assertEqual(modes.shipped_mode(self.file('library', elf(3), mode=0o644)), 0o644)

  def test_an_executable_file_that_can_be_written_keeps_its_bit(self):
    # A source file's own mode, or one a script laid out: a font that is
    # executable in the Dart SDK stays so, as in GN's archives.
    self.assertEqual(modes.shipped_mode(self.file('font.ttf', mode=0o755)), 0o755)
    self.assertEqual(modes.shipped_mode(self.file('owners', mode=0o700)), 0o755)

  def test_an_actions_output_is_0755_if_it_is_a_program(self):
    self.assertEqual(modes.shipped_mode(self.file('gen_snapshot', elf(2), mode=0o555)), 0o755)
    self.assertEqual(modes.shipped_mode(self.file('tool.exe', b'MZ\x90\x00', mode=0o555)), 0o755)

  def test_an_actions_output_is_0644_if_it_is_no_program(self):
    self.assertEqual(modes.shipped_mode(self.file('icudtl.dat', mode=0o555)), 0o644)
    self.assertEqual(modes.shipped_mode(self.file('object.o', elf(1), mode=0o555)), 0o644)


class WindowsShippedModeTest(ModesTestCase):
  """A Windows host's rule, asked for by name on any host.

  The files are named as Windows would run them or not, and where a host
  keeps modes they get the bits Python makes up from such names on Windows.
  """

  def test_a_name_windows_runs_is_0777(self):
    for name in ('gen_snapshot.exe', 'run.bat', 'run.cmd', 'tool.com'):
      with self.subTest(name):
        self.assertEqual(modes.shipped_mode(self.file(name, mode=0o555), windows=True), 0o777)

  def test_any_other_file_is_0666(self):
    for name in ('flutter_windows.dll', 'icudtl.dat', 'flutter_windows.dll.pdb', 'README'):
      with self.subTest(name):
        self.assertEqual(modes.shipped_mode(self.file(name, mode=0o444), windows=True), 0o666)

  def test_a_file_that_can_be_written_is_the_same(self):
    self.assertEqual(modes.shipped_mode(self.file('a.exe', mode=0o777), windows=True), 0o777)
    self.assertEqual(modes.shipped_mode(self.file('a.h', mode=0o666), windows=True), 0o666)

  def test_the_name_decides_not_another_hosts_mode_bits(self):
    self.assertEqual(modes.shipped_mode(self.file('README', mode=0o755), windows=True), 0o666)
    self.assertEqual(modes.shipped_mode(self.file('b.exe', mode=0o644), windows=True), 0o777)
    self.assertEqual(modes.shipped_mode(self.file('RUN.BAT', mode=0o644), windows=True), 0o777)
    # The end of the name, and the whole of it.
    self.assertEqual(modes.shipped_mode(self.file('a.exe.manifest'), windows=True), 0o666)
    self.assertEqual(modes.shipped_mode(self.file('exe'), windows=True), 0o666)

  def test_the_name_it_ships_under_is_the_name(self):
    # The Dart build's file, which the archives hold as gen_snapshot.exe.
    built = self.file('gen_snapshot', mode=0o555)
    self.assertEqual(modes.shipped_mode(built, windows=True, name='gen_snapshot.exe'), 0o777)
    self.assertEqual(modes.shipped_mode(built, windows=True, name='bin/Gen_Snapshot.EXE'), 0o777)
    self.assertEqual(modes.shipped_mode(built, windows=True), 0o666)
    # The other way round: a name Windows runs, shipped under one it does not.
    tool = self.file('tool.exe', mode=0o555)
    self.assertEqual(modes.shipped_mode(tool, windows=True, name='data/tool'), 0o666)
    # No other host asks the name.
    self.assertEqual(
        modes.shipped_mode(self.file('note', mode=0o444), windows=False, name='note.exe'), 0o644
    )

  @unittest.skipUnless(os.name == 'nt', 'what Python reads of a file on a Windows host')
  def test_this_host_is_asked_by_default(self):
    self.assertEqual(modes.shipped_mode(self.file('gen_snapshot.exe', mode=0o555)), 0o777)
    self.assertEqual(modes.shipped_mode(self.file('icudtl.dat', mode=0o444)), 0o666)


class SetShippedModesTest(ModesTestCase):

  def test_what_was_read_only_can_be_written(self):
    self.file('a.txt', mode=0o444)
    self.file('tree/lib/b.dart', mode=0o444)
    self.file('tree/tool.exe', b'MZ\x90\x00', mode=0o555)
    modes.set_shipped_modes(self.directory, ['a.txt', 'tree'])
    for name in ('a.txt', 'tree', 'tree/lib', 'tree/lib/b.dart', 'tree/tool.exe'):
      with self.subTest(name):
        self.assertTrue(os.access(os.path.join(self.directory, name), os.W_OK))

  @unittest.skipIf(os.name == 'nt', 'a Windows host keeps no mode to read')
  def test_files_get_their_shipped_modes_and_directories_0755(self):
    self.file('a.txt', mode=0o444)
    self.file('tree/lib/b.dart', mode=0o555)
    self.file('tree/tool', elf(2), mode=0o555)
    os.chmod(os.path.join(self.directory, 'tree', 'lib'), 0o555)
    os.chmod(os.path.join(self.directory, 'tree'), 0o555)
    self.file('other.txt', mode=0o444)
    modes.set_shipped_modes(self.directory, ['a.txt', 'tree'])
    found = {
        name: stat.S_IMODE(os.stat(os.path.join(self.directory, name)).st_mode)
        for name in ('a.txt', 'tree', 'tree/lib', 'tree/lib/b.dart', 'tree/tool', 'other.txt')
    }
    self.assertEqual(
        found, {
            'a.txt': 0o644,
            'tree': 0o755,
            'tree/lib': 0o755,
            'tree/lib/b.dart': 0o644,
            'tree/tool': 0o755,
            'other.txt': 0o444,
        }
    )

  def test_a_symlink_is_left_alone(self):
    if not can_symlink(self.directory):
      self.skipTest('this host makes no symbolic links for the test')
    target = self.file('target.txt', mode=0o444)
    os.symlink('target.txt', os.path.join(self.directory, 'link'))
    os.symlink('missing', os.path.join(self.directory, 'dangling'))
    modes.set_shipped_modes(self.directory, ['link', 'dangling'])
    self.assertFalse(os.access(target, os.W_OK))
    self.assertTrue(os.path.islink(os.path.join(self.directory, 'dangling')))


if __name__ == '__main__':
  unittest.main()
