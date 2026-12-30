#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of windows_trial.py: what it reads, compares and promises, on any machine.

The trial runs for real on a Windows CI machine only. Here a builder file,
the archives of both builds and llvm-readobj's listings are the tests' own,
and the commands the trial would start are recorded instead of run.

Run from this directory: `python3 windows_trial_test.py`; as a Bazel test it
is //engine/src/flutter/build/bazel:windows_trial_test.
"""

import contextlib
import io
import json
import os
import shutil
import sys
import tempfile
import time
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bazel_ci  # pylint: disable=wrong-import-position
import windows_probe  # pylint: disable=wrong-import-position
import windows_trial  # pylint: disable=wrong-import-position

BUILDER_FILE = 'flutter/ci/builders/windows_host_engine.json'
ARM_BUILDER_FILE = 'flutter/ci/builders/windows_arm_host_engine.json'
ANDROID_BUILDER_FILE = 'flutter/ci/builders/windows_android_aot_engine.json'
TEST_BUILDER_FILE = 'flutter/ci/builders/windows_host_engine_test.json'

# A builder file's build as windows_host_engine.json writes its first.
HOST_DEBUG = {
    'name':
        'ci\\host_debug',
    'gn': ['--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-lto', '--rbe'],
    'ninja': {
        'config': 'ci/host_debug',
        'targets': ['flutter/build/archives:artifacts', 'flutter/tools/font_subset'],
    },
    'archives': [{
        'name':
            'ci/host_debug',
        'type':
            'gcs',
        'base_path':
            'out/ci/host_debug/zip_archives/',
        'include_paths': [
            'out/ci/host_debug/zip_archives/windows-x64/artifacts.zip',
            'out/ci/host_debug/zip_archives/dart-sdk-windows-x64.zip',
        ],
    }],
}

# CI's release build: with link-time optimization by its own flags (tools/gn
# has it on in an optimized build), in its thin form.
HOST_RELEASE = {
    'name':
        'ci\\host_release',
    'gn': ['--target-dir', 'ci/host_release', '--runtime-mode', 'release', '--thin-lto', '--rbe'],
    'ninja': {
        'config': 'ci/host_release',
        'targets': ['windows', 'gen_snapshot', 'flutter/build/archives:windows_flutter'],
    },
    'archives': [{
        'name':
            'ci/host_release',
        'type':
            'gcs',
        'base_path':
            'out/ci/host_release/zip_archives/',
        'include_paths': [
            'out/ci/host_release/zip_archives/windows-x64-release/windows-x64-flutter.zip',
        ],
    }],
}

# A test builder's build as windows_host_engine_test.json wrote it while
# it was GN's: the host's unit tests, which its step runs with
# run_tests.py. It uploads nothing.
HOST_DEBUG_TEST = {
    'name':
        'ci\\host_debug_test',
    'gn': ['--target-dir', 'ci/host_debug_test', '--runtime-mode', 'debug', '--no-lto', '--rbe'],
    'ninja': {
        'config': 'ci/host_debug_test',
        'targets': ['flutter:unittests'],
    },
    'tests': [{
        'language': 'python3',
        'name': 'Host Tests for host_debug_test',
        'script': 'flutter/testing/run_tests.py',
        'parameters': ['--variant', 'ci/host_debug_test', '--type', 'engine'],
    }],
}

# The builder file whose steps run the trial, and the script as a step
# names it.
STEPS_FILE = 'flutter/ci/builders/standalone/windows_unopt.json'
TRIAL_SCRIPT = 'flutter/build/bazel/windows_trial.py'

COMMIT = '0123456789abcdef0123456789abcdef01234567'


def checked_in_engine_src():
  """The engine/src this module is in when the builder files are beside it, else None."""
  # build/bazel/ -> build/ -> flutter/ -> engine/src.
  this = os.path.abspath(__file__)
  engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
  if os.path.isfile(os.path.join(engine_src, *BUILDER_FILE.split('/'))):
    return engine_src
  return None


def trial_steps(engine_src):
  """The steps of the Windows test builder's file that run the trial script."""
  with open(os.path.join(engine_src, *STEPS_FILE.split('/')), encoding='utf-8') as stream:
    return [test for test in json.load(stream)['tests'] if test.get('script') == TRIAL_SCRIPT]


# llvm-readobj's two listings of a DLL, as windows_probe reads them: what it
# exports and imports and the PDB it names; its sections.
LINKS = """Export {
  Ordinal: 1
  Name: %s
  RVA: 0x1000
}
Import {
  Name: KERNEL32.dll
  ImportLookupTableRVA: 0x2000
  Symbol: CreateFileW (1)
}
DebugDirectory [
  DebugEntry {
    PDBInfo {
      PDBFileName: %s
    }
  }
]
"""
SECTIONS = """File: a.dll
Format: COFF-x86-64
Arch: x86_64
AddressSize: 64bit
Sections [
  Section {
    Number: 1
    Name: .text (2E 74 65 78 74 00 00 00)
    VirtualSize: 0x1F0
    RawDataSize: %s
  }
]
"""

# llvm-pdbutil's listing of a PDB (`dump --modules --section-contribs
# --publics`), as the tool wrote it for a program of two object files, one of
# them a library's member -- but for the blanks it ends some lines with, and
# with a directory, the size and the checksum of the member's code, and more
# names and pieces for a test to fill in. The parts' indentation is the
# tool's: the first module's lines have two blanks more than the others'.
PDB_LISTING = r"""

                          Modules
============================================================
  Mod 0000 | `%(directory)s\a.obj`:
  SC[.text]  | mod = 0, 0001:0000, size = 28, data crc = 105814599, reloc crc = 0
          IMAGE_SCN_CNT_CODE | IMAGE_SCN_ALIGN_16BYTES | IMAGE_SCN_MEM_EXECUTE |
          IMAGE_SCN_MEM_READ
  Obj: `%(directory)s\a.obj`:
  debug stream: 11, # files: 1, has ec info: false
  pdb file ni: 0 ``, src file ni: 0 ``
Mod 0001 | `lib_b.obj`:
SC[.text]  | mod = 1, 0001:0032, size = %(size)d, data crc = %(checksum)d, reloc crc = 0
        IMAGE_SCN_CNT_CODE | IMAGE_SCN_ALIGN_16BYTES | IMAGE_SCN_MEM_EXECUTE |
        IMAGE_SCN_MEM_READ
Obj: `%(directory)s\b.lib`:
debug stream: 12, # files: 1, has ec info: false
pdb file ni: 0 ``, src file ni: 0 ``
Mod 0002 | `* Linker *`:
SC[???]  | mod = 65535, 65535:0000, size = -1, data crc = 0, reloc crc = 0
        none
Obj: ``:
debug stream: 13, # files: 0, has ec info: false
pdb file ni: 1 `%(directory)s\a2.pdb`, src file ni: 0 ``

                       Public Symbols
============================================================
  Records
      44 | S_PUB32 [size = 20] `table`
           flags = none, addr = 0003:0000
      24 | S_PUB32 [size = 20] `main`
           flags = function, addr = 0001:0000
       0 | S_PUB32 [size = 24] `helper`
           flags = function, addr = 0001:0032
%(names)s
                   Section Contributions
============================================================
  SC[.text]   | mod = 0, 0001:0000, size = 28, data crc = 105814599, reloc crc = 0
                IMAGE_SCN_CNT_CODE | IMAGE_SCN_ALIGN_16BYTES | IMAGE_SCN_MEM_EXECUTE |
                IMAGE_SCN_MEM_READ
  SC[.text]   | mod = 1, 0001:0032, size = %(size)d, data crc = %(checksum)d, reloc crc = 0
                IMAGE_SCN_CNT_CODE | IMAGE_SCN_ALIGN_16BYTES | IMAGE_SCN_MEM_EXECUTE |
                IMAGE_SCN_MEM_READ
  SC[.rdata]  | mod = 2, 0002:0000, size = 28, data crc = 0, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_MEM_READ
  SC[.rdata]  | mod = 2, 0002:0028, size = 146, data crc = 0, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_MEM_READ
  SC[.rdata]  | mod = 0, 0002:0176, size = 8, data crc = 264583633, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ
  SC[.rdata]  | mod = 1, 0002:0184, size = 8, data crc = 448359300, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ
  SC[.data]   | mod = 0, 0003:0000, size = 0, data crc = 0, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ |
                IMAGE_SCN_MEM_WRITE
  SC[.data]   | mod = 1, 0003:0000, size = 16, data crc = 1136566202, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_8BYTES | IMAGE_SCN_MEM_READ |
                IMAGE_SCN_MEM_WRITE
  SC[.data]   | mod = 0, 0003:0016, size = 0, data crc = 4294967295, reloc crc = 0
                IMAGE_SCN_CNT_UNINITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ |
                IMAGE_SCN_MEM_WRITE
  SC[.data]   | mod = 1, 0003:0016, size = 0, data crc = 4294967295, reloc crc = 0
                IMAGE_SCN_CNT_UNINITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ |
                IMAGE_SCN_MEM_WRITE
  SC[.pdata]  | mod = 0, 0004:0000, size = 12, data crc = 722740324, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ
  SC[.pdata]  | mod = 1, 0004:0012, size = 12, data crc = 4185285206, reloc crc = 0
                IMAGE_SCN_CNT_INITIALIZED_DATA | IMAGE_SCN_ALIGN_4BYTES | IMAGE_SCN_MEM_READ
%(pieces)s"""

# The member's code in the listing above, as the tool wrote it.
HELPER = (32, 3547907462)


