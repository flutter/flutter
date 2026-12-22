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
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bazel_ci  # pylint: disable=wrong-import-position
import windows_probe  # pylint: disable=wrong-import-position
import windows_trial  # pylint: disable=wrong-import-position

BUILDER_FILE = 'flutter/ci/builders/windows_host_engine.json'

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

COMMIT = '0123456789abcdef0123456789abcdef01234567'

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
SECTIONS = """Sections [
  Section {
    Number: 1
    Name: .text (2E 74 65 78 74 00 00 00)
    VirtualSize: 0x1F0
    RawDataSize: %s
  }
]
"""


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

  def test_the_checked_in_build_uploads_seven_archives(self):
    # build/bazel/ -> build/ -> flutter/ -> engine/src.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    if not os.path.isfile(os.path.join(engine_src, *BUILDER_FILE.split('/'))):
      self.skipTest('no builder files beside the module')
    build = windows_trial.builder_build(engine_src, BUILDER_FILE, 'ci\\host_debug')
    self.assertEqual(build['directory'], 'ci/host_debug')
    self.assertEqual(len(build['targets']), 7)
    self.assertEqual(len(build['uploads']), 7)
    for local, remote in build['uploads']:
      self.assertEqual(local, 'out/ci/host_debug/zip_archives/' + remote)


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

  FACTS = (['Run', 'Stop'], ['kernel32.dll'], 'a.dll.pdb', [('.text', 512), ('.rdata', 64)], 4096)

  def test_the_same_names_and_each_sides_bytes(self):
    of_gn = self.FACTS[:2] + ('C:\\b\\out\\a.dll.pdb', [('.text', 1024)], 8192)
    self.assertEqual(
        windows_trial.binary_lines('a.dll in a.zip', of_gn, self.FACTS), [
            "binary: a.dll in a.zip: GN's 2 export(s) and 1 imported DLL(s), name for name",
            'binary: a.dll in a.zip (GN): 8192 bytes; sections: .text 1024; '
            'its PDB: a.dll.pdb (after a directory)',
            'binary: a.dll in a.zip (Bazel): 4096 bytes; sections: .text 512, .rdata 64; '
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


class TrialTest(TrialTestCase):  # pylint: disable=too-many-instance-attributes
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
    self.gn_writes = True
    self.fetched = []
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
    elif name.startswith('links_'):
      whose = 'gn' if name.endswith('_gn') else 'bazel'
      text = LINKS % ('Run', 'C:\\b\\out\\a.dll.pdb' if whose == 'gn' else 'a.dll.pdb')
    elif name.startswith('sections_'):
      text = SECTIONS % ('0x400' if name.endswith('_gn') else '0x200')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(text)
    if name == 'build':
      return self.build_verdict, output
    return ('exit 0' if name != 'gn' or self.gn_writes else 'exit 1'), output

  def trial(self, budget=3600):
    probe = self.probe(budget)
    with unittest.mock.patch.object(probe, 'run', side_effect=self.run_command), \
        unittest.mock.patch.object(windows_probe, 'find_ninja', return_value='ninja.exe'):
      probe.stage('trial', windows_trial.trial, probe, BUILDER_FILE, 'ci\\host_debug')
    return probe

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
        'binary: a.dll in artifacts.zip (GN): 6 bytes; sections: .text 1024; '
        'its PDB: a.dll.pdb (after a directory)',
        'binary: a.dll in artifacts.zip (Bazel): 8 bytes; sections: .text 512; '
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


class MainTest(TrialTestCase):

  def test_the_exit_status_is_0_whatever_happens(self):
    with unittest.mock.patch.dict(os.environ, {'FLUTTER_LOGS_DIR': self.logs}), \
        unittest.mock.patch.object(windows_probe.Probe, 'watchdog') as watchdog, \
        unittest.mock.patch.object(windows_trial, 'trial', side_effect=RuntimeError('broken')):
      status = windows_trial.main([
          'windows_trial.py', '--build', 'ci\\host_debug', '--engine-src', self.engine_src,
          '--budget', '100'
      ])
    self.assertEqual(status, 0)
    watchdog.assert_called_once_with(100 + windows_trial.WATCHDOG_GRACE_SECS)
    report = self.report()
    self.assertIn('EXCEPTION RuntimeError: broken', report)
    self.assertIn('#### summary', report)


if __name__ == '__main__':
  unittest.main()