def pdb_text(directory='C:\\b\\out', code=HELPER, names=(), pieces=()):
  """PDB_LISTING for a link in `directory`, with the member's code of a (size, checksum).

  `names` are further (name, section's number, offset) and `pieces`
  further (section, module's number, section's number, offset, size,
  checksum), each written as the tool writes one.
  """
  return PDB_LISTING % {
      'directory':
          directory,
      'size':
          code[0],
      'checksum':
          code[1],
      'names':
          ''.join(
              '      60 | S_PUB32 [size = 24] `%s`\n           flags = function, addr = %04d:%04d\n'
              % name for name in names
          ),
      'pieces':
          ''.join(
              '  SC[%s]   | mod = %d, %04d:%04d, size = %d, data crc = %d, reloc crc = 0\n'
              '                IMAGE_SCN_CNT_CODE | IMAGE_SCN_MEM_READ\n' % piece
              for piece in pieces
          ),
  }


def pdb_listing(**changes):
  """What windows_trial reads from pdb_text(**changes)."""
  return windows_trial.pdb_listing(pdb_text(**changes).splitlines(keepends=True))


def archive(path, entries):
  """Writes an archive at `path`: (name, bytes, mode) entries in order; the path."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with zipfile.ZipFile(path, 'w') as stream:
    for name, content, mode in entries:
      info = zipfile.ZipInfo(name)
      info.external_attr = (0o100000 | mode) << 16
      stream.writestr(info, content)
  return path


class TrialTestCase(unittest.TestCase):
  """A checkout with a builder file, and a probe whose logs the test reads."""

  def setUp(self):
    self.directory = tempfile.mkdtemp(prefix='windows_trial_test')
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    quiet = contextlib.redirect_stdout(io.StringIO())
    quiet.__enter__()  # pylint: disable=no-member
    self.addCleanup(quiet.__exit__, None, None, None)
    self.logs = os.path.join(self.directory, 'logs')
    os.makedirs(self.logs)
    self.engine_src = os.path.join(self.directory, 'checkout', 'engine', 'src')
    self.builder_file([HOST_DEBUG])

  def builder_file(self, builds, text=None):
    """Writes the builder file with `builds`, or with `text` as it is."""
    path = os.path.join(self.engine_src, *BUILDER_FILE.split('/'))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as stream:
      stream.write(json.dumps({'builds': builds}) if text is None else text)

  def probe(self, budget=3600):
    probe = windows_probe.Probe(self.engine_src, self.logs, budget, prefix=windows_trial.PREFIX)
    self.addCleanup(shutil.rmtree, probe.scratch, ignore_errors=True)
    self.addCleanup(probe.report.close)
    return probe

  def report(self):
    with open(os.path.join(self.logs, windows_trial.PREFIX + 'report.txt'),
              encoding='utf-8') as stream:
      return stream.read()


class BuilderBuildTest(TrialTestCase):

  def test_a_build_by_its_name(self):
    build = windows_trial.builder_build(self.engine_src, BUILDER_FILE, 'ci\\host_debug')
    self.assertEqual(build['flags'], HOST_DEBUG['gn'])
    self.assertEqual(build['directory'], 'ci/host_debug')
    self.assertEqual(build['targets'], HOST_DEBUG['ninja']['targets'])
    self.assertEqual(
        build['uploads'], [
            (
                'out/ci/host_debug/zip_archives/windows-x64/artifacts.zip',
                'windows-x64/artifacts.zip'
            ),
            ('out/ci/host_debug/zip_archives/dart-sdk-windows-x64.zip', 'dart-sdk-windows-x64.zip'),
        ]
    )

  def test_what_is_no_archive_under_the_base_path_is_no_upload(self):
    archives = [{
        'base_path':
            'out/ci/host_debug/zip_archives/',
        'include_paths': [
            'out/ci/host_debug/zip_archives/a.zip',
            'out/ci/host_debug/zip_archives/download.flutter.io',
            'out/elsewhere/b.zip',
        ],
    }, {'include_paths': ['out/ci/host_debug/zip_archives/c.zip']}]
    self.assertEqual(
        windows_trial.uploads({'archives': archives}),
        [('out/ci/host_debug/zip_archives/a.zip', 'a.zip')]
    )
    self.assertEqual(windows_trial.uploads({}), [])

  def test_a_builds_steps_of_run_tests(self):
    # The steps run_tests.py runs, with their parameters as the file has
    # them; a step of another script is not the trial's.
    other = {
        'name': 'Tests of tools/gn', 'language': 'python3', 'script': 'flutter/tools/gn_test.py'
    }
    self.builder_file([{**HOST_DEBUG_TEST, 'tests': HOST_DEBUG_TEST['tests'] + [other]}])
    build = windows_trial.builder_build(self.engine_src, BUILDER_FILE, 'ci\\host_debug_test')
    self.assertEqual(build['targets'], ['flutter:unittests'])
    self.assertEqual(build['uploads'], [])
    self.assertEqual(
        build['tests'], [(
            'Host Tests for host_debug_test',
            ['--variant', 'ci/host_debug_test', '--type', 'engine']
        )]
    )
    # A build without steps has none.
    self.builder_file([HOST_DEBUG])
    build = windows_trial.builder_build(self.engine_src, BUILDER_FILE, 'ci\\host_debug')
    self.assertEqual(build['tests'], [])

  def test_a_build_that_cannot_be_tried_says_why(self):
    cases = (
        ([], 'has 0 builds named'),
        ([HOST_DEBUG, HOST_DEBUG], 'has 2 builds named'),
        ([{**HOST_DEBUG, 'gn': ['--runtime-mode', 'debug']}], 'name no build directory'),
        ([{**HOST_DEBUG, 'gn': ['--target-dir', '../elsewhere']}], 'name no build directory'),
        ([{**HOST_DEBUG, 'gn': HOST_DEBUG['gn'] + ['--bazel']}], 'is a Bazel build already'),
    )
    for builds, reason in cases:
      with self.subTest(reason):
        self.builder_file(builds)
        with self.assertRaisesRegex(windows_trial.TrialError, reason):
          windows_trial.builder_build(self.engine_src, BUILDER_FILE, 'ci\\host_debug')
    self.builder_file([], text='{"builds": ')
    with self.assertRaisesRegex(windows_trial.TrialError, 'is not read'):
      windows_trial.builder_build(self.engine_src, BUILDER_FILE, 'ci\\host_debug')
    with self.assertRaisesRegex(windows_trial.TrialError, 'is not read'):
      windows_trial.builder_build(self.engine_src, 'flutter/ci/builders/none.json', 'x')

  def test_the_builders_own_bazel_builds_are_not_to_be_tried(self):
    # The three builds of windows_host_engine.json, the three of
    # windows_arm_host_engine.json and the six of
    # windows_android_aot_engine.json are the builders' own under Bazel:
    # what the bucket holds for them is Bazel's upload, and a trial beside
    # it would hold a build against itself. The test builder's build of
    # the host's unit tests (windows_host_engine_test.json) is its
    # builder's own under Bazel too: that builder is its run.
    engine_src = checked_in_engine_src()
    if engine_src is None:
      self.skipTest('no builder files beside the module')
    x64 = ('ci\\host_debug', 'ci\\host_profile', 'ci\\host_release')
    arm64 = ('ci\\host_debug_arm64', 'ci\\host_profile_arm64', 'ci\\host_release_arm64')
    android = (
        'ci\\android_profile', 'ci\\android_profile_arm64', 'ci\\android_profile_x64',
        'ci\\android_release', 'ci\\android_release_arm64', 'ci\\android_release_x64'
    )
    files = ((BUILDER_FILE, x64), (ARM_BUILDER_FILE, arm64), (ANDROID_BUILDER_FILE, android),
             (TEST_BUILDER_FILE, ('ci\\host_debug_test',)))
    for file, names in files:
      for name in names:
        with self.assertRaises(windows_trial.TrialError) as raised:
          windows_trial.builder_build(engine_src, file, name)
        self.assertEqual(
            str(raised.exception), '%s is a Bazel build already: nothing to try' % name
        )

  def test_the_trial_steps_name_builds_and_end_in_their_time(self):
    engine_src = checked_in_engine_src()
    if engine_src is None:
      self.skipTest('no builder files beside the module')
    tried = []
    for step in trial_steps(engine_src):
      arguments = windows_trial.argument_parser().parse_args(step['parameters'])
      build = windows_trial.builder_build(engine_src, arguments.builder_file, arguments.build)
      self.assertTrue(build['targets'], step['name'])
      # What a trial is for: archives to hold against GN's, or tests to run.
      self.assertTrue(build['uploads'] or build['tests'], step['name'])
      tried.append((build['directory'], arguments.own_flags))
      # The script ends by itself before the recipe would end the step: a
      # step the recipe ends has failed, and the build with it.
      self.assertLess(
          arguments.budget + windows_trial.WATCHDOG_GRACE_SECS, step['test_timeout_secs'],
          step['name']
      )
      self.assertEqual(step['max_attempts'], 1, step['name'])
    # On trial now: none. The one Windows build that is GN's still is
    # this builder's own, which the probe tries (windows_probe.py's
    # OWN_BUILD).
    self.assertEqual(tried, [])

  def test_tools_gn_finds_each_steps_build_by_the_trials_flags(self):
    # tools/gn --bazel looks a build up in the converter's table by the
    # flags it is handed (bazel_ci.match_build) and stops when no build has
    # them: the trial then has no build directory and builds nothing. A
    # trial hands it the builder file's flags in a Bazel build's form; in a
    # presubmit with --no-lto after those that lack it, unless the step asks
    # for the build's own.
    engine_src = checked_in_engine_src()
    if engine_src is None:
      self.skipTest('no builder files beside the module')
    table = bazel_ci.load_builds(engine_src, 'windows')
    for step in trial_steps(engine_src):
      arguments = windows_trial.argument_parser().parse_args(step['parameters'])
      build = windows_trial.builder_build(engine_src, arguments.builder_file, arguments.build)
      own = windows_trial.bazel_flags(build['flags'])
      forms = [(own, [])]
      if not arguments.own_flags:
        lto_off = [] if bazel_ci.NO_LTO_FLAG in own else [bazel_ci.LTO_OFF_OPTION]
        forms.append((windows_trial.presubmit_flags(own), lto_off))
      expected = (os.path.basename(arguments.builder_file), arguments.build)
      for flags, options in forms:
        found = bazel_ci.match_build(table, flags)
        self.assertEqual((found['file'], found['name']), expected, step['name'])
        self.assertEqual(found['options'], options, step['name'])
        self.assertTrue(
            found['install'].startswith('//engine/src/flutter/ci/builders:'), step['name']
        )
        # The table has the suites of every type the build's steps run, and
        # says of none that it is missing: run_tests.py runs under Bazel
        # what it runs under GN.
        for _, parameters in build['tests']:
          for kind in parameters[parameters.index('--type') + 1].split(','):
            self.assertTrue(found['tests']['types'].get(kind), (step['name'], kind))
          self.assertEqual(found['tests']['missing'], [], step['name'])


class BazelFlagsTest(unittest.TestCase):

  def test_rbe_is_no_rbe_for_the_recipe_and_bazel_rbe_for_the_build(self):
    flags = windows_trial.bazel_flags(HOST_DEBUG['gn'])
    self.assertEqual(
        flags, [
            '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-lto', '--no-rbe',
            '--bazel', '--bazel-rbe'
        ]
    )
    # What tools/gn makes of them: the same build, on RBE.
    self.assertEqual(bazel_ci.normalized_flags(flags), bazel_ci.normalized_flags(HOST_DEBUG['gn']))
    self.assertIs(bazel_ci.rbe_flag(flags), True)

  def test_a_build_without_rbe_stays_without(self):
    flags = windows_trial.bazel_flags(['--target-dir', 'ci/x', '--no-rbe'])
    self.assertEqual(flags, ['--target-dir', 'ci/x', '--no-rbe', '--bazel'])
    self.assertIs(bazel_ci.rbe_flag(flags), False)
    self.assertEqual(windows_trial.bazel_flags(['--unoptimized']), ['--unoptimized', '--bazel'])


class PresubmitFlagsTest(unittest.TestCase):

  def test_no_lto_follows_flags_that_lack_it(self):
    flags = windows_trial.bazel_flags(HOST_RELEASE['gn'])
    self.assertEqual(
        windows_trial.presubmit_flags(flags), [
            '--target-dir', 'ci/host_release', '--runtime-mode', 'release', '--thin-lto',
            '--no-rbe', '--bazel', '--bazel-rbe', '--no-lto'
        ]
    )
    # The list it was given is as it was.
    self.assertNotIn('--no-lto', flags)

  def test_flags_that_have_it_stay_as_they_are(self):
    flags = windows_trial.bazel_flags(HOST_DEBUG['gn'])
    self.assertEqual(windows_trial.presubmit_flags(flags), flags)
    self.assertEqual(windows_trial.presubmit_flags(flags).count('--no-lto'), 1)


class ListingTest(TrialTestCase):

  def test_an_archives_entries_in_its_order(self):
    path = archive(
        os.path.join(self.directory, 'a.zip'),
        [('b.exe', b'MZ', 0o777), ('lib/a.dll', b'abc', 0o666), ('LICENSE', b'', 0o644)]
    )
    listing = windows_trial.archive_listing(path)
    self.assertEqual([entry[0] for entry in listing], ['b.exe', 'lib/a.dll', 'LICENSE'])
    self.assertEqual([entry[1] for entry in listing], [2, 3, 0])
    self.assertEqual([entry[3] for entry in listing], [0o777, 0o666, 0o644])
    # The CRC is the bytes': the same for the same, another for others.
    again = windows_trial.archive_listing(
        archive(
            os.path.join(self.directory, 'b.zip'), [('x', b'abc', 0o600), ('y', b'abd', 0o600)]
        )
    )
    self.assertEqual(again[0][2], listing[1][2])
    self.assertNotEqual(again[1][2], listing[1][2])

  def test_no_archive_is_none(self):
    self.assertIsNone(windows_trial.archive_listing(os.path.join(self.directory, 'none.zip')))
    plain = os.path.join(self.directory, 'plain.zip')
    with open(plain, 'w', encoding='utf-8') as stream:
      stream.write('not an archive')
    self.assertIsNone(windows_trial.archive_listing(plain))

  def test_a_listing_is_kept_a_line_an_entry(self):
    self.assertEqual(
        windows_trial.listing_text([('a.dll', 1234, 0xab, 0o666),
                                    ('b c.txt', 5, 0x12345678, 0o777)]),
        '        1234 000000ab 0666 a.dll\n           5 12345678 0777 b c.txt\n'
    )

  def test_the_same_archive_differs_in_nothing(self):
    listing = [('LICENSE', 5, 1, 0o666), ('a.dll', 9, 2, 0o666), ('a.exe', 7, 3, 0o777)]
    self.assertEqual(
        windows_trial.listing_differences(listing, list(listing)), [
            "the 3 names both have are in GN's order",
            '3 of them have the same bytes; 0 another size; 0 the same size and other bytes',
            "the modes are GN's",
        ]
    )

  def test_names_only_one_archive_has(self):
    lines = windows_trial.listing_differences([('a', 1, 1, 0o666), ('b', 1, 1, 0o666)],
                                              [('a', 1, 1, 0o666), ('c', 1, 1, 0o666)])
    self.assertEqual(
        lines, [
            "1 entries of GN's alone: b",
            "1 entries of Bazel's alone: c",
            "the 1 names both have are in GN's order",
            '1 of them have the same bytes; 0 another size; 0 the same size and other bytes',
            "the modes are GN's",
        ]
    )

  def test_another_order_is_said_with_its_first_place(self):
    of_gn = [('LICENSE', 1, 1, 0o666), ('tester.exe', 1, 2, 0o777), ('snapshot.bin', 1, 3, 0o666)]
    of_bazel = [of_gn[0], of_gn[2], of_gn[1]]
    self.assertEqual(
        windows_trial.listing_differences(of_gn, of_bazel)[0],
        'the 3 names both have are in another order from entry 2 on: '
        'snapshot.bin where GN has tester.exe'
    )
    # A name one side lacks does not count against the order of the rest.
    self.assertEqual(
        windows_trial.order_line(['a', 'x', 'b'], ['a', 'b', 'y']),
        "the 2 names both have are in GN's order"
    )

  def test_sizes_bytes_and_modes_that_differ(self):
    of_gn = [('a.dll', 100, 1, 0o666), ('b.dill', 50, 2, 0o666), ('c.h', 10, 3, 0o666),
             ('d.exe', 20, 4, 0o777)]
    of_bazel = [('a.dll', 90, 9, 0o644), ('b.dill', 50, 8, 0o666), ('c.h', 10, 3, 0o666),
                ('d.exe', 20, 4, 0o755)]
    self.assertEqual(
        windows_trial.listing_differences(of_gn, of_bazel)[1:], [
            '2 of them have the same bytes; 1 another size; 1 the same size and other bytes',
            'another size (GN, Bazel): a.dll (100, 90)',
            'the same size and other bytes: b.dill',
            '2 have another mode (GN, Bazel): a.dll (666, 644), d.exe (777, 755)',
        ]
    )

  def test_a_long_list_is_cut_with_its_count(self):
    names = ['%02d' % index for index in range(windows_trial.NAMES_SHOWN + 3)]
    self.assertEqual(
        windows_trial.shown(names), ', '.join(names[:windows_trial.NAMES_SHOWN]) + ', and 3 more'
    )
    self.assertEqual(windows_trial.shown(names[:2]), '00, 01')


def opener(blocks=(), error=None):
  """An opener like urlopen, and what it was asked: it reads `blocks`, or raises `error`."""
  opened = []

  @contextlib.contextmanager
  def open_url(url, timeout=None):
    opened.append((url, timeout))
    if error is not None:
      raise error
    remaining = list(blocks)
    yield unittest.mock.Mock(read=lambda size: remaining.pop(0) if remaining else b'')

  return open_url, opened


class DownloadTest(TrialTestCase):

  def test_the_bytes_go_to_the_file(self):
    target = os.path.join(self.directory, 'a.zip')
    open_url, opened = opener([b'abc', b'def'])
    self.assertIsNone(windows_trial.download('https://x/a.zip', target, 30, opener=open_url))
    self.assertEqual(opened, [('https://x/a.zip', 30)])
    with open(target, 'rb') as stream:
      self.assertEqual(stream.read(), b'abcdef')

  def test_a_failure_is_its_reason(self):
    target = os.path.join(self.directory, 'a.zip')
    for error in (OSError('HTTP Error 404: Not Found'), ValueError('unknown url type')):
      open_url, _ = opener(error=error)
      self.assertEqual(
          windows_trial.download('https://x/a.zip', target, 30, opener=open_url), str(error)
      )

  def test_a_download_over_its_time_is_given_up(self):
    target = os.path.join(self.directory, 'a.zip')
    open_url, _ = opener([b'abc', b'def', b'ghi'])
    with unittest.mock.patch.object(windows_trial.time, 'time', side_effect=[100, 100, 200]):
      self.assertEqual(
          windows_trial.download('https://x/a.zip', target, 30, opener=open_url),
          'not fetched within 30 s'
      )

  def test_the_address_of_an_archive(self):
    self.assertEqual(
        windows_trial.STORAGE % (bazel_ci.TRY_ENGINE_REALM, COMMIT, 'windows-x64/artifacts.zip'),
        'https://storage.googleapis.com/flutter_archives_v2/flutter_infra_release/flutter/' +
        COMMIT + '/windows-x64/artifacts.zip'
    )


class BinaryLinesTest(unittest.TestCase):

  FACTS = (['Run', 'Stop'], ['kernel32.dll'], 'a.dll.pdb', [('.text', 512),
                                                            ('.rdata', 64)], 4096, 'COFF-x86-64')

  def test_the_same_names_and_each_sides_bytes(self):
    of_gn = self.FACTS[:2] + ('C:\\b\\out\\a.dll.pdb', [('.text', 1024)], 8192, 'COFF-x86-64')
    self.assertEqual(
        windows_trial.binary_lines('a.dll in a.zip', of_gn, self.FACTS), [
            "binary: a.dll in a.zip: GN's 2 export(s) and 1 imported DLL(s), name for name",
            'binary: a.dll in a.zip (GN): COFF-x86-64, 8192 bytes; sections: .text 1024; '
            'its PDB: a.dll.pdb (after a directory)',
            'binary: a.dll in a.zip (Bazel): COFF-x86-64, 4096 bytes; '
            'sections: .text 512, .rdata 64; '
            'its PDB: a.dll.pdb (no directory)',
        ]
    )

  def test_names_only_one_side_has(self):
    of_bazel = (['Run'], ['kernel32.dll', 'user32.dll']) + self.FACTS[2:]
    lines = windows_trial.binary_lines('a.dll in a.zip', self.FACTS, of_bazel)
    self.assertEqual(
        lines[:2], [
            "binary: a.dll in a.zip against GN's: 1 export(s) of GN's alone: Stop",
            "binary: a.dll in a.zip against GN's: 1 imported DLL(s) of Bazel's alone: user32.dll",
        ]
    )
    self.assertEqual(len(lines), 4)
    self.assertNotIn('name for name', ''.join(lines))

  def test_another_machine_is_said_first(self):
    # An arm64 build's programs are for arm64, but for the gen_snapshot
    # beside the engine's DLL: the wrong one in either place shows here.
    of_bazel = self.FACTS[:5] + ('COFF-ARM64',)
    lines = windows_trial.binary_lines('a.exe in a.zip', self.FACTS, of_bazel)
    self.assertEqual(
        lines[0], "binary: a.exe in a.zip against GN's: COFF-ARM64 where GN's is COFF-x86-64"
    )
    self.assertIn('name for name', lines[1])
    self.assertIn('(GN): COFF-x86-64, 4096 bytes', lines[2])
    self.assertIn('(Bazel): COFF-ARM64, 4096 bytes', lines[3])
    self.assertEqual(len(lines), 4)

  def test_a_format_the_listing_does_not_name(self):
    of_bazel = self.FACTS[:5] + (None,)
    lines = windows_trial.binary_lines('a.exe in a.zip', self.FACTS, of_bazel)
    self.assertEqual(
        lines[0], "binary: a.exe in a.zip against GN's: of a format the listing does not name "
        "where GN's is COFF-x86-64"
    )
    self.assertIn('(Bazel): of a format the listing does not name, 4096 bytes', lines[3])


class BinaryFormatTest(unittest.TestCase):
  """The machine a binary is for, off the first lines of llvm-readobj's listing."""

  def test_the_format_line(self):
    self.assertEqual(windows_trial.binary_format(SECTIONS % '0x200'), 'COFF-x86-64')
    self.assertEqual(
        windows_trial.binary_format('File: a.dll\nFormat: COFF-ARM64\nArch: aarch64\n'),
        'COFF-ARM64'
    )

  def test_a_listing_without_one(self):
    self.assertIsNone(windows_trial.binary_format(''))
    self.assertIsNone(windows_trial.binary_format('Sections [\n]\n'))
    # The line itself, not a word like it further down.
    self.assertIsNone(windows_trial.binary_format('  Name: Format: x\nFormat:\n'))


class PdbListingTest(unittest.TestCase):
  """A PDB's listing, read."""

  def test_the_object_files_the_pieces_and_the_names(self):
    modules, pieces, names = pdb_listing()
    self.assertEqual(
        modules, {0: 'C:\\b\\out\\a.obj', 1: 'lib_b.obj of C:\\b\\out\\b.lib', 2: '* Linker *'}
    )
    # The pieces are those of their own part: a module's lines in the
    # first part name a piece too, and the linker's module one of no size.
    self.assertEqual(len(pieces), 12)
    self.assertEqual(
        pieces[:3], [
            ('.text', 28, 105814599, 0, (1, 0)),
            ('.text', 32, 3547907462, 1, (1, 32)),
            ('.rdata', 28, 0, 2, (2, 0)),
        ]
    )
    self.assertEqual(pieces[-1], ('.pdata', 12, 4185285206, 1, (4, 12)))
    self.assertEqual(names, {(3, 0): 'table', (1, 0): 'main', (1, 32): 'helper'})

  def test_the_tools_blanks_and_line_ends_change_nothing(self):
    text = pdb_text().replace('\n', ' \r\n')
    self.assertEqual(windows_trial.pdb_listing(text.splitlines(keepends=True)), pdb_listing())

  def test_of_several_names_of_an_address_the_first_in_the_alphabet(self):
    for more in ([('alias', 1, 32)], [('zebra', 1, 32), ('alias', 1, 32)]):
      with self.subTest(more=more):
        self.assertEqual(pdb_listing(names=more)[2][(1, 32)], 'alias')
    self.assertEqual(pdb_listing(names=[('zebra', 1, 32)])[2][(1, 32)], 'helper')

  def test_a_section_name_of_eight_characters_ends_there(self):
    # The tool prints on into the header's next field after such a name.
    pieces = pdb_listing(pieces=[('malloc_h{\x01', 0, 5, 0, 379, 7)])[1]
    self.assertEqual(pieces[-1], ('malloc_h', 379, 7, 0, (5, 0)))

  def test_what_is_no_listing_holds_nothing(self):
    self.assertEqual(windows_trial.pdb_listing(['error: no such file\n']), ({}, [], {}))
    self.assertEqual(windows_trial.pdb_listing([]), ({}, [], {}))

  def test_an_object_files_words(self):
    for name, words in (
        ('C:\\b\\s\\w\\out\\obj\\flutter\\fml\\fml.file.obj', 'obj/flutter/fml/fml.file.obj'),
        ('a.obj', 'a.obj'),
        ('_objs/fml/file.obj of C:\\x\\bazel-out\\k\\bin\\engine\\src\\flutter\\fml\\fml.lib',
         '_objs/fml/file.obj of src/flutter/fml/fml.lib'),
        ('* Linker *', '* Linker *'),
    ):
      with self.subTest(name=name):
        self.assertEqual(windows_trial.object_words(name), words)


class PieceDifferencesTest(unittest.TestCase):
  """Two links, held against each other piece by piece."""

  SAME = [
      '.text: GN 2 piece(s), 60 bytes; Bazel 2, 60; the same on both sides 2, 60',
      '.rdata: GN 4 piece(s), 190 bytes; Bazel 4, 190; the same on both sides 4, 190',
      '.data: GN 4 piece(s), 16 bytes; Bazel 4, 16; the same on both sides 4, 16',
      '.pdata: GN 2 piece(s), 24 bytes; Bazel 2, 24; the same on both sides 2, 24',
  ]
  NAMELESS = "code without a name: GN's 0 piece(s), 0 bytes; Bazel's 0, 0"

  def test_the_same_link_differs_in_nothing(self):
    lines, text = windows_trial.piece_differences(pdb_listing(), pdb_listing())
    self.assertEqual(lines, self.SAME + ["the code is GN's, piece for piece"])
    self.assertEqual(text, '')

  def test_a_pieces_place_and_its_files_name_are_nothing(self):
    modules, pieces, names = pdb_listing(directory='D:\\w\\bazel-out\\bin')
    moved = [piece[:4] + ((9, 4096 * index),) for index, piece in enumerate(reversed(pieces))]
    lines, text = windows_trial.piece_differences(pdb_listing(), (modules, moved, names))
    self.assertEqual(lines[-1], "the code is GN's, piece for piece")
    # The sections come in the order their pieces do, the first side's first.
    self.assertEqual(sorted(lines[:-1]), sorted(self.SAME))
    self.assertEqual(text, '')

  def test_a_name_with_other_code(self):
    lines, text = windows_trial.piece_differences(pdb_listing(), pdb_listing(code=(48, 99)))
    self.assertEqual(
        lines, [
            '.text: GN 2 piece(s), 60 bytes; Bazel 2, 76; the same on both sides 1, 28',
        ] + self.SAME[1:] + [
            "code only GN's has: 1 piece(s), 32 bytes, of 1 object file(s): "
            'lib_b.obj of C:/b/out/b.lib (32)',
            "code only Bazel's has: 1 piece(s), 48 bytes, of 1 object file(s): "
            'lib_b.obj of C:/b/out/b.lib (48)',
            "1 name(s) have other code on the two sides, +16 bytes in Bazel's (GN, Bazel): "
            'helper (32, 48)',
            self.NAMELESS,
        ]
    )
    self.assertEqual(
        text, 'gn    .text           32 %08x lib_b.obj of C:\\b\\out\\b.lib | helper\n'
        'bazel .text           48 00000063 lib_b.obj of C:\\b\\out\\b.lib | helper\n' % HELPER[1]
    )

  def test_the_same_size_and_other_bytes_is_other_code(self):
    lines, _ = windows_trial.piece_differences(pdb_listing(), pdb_listing(code=(32, 99)))
    self.assertEqual(
        lines[0], '.text: GN 2 piece(s), 60 bytes; Bazel 2, 60; the same on both sides 1, 28'
    )
    self.assertIn(
        "1 name(s) have other code on the two sides, +0 bytes in Bazel's (GN, Bazel): "
        'helper (32, 32)', lines
    )

  def test_the_names_with_other_code_by_how_much_it_differs(self):
    # The larger difference first, whichever side has more; the sum is Bazel's less GN's.
    name = [('second', 1, 64)]
    of_gn = pdb_listing(names=name, pieces=[('.text', 0, 1, 64, 40, 1)])
    of_bazel = pdb_listing(code=(36, 99), names=name, pieces=[('.text', 0, 1, 64, 8, 2)])
    lines, _ = windows_trial.piece_differences(of_gn, of_bazel)
    self.assertIn(
        "2 name(s) have other code on the two sides, -28 bytes in Bazel's (GN, Bazel): "
        'second (40, 8), helper (32, 36)', lines
    )

  def test_code_only_one_side_has_with_a_name_and_without(self):
    more = pdb_listing(
        names=[('extra', 1, 80)],
        pieces=[('.text', 0, 1, 64, 10, 5), ('.text', 1, 1, 80, 7, 6), ('.text', 7, 1, 96, 7, 6)]
    )
    for of_gn, of_bazel, lines in (
        (pdb_listing(), more, [
            "code only GN's has: 0 piece(s), 0 bytes, of 0 object file(s)",
            "code only Bazel's has: 3 piece(s), 24 bytes, of 3 object file(s): "
            'C:/b/out/a.obj (10), lib_b.obj of C:/b/out/b.lib (7), object file 7 (7)',
            "1 name(s) have code only in Bazel's, 7 bytes: extra (7)",
            "code without a name: GN's 0 piece(s), 0 bytes; Bazel's 2, 17",
        ]),
        (more, pdb_listing(), [
            "code only GN's has: 3 piece(s), 24 bytes, of 3 object file(s): "
            'C:/b/out/a.obj (10), lib_b.obj of C:/b/out/b.lib (7), object file 7 (7)',
            "code only Bazel's has: 0 piece(s), 0 bytes, of 0 object file(s)",
            "1 name(s) have code only in GN's, 7 bytes: extra (7)",
            "code without a name: GN's 2 piece(s), 17 bytes; Bazel's 0, 0",
        ]),
    ):
      with self.subTest(lines=lines[0]):
        found, text = windows_trial.piece_differences(of_gn, of_bazel)
        self.assertEqual(found[4:], lines)
        self.assertEqual(len(text.splitlines()), 3)

  def test_of_two_pieces_of_a_kind_the_one_more_is_left(self):
    twice = pdb_listing(pieces=[('.text', 0, 1, 64, 28, 105814599)])
    lines, text = windows_trial.piece_differences(pdb_listing(), twice)
    self.assertEqual(
        lines[0], '.text: GN 2 piece(s), 60 bytes; Bazel 3, 88; the same on both sides 2, 60'
    )
    self.assertIn(
        "code only Bazel's has: 1 piece(s), 28 bytes, of 1 object file(s): C:/b/out/a.obj (28)",
        lines
    )
    self.assertEqual(text, 'bazel .text           28 %08x C:\\b\\out\\a.obj | -\n' % 105814599)

  def test_another_sections_pieces_are_counted_and_kept_and_no_code(self):
    other = pdb_listing(pieces=[('.rdata', 1, 2, 192, 40, 8), ('.gfids', 1, 6, 0, 4, 9)])
    lines, text = windows_trial.piece_differences(pdb_listing(), other)
    self.assertEqual(
        lines, [
            self.SAME[0],
            '.rdata: GN 4 piece(s), 190 bytes; Bazel 5, 230; the same on both sides 4, 190',
        ] + self.SAME[2:] + [
            '.gfids: GN 0 piece(s), 0 bytes; Bazel 1, 4; the same on both sides 0, 0',
            "the code is GN's, piece for piece",
        ]
    )
    self.assertEqual(
        text, 'bazel .gfids           4 00000009 lib_b.obj of C:\\b\\out\\b.lib | -\n'
        'bazel .rdata          40 00000008 lib_b.obj of C:\\b\\out\\b.lib | -\n'
    )

  def test_a_line_names_the_most_and_the_list_is_cut(self):
    count = windows_trial.PIECES_SHOWN + 2
    more = pdb_listing(
        names=[('name%d' % index, 1, 64 + 16 * index) for index in range(count)],
        pieces=[
            ('.text', 10 + index, 1, 64 + 16 * index, 1 + index, index) for index in range(count)
        ]
    )
    with unittest.mock.patch.object(windows_trial, 'PIECES_KEPT', 3):
      lines, text = windows_trial.piece_differences(pdb_listing(), more)
    self.assertEqual(
        lines[5:7], [
            "code only Bazel's has: 7 piece(s), 28 bytes, of 7 object file(s): "
            'object file 16 (7), object file 15 (6), object file 14 (5), object file 13 (4), '
            'object file 12 (3), and 2 more',
            "7 name(s) have code only in Bazel's, 28 bytes: "
            'name6 (7), name5 (6), name4 (5), name3 (4), name2 (3), and 2 more',
        ]
    )
    self.assertEqual(len(text.splitlines()), 4)
    self.assertTrue(text.endswith('\nand 4 more\n'))

  def test_a_long_name_is_cut(self):
    name = '?' + 'x' * 300
    more = pdb_listing(names=[(name, 1, 64)], pieces=[('.text', 0, 1, 64, 9, 5)])
    lines, text = windows_trial.piece_differences(pdb_listing(), more)
    self.assertIn(
        "1 name(s) have code only in Bazel's, 9 bytes: %s ... (9)" %
        name[:windows_trial.NAME_LENGTH], lines
    )
    self.assertIn(' | %s\n' % name, text)


class TrialRun(TrialTestCase):  # pylint: disable=too-many-instance-attributes
  """The trial from start to end, with the commands it starts recorded and their work done here."""

  GN_ARTIFACTS = [('LICENSE', b'licence', 0o666), ('a.dll', b'GN-DLL', 0o666),
                  ('tester.exe', b'MZ-gn', 0o777)]
  ARTIFACTS = [('LICENSE', b'licence', 0o644), ('a.dll', b'OUR-DLL!', 0o644),
               ('tester.exe', b'MZ-gn', 0o755)]

  def setUp(self):
    super().setUp()
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_debug')
    self.started = []
    self.build_verdict = 'exit 0'
    self.build_output = ''
    self.description = {'a': 1}
    # What a run_tests.py step would print, and how it ends.
    self.tests_verdict = 'exit 0'
    self.tests_output = ''
    self.gn_writes = True
    self.fetched = []
    # What llvm-pdbutil would write of each side's PDB, and how it ends.
    self.pdbs = {'gn': pdb_text(), 'bazel': pdb_text(code=(48, 99))}
    self.pdb_verdict = 'exit 0'
    self.luci_realm = self.patched(bazel_ci, 'luci_realm', bazel_ci.TRY_REALM)
    self.end_server = self.patched(bazel_ci, 'end_server', None)
    self.revision = self.patched(windows_trial, 'revision', COMMIT)
    self.download = self.patched(windows_trial, 'download', None)
    self.download.side_effect = self.fetch

  def patched(self, module, name, value):
    """Replaces a function of `module` by a mock that returns `value`, for the test; the mock."""
    patcher = unittest.mock.patch.object(module, name, return_value=value)
    self.addCleanup(patcher.stop)
    return patcher.start()

  def fetch(self, url, target, limit):
    """GN's archive of the address, as the bucket would have it; artifacts.zip alone is there."""
    self.fetched.append((url, limit))
    if not url.endswith('/windows-x64/artifacts.zip'):
      return 'HTTP Error 404: Not Found'
    archive(target, self.GN_ARTIFACTS)
    return None

  def run_command(self, name, command, limit, **options):
    """What Probe.run would have started, done here: tools/gn, the build, llvm-readobj."""
    self.started.append((name, command, limit, options))
    output = os.path.join(self.logs, windows_trial.PREFIX + name + '.txt')
    text = ''
    if name == 'gn' and self.gn_writes:
      os.makedirs(self.out)
      for file, content in ((bazel_ci.NINJA_FILE, 'rule x\n'), (bazel_ci.BAZEL_JSON,
                                                                json.dumps(self.description))):
        with open(os.path.join(self.out, file), 'w', encoding='utf-8') as stream:
          stream.write(content)
    elif name == 'build' and self.build_verdict == 'exit 0':
      archive(
          os.path.join(self.out, 'zip_archives', 'windows-x64', 'artifacts.zip'), self.ARTIFACTS
      )
    elif name == 'build':
      text = self.build_output
    elif name.startswith('tests_'):
      text = self.tests_output
    elif name.startswith('links_'):
      whose = 'gn' if name.endswith('_gn') else 'bazel'
      text = LINKS % ('Run', 'C:\\b\\out\\a.dll.pdb' if whose == 'gn' else 'a.dll.pdb')
    elif name.startswith('sections_'):
      text = SECTIONS % ('0x400' if name.endswith('_gn') else '0x200')
    elif name.startswith('pieces_'):
      text = self.pdbs['gn' if name.endswith('_gn') else 'bazel']
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(text)
    if name == 'build':
      return self.build_verdict, output
    if name.startswith('tests_'):
      return self.tests_verdict, output
    if name.startswith('pieces_'):
      return self.pdb_verdict, output
    return ('exit 0' if name != 'gn' or self.gn_writes else 'exit 1'), output

  def trial(self, budget=3600, name='ci\\host_debug', own_flags=False):
    probe = self.probe(budget)
    with unittest.mock.patch.object(probe, 'run', side_effect=self.run_command), \
        unittest.mock.patch.object(windows_probe, 'find_ninja', return_value='ninja.exe'):
      probe.stage('trial', windows_trial.trial, probe, BUILDER_FILE, name, own_flags)
    return probe


class TrialTest(TrialRun):
  """The build, and the archives beside GN's."""

  def test_the_builders_own_commands_in_the_builds_own_directory(self):
    self.trial()
    names = [start[0] for start in self.started]
    self.assertEqual(names[:2], ['gn', 'build'])
    written, build = self.started[0], self.started[1]
    self.assertEqual(
        written[1],
        [sys.executable, os.path.join(self.engine_src, 'flutter', 'tools', 'gn')] +
        windows_trial.bazel_flags(HOST_DEBUG['gn'])
    )
    self.assertEqual(
        build[1], ['ninja.exe', '-C', 'out/ci/host_debug'] + HOST_DEBUG['ninja']['targets']
    )
    for start in (written, build):
      self.assertEqual(start[3]['cwd'], self.engine_src)
    # The build has the time that is left, less what is kept for the rest.
    self.assertLessEqual(build[2], 3600 - windows_trial.RESERVE_SECS)
    self.assertGreater(build[2], 3600 - windows_trial.RESERVE_SECS - 60)
    # The server of the build is shut down by the directory's description.
    self.end_server.assert_called_once_with({'a': 1, 'options': [windows_trial.KEEP_GOING]})

  def test_a_presubmit_builds_without_lto_as_the_recipe_does(self):
    self.builder_file([HOST_DEBUG, HOST_RELEASE])
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_release')
    command = [sys.executable, os.path.join(self.engine_src, 'flutter', 'tools', 'gn')]
    own = windows_trial.bazel_flags(HOST_RELEASE['gn'])
    said = "a presubmit: --no-lto after the build's own flags, as the recipe has it\n"
    self.trial(name='ci\\host_release')
    self.assertEqual(self.started[0][1], command + own + ['--no-lto'])
    self.assertEqual(self.started[1][1][:3], ['ninja.exe', '-C', 'out/ci/host_release'])
    self.assertIn(said, self.report())
    self.assertIn('the flags: ' + ' '.join(own) + ' --no-lto\n', self.report())
    # Off a presubmit the build is the builder file's own.
    for realm in ('flutter:prod', None):
      with self.subTest(realm=realm):
        self.luci_realm.return_value = realm
        self.started.clear()
        self.trial(name='ci\\host_release')
        self.assertEqual(self.started[0][1], command + own)
        self.assertIn('the flags: ' + ' '.join(own) + '\n', self.report())

  def test_a_build_with_no_lto_among_its_flags_gets_no_second(self):
    self.trial()
    self.assertEqual(self.started[0][1].count('--no-lto'), 1)
    self.assertNotIn('a presubmit: --no-lto', self.report())

  def test_the_builds_own_flags_in_a_presubmit_are_a_postsubmits(self):
    self.builder_file([HOST_DEBUG, HOST_RELEASE])
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_release')
    command = [sys.executable, os.path.join(self.engine_src, 'flutter', 'tools', 'gn')]
    own = windows_trial.bazel_flags(HOST_RELEASE['gn'])
    self.trial(name='ci\\host_release', own_flags=True)
    # The build's flags as the builder file has them, and no --no-lto.
    self.assertEqual(self.started[0][1], command + own)
    report = self.report()
    self.assertIn(
        "a presubmit, and the build's own flags all the same: no --no-lto after them\n", report
    )
    self.assertNotIn('as the recipe has it', report)
    self.assertIn('the flags: ' + ' '.join(own) + '\n', report)
    # Off a presubmit the own flags are the only ones there are: no word of them.
    self.luci_realm.return_value = 'flutter:prod'
    self.started.clear()
    self.trial(name='ci\\host_release', own_flags=True)
    self.assertEqual(self.started[0][1], command + own)
    self.assertNotIn('all the same', self.report())
    self.assertIn('the flags: ' + ' '.join(own) + '\n', self.report())

  def test_own_flags_that_have_no_lto_are_the_presubmits(self):
    # ci\host_debug says --no-lto itself: its own flags are what a presubmit
    # builds, and the trial is the one without the word.
    self.trial(own_flags=True)
    report = self.report()
    self.assertEqual(self.started[0][1].count('--no-lto'), 1)
    self.assertNotIn('all the same', report)
    self.assertNotIn('are not to be compared', report)
    self.assertIn("archive: artifacts.zip: the 3 names both have are in GN's order\n", report)

  def test_a_build_with_lto_is_held_against_gns_without_its_sizes(self):
    # The debug build's archives with a release build's flags: what the
    # bucket of this test has is artifacts.zip.
    with_lto = dict(HOST_DEBUG, gn=[flag for flag in HOST_DEBUG['gn'] if flag != '--no-lto'])
    self.builder_file([with_lto])
    self.trial(own_flags=True)
    report = self.report()
    self.assertNotIn('--no-lto', ' '.join(self.started[0][1]))
    for line in (
        "archive: artifacts.zip: GN's is a presubmit's, built without link-time optimization, "
        'and this one is built with it: the sizes are not to be compared',
        # What compares is said as ever.
        "archive: artifacts.zip: the 3 names both have are in GN's order",
        "binary: a.dll in artifacts.zip: GN's 1 export(s) and 1 imported DLL(s), name for name",
    ):
      self.assertIn(line + '\n', report)
    # Without the word the same build is a presubmit's, and nothing is said.
    self.started.clear()
    self.trial()
    self.assertIn('--no-lto', self.started[0][1])
    self.assertNotIn('are not to be compared', self.report())

  def test_the_archives_beside_gns(self):
    self.trial()
    report = self.report()
    self.assertEqual(
        self.fetched, [(
            windows_trial.STORAGE %
            (bazel_ci.TRY_ENGINE_REALM, COMMIT, remote), windows_trial.DOWNLOAD_LIMIT_SECS
        ) for remote in ('windows-x64/artifacts.zip',)]
    )
    self.assertRegex(report, r'\narchive: artifacts\.zip: \d+ bytes, 3 entries\n')
    self.assertRegex(report, r"\narchive: artifacts\.zip: GN's has \d+ bytes, 3 entries\n")
    for line in (
        'the build: exit 0',
        "archive: artifacts.zip: the 3 names both have are in GN's order",
        'archive: artifacts.zip: 2 of them have the same bytes; 1 another size; '
        '0 the same size and other bytes',
        'archive: artifacts.zip: another size (GN, Bazel): a.dll (6, 8)',
        'archive: artifacts.zip: 3 have another mode (GN, Bazel): LICENSE (666, 644), '
        'a.dll (666, 644), tester.exe (777, 755)',
        'archive: dart-sdk-windows-x64.zip: not there '
        '(out/ci/host_debug/zip_archives/dart-sdk-windows-x64.zip)',
        "binary: a.dll in artifacts.zip: GN's 1 export(s) and 1 imported DLL(s), name for name",
        'binary: a.dll in artifacts.zip (GN): COFF-x86-64, 6 bytes; sections: .text 1024; '
        'its PDB: a.dll.pdb (after a directory)',
        'binary: a.dll in artifacts.zip (Bazel): COFF-x86-64, 8 bytes; sections: .text 512; '
        'its PDB: a.dll.pdb (no directory)',
        "binary: tester.exe in artifacts.zip: GN's 1 export(s) and 1 imported DLL(s), "
        'name for name',
        'out/ci/host_debug is removed again',
    ):
      self.assertIn(line + '\n', report)
    # The whole lists are files of the logs directory.
    for whose in ('gn', 'bazel'):
      with open(os.path.join(self.logs, 'windows_trial_entries_%s_artifacts.zip.txt' % whose),
                encoding='utf-8') as stream:
        self.assertEqual(len(stream.read().splitlines()), 3)
    # The directory is gone, with what the build laid in it.
    self.assertFalse(os.path.lexists(self.out))

  def test_a_build_that_is_cut_off_is_said_and_the_rest_still_runs(self):
    self.build_verdict = 'TIMEOUT after 2100 s'
    self.trial()
    report = self.report()
    self.assertIn('the build: TIMEOUT after 2100 s', report)
    self.assertIn('archive: artifacts.zip: not there', report)
    self.assertEqual(self.fetched, [])
    self.end_server.assert_called_once_with({'a': 1, 'options': [windows_trial.KEEP_GOING]})
    self.assertIn('out/ci/host_debug is removed again\n', report)
    self.assertFalse(os.path.lexists(self.out))

  def test_the_build_keeps_going_after_a_failure(self):
    # The trial's own word, after the options the build's flags gave it.
    self.description = {'a': 1, 'options': ['--//x:lto=false']}
    self.trial()
    options = ['--//x:lto=false', '--keep_going']
    self.end_server.assert_called_once_with({'a': 1, 'options': options})
    self.assertIn(
        "the build's options, the trial's own last: --//x:lto=false --keep_going\n", self.report()
    )
    # A build that ended well has no failures to say.
    self.assertNotIn('that name a failure', self.report())

  def test_a_failed_builds_failures_are_said(self):
    self.build_verdict = 'exit 1'
    self.build_output = (
        'INFO: Analyzed target //a:b\n'
        '(12:00:01) ERROR: C:/x/BUILD.bazel:1:1: Compiling a.cc failed: (Exit 1)\n'
        'a.cc(3,1): error: use of undeclared identifier\n'
        'warning: unused variable [-Werror,-Wunused-variable]\n'
        'lld-link: error: undefined symbol: main\n'
        'FAILED: bazel_install.stamp\n'
        'ninja: build stopped: subcommand failed.\n'
    )
    self.trial()
    report = self.report()
    self.assertIn('the build: exit 1', report)
    self.assertIn("the build's output has 4 line(s) that name a failure\n", report)
    said = [line[5:] for line in report.splitlines() if line.startswith('   ! ')]
    self.assertEqual(
        said, [
            '(12:00:01) ERROR: C:/x/BUILD.bazel:1:1: Compiling a.cc failed: (Exit 1)',
            'a.cc(3,1): error: use of undeclared identifier',
            'lld-link: error: undefined symbol: main',
            'FAILED: bazel_install.stamp',
        ]
    )
    # The archives are still looked for, and the directory still goes.
    self.assertIn('archive: artifacts.zip: not there', report)
    self.assertFalse(os.path.lexists(self.out))

  def test_of_many_failures_the_first_are_quoted(self):
    self.build_verdict = 'exit 1'
    count = windows_trial.FAILURES_SHOWN + 5
    self.build_output = ''.join('ERROR: number %d\n' % number for number in range(count))
    self.trial()
    report = self.report()
    self.assertIn(
        "the build's output has %d line(s) that name a failure (the first %d follow)\n" %
        (count, windows_trial.FAILURES_SHOWN), report
    )
    said = [line for line in report.splitlines() if line.startswith('   ! ')]
    self.assertEqual(len(said), windows_trial.FAILURES_SHOWN)
    self.assertEqual(said[-1], '   ! ERROR: number %d' % (windows_trial.FAILURES_SHOWN - 1))

  def test_no_output_names_no_failure(self):
    self.assertEqual(windows_trial.failure_lines(os.path.join(self.directory, 'none.txt')), [])

  def test_the_builds_output_is_kept_without_the_workers_platform(self):
    # What the probe takes out of its own builds' output: the properties of
    # the reclient configuration's platform, their values and the values'
    # parts. tools/gn talks to no worker.
    configuration = os.path.join(
        self.engine_src, 'flutter', 'build', 'rbe', 'rewrapper-windows-x64.cfg'
    )
    os.makedirs(os.path.dirname(configuration))
    with open(configuration, 'w', encoding='utf-8') as stream:
      stream.write('platform=container-image=docker://registry.test/an-image@sha256:0123456789ab\n')
    self.trial()
    written, build = self.started[0], self.started[1]
    self.assertNotIn('hide', written[3])
    self.assertEqual(
        build[3]['hide'], [
            'container-image=docker://registry.test/an-image@sha256:0123456789ab',
            'docker://registry.test/an-image@sha256:0123456789ab',
            'registry.test/an-image@sha256:0123456789ab',
            'docker://registry.test/an-image',
            'sha256:0123456789ab',
            'registry.test/an-image',
        ]
    )

  def test_without_the_directorys_files_nothing_is_built(self):
    self.gn_writes = False
    self.trial()
    self.assertEqual([start[0] for start in self.started], ['gn'])
    report = self.report()
    self.assertIn('written into out/ci/host_debug: nothing\n', report)
    self.assertIn('no build: tools/gn did not write the directory\n', report)
    self.end_server.assert_not_called()

  def test_a_directory_that_is_there_is_somebodys_and_stays(self):
    kept = os.path.join(self.out, 'build.ninja')
    os.makedirs(self.out)
    with open(kept, 'w', encoding='utf-8') as stream:
      stream.write('GN wrote this')
    self.trial()
    self.assertEqual(self.started, [])
    self.assertIn(
        "out/ci/host_debug is there already: somebody's build, left alone\n", self.report()
    )
    with open(kept, encoding='utf-8') as stream:
      self.assertEqual(stream.read(), 'GN wrote this')

  def test_no_time_left_for_a_build_starts_none(self):
    self.trial(budget=windows_trial.RESERVE_SECS + 30)
    self.assertEqual([start[0] for start in self.started], ['gn'])
    self.assertIn('the build is not started: ', self.report())
    self.assertIn('the build: not run', self.report())
    self.assertFalse(os.path.lexists(self.out))

  def test_off_a_presubmit_nothing_is_fetched(self):
    for realm, commit in (('flutter:prod', COMMIT), (bazel_ci.TRY_REALM, None), (None, COMMIT)):
      with self.subTest(realm=realm, commit=commit):
        self.luci_realm.return_value = realm
        self.revision.return_value = commit
        self.fetched.clear()
        self.trial()
        self.assertEqual(self.fetched, [])
        self.assertIn(
            "GN's archives are not fetched: this is no presubmit of a commit\n", self.report()
        )
        self.assertIn('archive: artifacts.zip: ', self.report())

  def test_an_archive_gn_has_not_uploaded_is_said(self):
    self.download.side_effect = lambda url, target, limit: 'HTTP Error 404: Not Found'
    self.trial()
    self.assertIn(
        "archive: artifacts.zip: GN's is not fetched: HTTP Error 404: Not Found\n", self.report()
    )
    self.assertNotIn('binary: ', self.report())

  def test_a_build_the_file_has_not_is_a_line_and_no_more(self):
    probe = self.probe()
    probe.stage('trial', windows_trial.trial, probe, BUILDER_FILE, 'ci\\host_release')
    self.assertIn('EXCEPTION TrialError: ', self.report())
    self.assertIn('has 0 builds named ci\\host_release', self.report())


class TrialTestsTest(TrialRun):
  """A test builder's build: its run_tests.py steps after the build, and no archive."""

  PARAMETERS = ['--variant', 'ci/host_debug_test', '--type', 'engine']

  def setUp(self):
    super().setUp()
    self.builder_file([HOST_DEBUG_TEST])
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_test')
    suites = ['//engine/a:suite', '//engine/b:suite']
    self.description = {'a': 1, 'tests': {'types': {'engine': suites}}}
    self.tests_output = (
        '//engine/a:suite        PASSED in 0.4s\n'
        '//engine/b:suite        FAILED in 1.2s\n'
    )

  def run_trial(self):
    return self.trial(name='ci\\host_debug_test')

  def test_the_steps_run_after_the_build_as_the_recipe_runs_them(self):
    self.run_trial()
    self.assertEqual([start[0] for start in self.started], ['gn', 'build', 'tests_1'])
    step = self.started[2]
    script = os.path.join(self.engine_src, 'flutter', 'testing', 'run_tests.py')
    self.assertEqual(step[1], [sys.executable, script] + self.PARAMETERS)
    self.assertEqual(step[3]['cwd'], self.engine_src)
    # The step has the time that is left, less what the removal keeps.
    self.assertLessEqual(step[2], 3600 - windows_trial.TESTS_RESERVE_SECS)
    self.assertGreater(step[2], 3600 - windows_trial.TESTS_RESERVE_SECS - 60)
    report = self.report()
    self.assertIn('1 step(s) of run_tests.py to run after the build\n', report)
    self.assertIn(
        'test step 1: Host Tests for host_debug_test: run_tests.py %s\n' %
        ' '.join(self.PARAMETERS), report
    )
    self.assertIn('test step 1: exit 0\n', report)
    # What Bazel said of each suite the directory's description has.
    self.assertIn('test: //engine/a:suite: PASSED in 0.4s\n', report)
    self.assertIn('test: //engine/b:suite: FAILED in 1.2s\n', report)
    # The server is shut down after the build and after the step, by the
    # directory's description, which has the trial's own word.
    described = {**self.description, 'options': [windows_trial.KEEP_GOING]}
    self.assertEqual(self.end_server.call_args_list, [unittest.mock.call(described)] * 2)
    self.assertIn('out/ci/host_debug_test is removed again\n', report)
    self.assertFalse(os.path.lexists(self.out))

  def test_a_build_that_uploads_nothing_holds_nothing_against_gns(self):
    self.run_trial()
    report = self.report()
    self.assertEqual(self.fetched, [])
    self.assertIn("the build uploads nothing: no archive is held against GN's\n", report)
    self.assertNotIn('#### archives', report)
    self.assertNotIn('#### pieces', report)

  def test_a_build_that_uploads_is_held_against_gns_and_has_no_step(self):
    self.builder_file([HOST_DEBUG])
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_debug')
    self.trial()
    self.assertFalse([start[0] for start in self.started if start[0].startswith('tests_')])
    report = self.report()
    self.assertNotIn('run_tests.py', report)
    self.assertNotIn('the build uploads nothing', report)
    self.assertIn('#### archives', report)
    self.assertIn('#### pieces', report)

  def test_a_step_that_fails_is_said_with_its_suites(self):
    self.tests_verdict = 'exit 3'
    self.run_trial()
    report = self.report()
    self.assertIn('test step 1: exit 3\n', report)
    self.assertIn('test: //engine/b:suite: FAILED in 1.2s\n', report)
    self.assertNotIn('EXCEPTION', report)
    self.assertFalse(os.path.lexists(self.out))

  def test_a_build_that_failed_is_followed_by_its_steps(self):
    # With --keep_going a build that failed has built what does not need
    # what failed: the suites of that much still run.
    self.build_verdict = 'exit 1'
    self.run_trial()
    self.assertEqual([start[0] for start in self.started], ['gn', 'build', 'tests_1'])
    report = self.report()
    self.assertIn('the build: exit 1\n', report)
    self.assertIn('test step 1: exit 0\n', report)
    self.assertNotIn('the tests are not run', report)

  def test_a_build_that_did_not_end_runs_no_step(self):
    for verdict in ('TIMEOUT after 1200 s', 'not run'):
      with self.subTest(verdict=verdict):
        self.build_verdict = verdict
        self.started.clear()
        self.run_trial()
        self.assertEqual([start[0] for start in self.started], ['gn', 'build'])
        self.assertIn('the tests are not run: the build did not end\n', self.report())
        self.assertFalse(os.path.lexists(self.out))

  def test_no_time_left_for_a_step_starts_none(self):
    # The build took the time there was.
    probe = self.probe()

    def run(name, command, limit, **options):
      result = self.run_command(name, command, limit, **options)
      if name == 'build':
        probe.deadline = time.time() + windows_trial.TESTS_RESERVE_SECS + 30
      return result

    with unittest.mock.patch.object(probe, 'run', side_effect=run), \
        unittest.mock.patch.object(windows_probe, 'find_ninja', return_value='ninja.exe'):
      probe.stage('trial', windows_trial.trial, probe, BUILDER_FILE, 'ci\\host_debug_test')
    self.assertEqual([start[0] for start in self.started], ['gn', 'build'])
    self.assertRegex(self.report(), r'test step 1 is not started: \d+ s are left for it\n')
    self.assertFalse(os.path.lexists(self.out))

  def test_each_step_of_run_tests_is_run_in_the_files_order(self):
    more = ['--variant', 'ci/host_debug_test', '--type', 'font-subset']
    second = {**HOST_DEBUG_TEST['tests'][0], 'name': 'More', 'parameters': more}
    self.builder_file([{**HOST_DEBUG_TEST, 'tests': HOST_DEBUG_TEST['tests'] + [second]}])
    self.run_trial()
    self.assertEqual([start[0] for start in self.started], ['gn', 'build', 'tests_1', 'tests_2'])
    self.assertEqual(self.started[2][1][-4:], self.PARAMETERS)
    self.assertEqual(self.started[3][1][-4:], more)
    report = self.report()
    self.assertIn('2 step(s) of run_tests.py to run after the build\n', report)
    self.assertIn('test step 2: More: run_tests.py %s\n' % ' '.join(more), report)
    self.assertIn('test step 2: exit 0\n', report)
    self.assertEqual(self.end_server.call_count, 3)

  def test_a_description_without_suites_leaves_the_steps_verdict(self):
    self.description = {'a': 1}
    self.run_trial()
    report = self.report()
    self.assertIn('test step 1: exit 0\n', report)
    self.assertNotIn('test: //', report)


class TrialPiecesTest(TrialRun):
  """The binaries whose PDB both archives hold."""

  def with_pdbs(self, of_gn=True, of_bazel=True):
    """Gives the archives of the two sides a PDB beside a.dll."""
    pdb = [('a.dll.pdb', b'a PDB', 0o666)]
    # pylint: disable=invalid-name
    self.GN_ARTIFACTS = TrialRun.GN_ARTIFACTS + (pdb if of_gn else [])
    self.ARTIFACTS = TrialRun.ARTIFACTS + (pdb if of_bazel else [])

  def pieces_started(self):
    return [start for start in self.started if start[0].startswith('pieces_')]

  def test_a_binarys_pdbs_are_held_against_each_other(self):
    self.with_pdbs()
    probe = self.trial()
    started = self.pieces_started()
    self.assertEqual([start[0] for start in started],
                     ['pieces_artifacts.zip_a.dll_gn', 'pieces_artifacts.zip_a.dll_bazel'])
    tool = os.path.join(
        self.engine_src, 'flutter', 'buildtools', windows_probe.PREBUILT_HOST, 'clang', 'bin',
        'llvm-pdbutil' + windows_probe.EXE
    )
    for start in started:
      self.assertEqual(
          start[1][:-1], [tool, 'dump', '--modules', '--section-contribs', '--publics']
      )
      self.assertEqual(os.path.basename(start[1][-1]), 'a.dll.pdb')
      self.assertEqual(start[2], windows_trial.PDB_LIMIT_SECS)
      # A listing is large: it is no file of the logs directory.
      self.assertEqual(start[3], {'show': 0, 'big': True})
    report = self.report()
    for line in (
        '#### pieces',
        'pieces: a.dll in artifacts.zip (gn): 3 object file(s), 12 piece(s), 3 name(s)',
        'pieces: a.dll in artifacts.zip (bazel): 3 object file(s), 12 piece(s), 3 name(s)',
        'pieces: a.dll in artifacts.zip: .text: GN 2 piece(s), 60 bytes; Bazel 2, 76; '
        'the same on both sides 1, 28',
        'pieces: a.dll in artifacts.zip: .pdata: GN 2 piece(s), 24 bytes; Bazel 2, 24; '
        'the same on both sides 2, 24',
        "pieces: a.dll in artifacts.zip: code only Bazel's has: 1 piece(s), 48 bytes, "
        'of 1 object file(s): lib_b.obj of C:/b/out/b.lib (48)',
        'pieces: a.dll in artifacts.zip: 1 name(s) have other code on the two sides, '
        "+16 bytes in Bazel's (GN, Bazel): helper (32, 48)",
        'out/ci/host_debug is removed again',
    ):
      self.assertIn(line + '\n', report)
    # The list in full is a file of the logs directory, zipped.
    kept = os.path.join(self.logs, 'windows_trial_pieces_artifacts.zip_a.dll.zip')
    with zipfile.ZipFile(kept) as stream:
      self.assertEqual(stream.namelist(), ['pieces_artifacts.zip_a.dll.txt'])
      lines = stream.read('pieces_artifacts.zip_a.dll.txt').decode('utf-8').splitlines()
    self.assertEqual([line.split()[0] for line in lines], ['gn', 'bazel'])
    # The PDBs that were unpacked for the tool are gone again.
    self.assertEqual([
        name for name in os.listdir(os.path.join(probe.scratch, 'kept')) if name.startswith('pdb')
    ], [])

  def test_a_pdb_only_one_archive_has_is_not_read(self):
    for of_gn, of_bazel in ((True, False), (False, True), (False, False)):
      with self.subTest(of_gn=of_gn, of_bazel=of_bazel):
        self.started.clear()
        self.with_pdbs(of_gn, of_bazel)
        self.trial()
        self.assertEqual(self.pieces_started(), [])
        self.assertIn("no binary has its PDB in Bazel's archive and in GN's\n", self.report())

  def test_a_listing_that_fails_is_said_and_the_other_not_started(self):
    self.with_pdbs()
    self.pdb_verdict = 'exit 1'
    self.trial()
    self.assertEqual([start[0] for start in self.pieces_started()],
                     ['pieces_artifacts.zip_a.dll_gn'])
    report = self.report()
    self.assertIn('pieces: a.dll in artifacts.zip (gn): its PDB is not read\n', report)
    self.assertNotIn('the same on both sides', report)
    self.assertIn('out/ci/host_debug is removed again\n', report)

  def test_a_listing_that_names_no_piece_is_not_read(self):
    self.with_pdbs()
    self.pdbs['bazel'] = 'llvm-pdbutil: another format\n'
    self.trial()
    self.assertEqual(len(self.pieces_started()), 2)
    report = self.report()
    self.assertIn('pieces: a.dll in artifacts.zip (bazel): its PDB is not read\n', report)
    self.assertNotIn('the same on both sides', report)

  def test_off_a_presubmit_no_pdb_is_read(self):
    self.with_pdbs()
    self.luci_realm.return_value = 'flutter:prod'
    self.trial()
    self.assertEqual(self.pieces_started(), [])

  def test_a_build_with_lto_has_no_pieces_to_hold_against_gns(self):
    self.with_pdbs()
    with_lto = dict(HOST_DEBUG, gn=[flag for flag in HOST_DEBUG['gn'] if flag != '--no-lto'])
    self.builder_file([with_lto])
    self.trial(own_flags=True)
    self.assertEqual(self.pieces_started(), [])
    self.assertIn(
        "pieces: not compared: this build has link-time optimization, and GN's of a presubmit "
        'none\n', self.report()
    )
    # The same archives without the word: the PDBs are read.
    self.started.clear()
    self.trial()
    self.assertEqual(len(self.pieces_started()), 2)


class DeadlineTest(TrialTestCase):
  """The task's deadline, as LUCI_CONTEXT's file has it."""

  def context(self, content):
    path = os.path.join(self.logs, 'luci_context.json')
    with open(path, 'w', encoding='utf-8') as stream:
      stream.write(content)
    return {'LUCI_CONTEXT': path}

  def test_the_seconds_to_the_soft_deadline(self):
    environ = self.context(json.dumps({'deadline': {'soft_deadline': 5000.5, 'grace_period': 30}}))
    self.assertEqual(windows_trial.deadline_seconds(environ, now=4000.0), 1000.5)
    # A deadline that has passed is a negative number, not none.
    self.assertEqual(windows_trial.deadline_seconds(environ, now=6000.5), -1000.0)

  def test_no_deadline_to_read(self):
    self.assertIsNone(windows_trial.deadline_seconds({}, now=1.0))
    self.assertIsNone(
        windows_trial.deadline_seconds({'LUCI_CONTEXT': os.path.join(self.logs, 'none')}, now=1.0)
    )
    for content in ('', 'not JSON', '[]', '{}', '{"deadline": null}', '{"deadline": {}}',
                    '{"deadline": {"soft_deadline": "soon"}}', '{"deadline": {"soft_deadline": 0}}',
                    '{"deadline": [1]}', '{"realm": {"name": "flutter:try"}}'):
      with self.subTest(content=content):
        self.assertIsNone(windows_trial.deadline_seconds(self.context(content), now=1.0))


class MainTest(TrialTestCase):

  def main_with(self, arguments, deadline):
    """Runs main with a trial that does nothing; the mock that stood for the trial."""
    with unittest.mock.patch.dict(os.environ, {'FLUTTER_LOGS_DIR': self.logs}), \
        unittest.mock.patch.object(windows_probe.Probe, 'watchdog'), \
        unittest.mock.patch.object(windows_trial, 'deadline_seconds', return_value=deadline), \
        unittest.mock.patch.object(windows_trial, 'trial') as trial:
      status = windows_trial.main([
          'windows_trial.py', '--builder-file', BUILDER_FILE, '--build', 'ci\\host_release',
          '--engine-src', self.engine_src
      ] + arguments)
    self.assertEqual(status, 0)
    return trial

  def test_the_step_s_words_reach_the_trial(self):
    trial = self.main_with([], None)
    self.assertEqual(trial.call_args[0][1:], (BUILDER_FILE, 'ci\\host_release', False))
    trial = self.main_with(['--own-flags'], None)
    self.assertEqual(trial.call_args[0][1:], (BUILDER_FILE, 'ci\\host_release', True))

  def test_a_step_names_its_builder_file(self):
    # The script chooses no file by itself: the one it once named holds the
    # builds that are Bazel's already, which a trial refuses.
    with contextlib.redirect_stderr(io.StringIO()) as errors, self.assertRaises(SystemExit):
      windows_trial.main([
          'windows_trial.py', '--build', 'ci\\host_release', '--engine-src', self.engine_src
      ])
    self.assertIn('--builder-file', errors.getvalue())

  def test_the_report_says_how_far_the_deadline_is(self):
    self.main_with([], 1234.9)
    self.assertIn("the task's deadline: in 1234 s\n", self.report())
    self.main_with([], None)
    self.assertIn("the task's deadline: none to read\n", self.report())

  def test_the_exit_status_is_0_whatever_happens(self):
    with unittest.mock.patch.dict(os.environ, {'FLUTTER_LOGS_DIR': self.logs}), \
        unittest.mock.patch.object(windows_probe.Probe, 'watchdog') as watchdog, \
        unittest.mock.patch.object(windows_trial, 'trial', side_effect=RuntimeError('broken')):
      status = windows_trial.main([
          'windows_trial.py', '--builder-file', BUILDER_FILE, '--build', 'ci\\host_debug',
          '--engine-src', self.engine_src, '--budget', '100'
      ])
    self.assertEqual(status, 0)
    watchdog.assert_called_once_with(100 + windows_trial.WATCHDOG_GRACE_SECS)
    report = self.report()
    self.assertIn('EXCEPTION RuntimeError: broken', report)
    self.assertIn('#### summary', report)


if __name__ == '__main__':
  unittest.main()
