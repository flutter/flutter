# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of gtest_parallel_run.py, the Windows form of gtest_parallel_run.sh.

What the wrapper does to the runner's command line and environment, held to
on every host: against a runner that writes down what it was started with.
"""

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gtest_parallel_run  # pylint: disable=wrong-import-position

# A stand-in for gtest-parallel: writes its arguments, its environment and
# its working directory to the file $FAKE_RECORD names, prints $FAKE_OUTPUT
# and exits with $FAKE_STATUS.
FAKE_RUNNER = """
import json, os, sys
with open(os.environ['FAKE_RECORD'], 'w', encoding='utf-8') as record:
  json.dump({'argv': sys.argv[1:], 'environment': dict(os.environ), 'cwd': os.getcwd()}, record)
print(os.environ.get('FAKE_OUTPUT', ''))
sys.exit(int(os.environ.get('FAKE_STATUS', '0')))
"""


@contextlib.contextmanager
def copied(target, link):
  """A stand-in for a junction that every host has: for its block, `link` is a copy of `target`."""
  shutil.copytree(target, link)
  try:
    yield
  finally:
    shutil.rmtree(link)


@contextlib.contextmanager
def refused(target, link):
  """A host that makes no link."""
  raise OSError('no link from %s to %s' % (link, target))
  yield  # pylint: disable=unreachable


def told(path):
  """A path, or words with paths in them, as compared with what the working directory was told as.

  On a Windows host two spellings that differ in case are one path, and the
  working directory's spelling is the system's.
  """
  return os.path.normcase(path)


def forbidden(target, link):
  """Where no link may even be asked for."""
  raise AssertionError('a link was asked for, from %s to %s' % (link, target))


class RunfilesTreeTestCase(unittest.TestCase):
  """A test in the workspace directory of a runfiles tree, as `bazel test` starts one.

  tree/_main/package/suite.exe is the suite's binary, a file below
  tree/_main/package/assets its data and the longest path of the workspace's
  part, tree/python/tool.py a file of another repository; the test's
  temporary directory is beside the tree, and `link` is where a link to the
  tree is made in it.
  """

  def setUp(self):
    # By its real path: a Mac's temporary directory is behind a link, and
    # the working directory is always told by the real one.
    self.directory = os.path.realpath(tempfile.mkdtemp())
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    self.tree = os.path.join(self.directory, 'tree')
    self.workspace = os.path.join(self.tree, '_main')
    self.binary = os.path.join('package', 'suite.exe')
    self.longest = os.path.join(self.workspace, 'package', 'assets', 'a_scene_as_expected.png')
    temporary = os.path.join(self.directory, 'temporary')
    other = os.path.join(self.tree, 'python', 'tool.py')
    for path in (os.path.join(self.workspace, self.binary), self.longest, other):
      os.makedirs(os.path.dirname(path))
      with open(path, 'w', encoding='utf-8'):
        pass
    os.mkdir(temporary)
    self.addCleanup(os.chdir, os.getcwd())
    os.chdir(self.workspace)
    self.link = os.path.join(temporary, 'r%d' % os.getpid())
    self.test_environment = {'TEST_SRCDIR': self.tree, 'TEST_TMPDIR': temporary}


class RunnerOptionsTest(unittest.TestCase):

  def test_repeats_every_test(self):
    self.assertEqual(gtest_parallel_run.runner_options({}), ['--repeat=2'])

  def test_takes_bazels_shard(self):
    options = gtest_parallel_run.runner_options({
        'TEST_TOTAL_SHARDS': '4',
        'TEST_SHARD_INDEX': '2',
    })
    self.assertEqual(options, ['--repeat=2', '--shard_count=4', '--shard_index=2'])

  def test_sends_the_logs_to_the_undeclared_outputs(self):
    options = gtest_parallel_run.runner_options({'TEST_UNDECLARED_OUTPUTS_DIR': 'outputs'})
    self.assertEqual(options, ['--repeat=2', '--output_dir=outputs'])


class RunnerEnvironmentTest(unittest.TestCase):

  def test_drops_what_one_googletest_process_is_told(self):
    with tempfile.TemporaryDirectory() as temporary:
      environment = {name: 'x' for name in gtest_parallel_run.DROPPED}
      environment.update({'TEST_TMPDIR': temporary, 'KEPT': 'yes'})
      result = gtest_parallel_run.runner_environment(environment)
    for name in gtest_parallel_run.DROPPED:
      self.assertNotIn(name, result)
    self.assertEqual(result['KEPT'], 'yes')

  def test_keeps_the_timing_cache_in_the_tests_directory(self):
    with tempfile.TemporaryDirectory() as temporary:
      result = gtest_parallel_run.runner_environment({'TEST_TMPDIR': temporary})
      cache = os.path.join(temporary, 'gtest_parallel_run.cache')
      self.assertTrue(os.path.isdir(cache))
      self.assertEqual(result['XDG_CACHE_HOME'], cache)
      self.assertEqual(result['LOCALAPPDATA'], cache)

  def test_names_the_vulkan_drivers_manifests_by_absolute_paths(self):
    relative = os.path.join('package', 'vk_swiftshader_icd.json')
    with tempfile.TemporaryDirectory() as temporary:
      absolute = os.path.join(temporary, 'other_icd.json')
      result = gtest_parallel_run.runner_environment({
          'TEST_TMPDIR': temporary,
          'VK_DRIVER_FILES': os.pathsep.join([absolute, relative]),
      })
      without = gtest_parallel_run.runner_environment({'TEST_TMPDIR': temporary})
    # Each entry by itself: the absolute one as it is, the relative one from here.
    self.assertEqual(
        result['VK_DRIVER_FILES'], os.pathsep.join([absolute,
                                                    os.path.join(os.getcwd(), relative)])
    )
    # A suite that names none gets none.
    self.assertNotIn('VK_DRIVER_FILES', without)

  def test_names_the_fixtures_directory_by_its_absolute_path(self):
    relative = os.path.join('package', 'assets')
    absolute = os.path.abspath('other_assets')
    with tempfile.TemporaryDirectory() as temporary:
      result = gtest_parallel_run.runner_environment({
          'TEST_TMPDIR': temporary,
          'FLUTTER_TEST_FIXTURES_DIR': relative,
      })
      kept = gtest_parallel_run.runner_environment({
          'TEST_TMPDIR': temporary,
          'FLUTTER_TEST_FIXTURES_DIR': absolute,
      })
      without = gtest_parallel_run.runner_environment({'TEST_TMPDIR': temporary})
    # A relative one from here; an absolute one as it is.
    self.assertEqual(result['FLUTTER_TEST_FIXTURES_DIR'], os.path.join(os.getcwd(), relative))
    self.assertEqual(kept['FLUTTER_TEST_FIXTURES_DIR'], absolute)
    # A suite that names none gets none.
    self.assertNotIn('FLUTTER_TEST_FIXTURES_DIR', without)

  def test_keeps_an_absolute_path_and_an_empty_entry_as_they_are(self):
    absolute = os.path.abspath('other_icd.json')
    self.assertEqual(gtest_parallel_run.absolute_entries(absolute), absolute)
    self.assertEqual(
        gtest_parallel_run.absolute_entries(os.pathsep.join(['', 'a.json'])),
        os.pathsep.join(['', os.path.join(os.getcwd(), 'a.json')])
    )


class AllowedFailureTest(unittest.TestCase):

  def test_finds_an_allowed_string_in_the_output(self):
    allowed = 'first message\n\nsecond message'
    self.assertEqual(
        gtest_parallel_run.allowed_failure('... the second message ...', allowed), 'second message'
    )

  def test_finds_none_in_other_output(self):
    self.assertIsNone(gtest_parallel_run.allowed_failure('a crash', 'first message'))


class BinaryOfTest(unittest.TestCase):

  def test_is_the_word_before_the_tests_arguments(self):
    self.assertEqual(
        gtest_parallel_run.binary_of(['--workers=8', 'suite.exe', '--', '--flag', 'word']),
        'suite.exe'
    )

  def test_is_the_last_word_when_the_tests_get_none(self):
    self.assertEqual(gtest_parallel_run.binary_of(['--workers=8', 'suite.exe']), 'suite.exe')

  def test_is_none_when_no_word_stands_there(self):
    self.assertIsNone(gtest_parallel_run.binary_of(['--', '--flag']))
    self.assertIsNone(gtest_parallel_run.binary_of([]))


class PlaceInTest(unittest.TestCase):

  def test_names_a_directory_from_the_tree(self):
    tree = os.path.abspath('tree')
    self.assertEqual(gtest_parallel_run.place_in(tree, os.path.join(tree, '_main')), '_main')
    self.assertEqual(
        gtest_parallel_run.place_in(tree, os.path.join(tree, '_main', 'package')),
        os.path.join('_main', 'package')
    )
    self.assertEqual(gtest_parallel_run.place_in(tree, tree), os.curdir)
    # A name that only begins like the way out.
    self.assertEqual(gtest_parallel_run.place_in(tree, os.path.join(tree, '..x')), '..x')

  def test_names_none_outside_it(self):
    tree = os.path.abspath('tree')
    self.assertIsNone(gtest_parallel_run.place_in(tree, os.path.dirname(tree)))
    self.assertIsNone(gtest_parallel_run.place_in(tree, tree + '_other'))
    self.assertIsNone(gtest_parallel_run.place_in(tree, os.path.abspath('..tree')))


class JunctionTest(unittest.TestCase):
  """What cmd.exe is asked for and what becomes of the junction; no link is made here."""

  def test_asks_cmd_for_a_junction_by_paths_with_backslashes(self):
    link = 'C:/out/_tmp/1f/r7'
    with mock.patch.dict(os.environ, {'COMSPEC': 'cmd.test'}):
      with mock.patch.object(subprocess, 'check_call') as made:
        with mock.patch.object(os, 'rmdir') as removed:
          with gtest_parallel_run.junction('C:/out/bin/suite.bat.runfiles', link):
            # The link, then what it leads to; a slash would start an option.
            self.assertEqual(
                made.call_args[0][0], [
                    'cmd.test', '/c', 'mklink', '/J', 'C:\\out\\_tmp\\1f\\r7',
                    'C:\\out\\bin\\suite.bat.runfiles'
                ]
            )
            removed.assert_not_called()
          # Afterwards the link goes, as the directory it is to Windows.
          removed.assert_called_once_with(link)
    self.assertEqual(made.call_count, 1)

  def test_asks_the_cmd_of_the_path_where_none_is_named(self):
    with mock.patch.dict(os.environ):
      os.environ.pop('COMSPEC', None)
      with mock.patch.object(subprocess, 'check_call') as made:
        with mock.patch.object(os, 'rmdir'):
          with gtest_parallel_run.junction('C:/tree', 'C:/tmp/r7'):
            pass
    self.assertEqual(made.call_args[0][0][0], 'cmd.exe')

  def test_a_junction_that_is_not_made_is_an_error(self):
    # And nothing is removed for it.
    failure = subprocess.CalledProcessError(1, 'mklink')
    with mock.patch.object(subprocess, 'check_call', side_effect=failure):
      with mock.patch.object(os, 'rmdir') as removed:
        with self.assertRaises(subprocess.CalledProcessError):
          with gtest_parallel_run.junction('C:/tree', 'C:/tmp/r7'):
            self.fail('the block ran')
    removed.assert_not_called()

  def test_says_a_junction_that_cannot_be_removed(self):
    with mock.patch.object(subprocess, 'check_call'):
      with mock.patch.object(os, 'rmdir', side_effect=OSError('in use')):
        with contextlib.redirect_stdout(io.StringIO()) as said:
          with gtest_parallel_run.junction('C:/tree', 'C:/tmp/r7'):
            pass
    self.assertIn('the junction C:/tmp/r7 is still there: in use', said.getvalue())


class LongestPathTest(RunfilesTreeTestCase):

  def test_is_the_longest_of_the_files_below(self):
    self.assertEqual(gtest_parallel_run.longest_path(self.workspace), self.longest)
    # The same file by the same path from further up,
    self.assertEqual(gtest_parallel_run.longest_path(self.tree), self.longest)
    # and where it is not below, the longest that is.
    other = os.path.join(self.tree, 'python')
    self.assertEqual(gtest_parallel_run.longest_path(other), os.path.join(other, 'tool.py'))

  def test_is_empty_where_there_is_no_file(self):
    empty = os.path.join(self.directory, 'empty')
    os.makedirs(os.path.join(empty, 'directory'))
    self.assertEqual(gtest_parallel_run.longest_path(empty), '')
    self.assertEqual(gtest_parallel_run.longest_path(os.path.join(self.directory, 'none')), '')

  def test_follows_the_links_of_a_runfiles_tree(self):
    with mock.patch.object(os, 'walk', return_value=iter([])) as walk:
      self.assertEqual(gtest_parallel_run.longest_path('here'), '')
    walk.assert_called_once_with('here', followlinks=True)

  def test_looks_into_no_more_directories_than_it_may(self):
    top = os.path.join(self.directory, 'top')
    below = os.path.join(top, 'below', 'a_longer_name.txt')
    os.makedirs(os.path.dirname(below))
    for path in (os.path.join(top, 'a.txt'), below):
      with open(path, 'w', encoding='utf-8'):
        pass
    self.assertEqual(gtest_parallel_run.longest_path(top, most=2), below)
    # The directory itself and none below it; then not even that.
    self.assertEqual(gtest_parallel_run.longest_path(top, most=1), os.path.join(top, 'a.txt'))
    self.assertEqual(gtest_parallel_run.longest_path(top, most=0), '')
    self.assertEqual(gtest_parallel_run.longest_path(top), below)


class ShortPathTest(RunfilesTreeTestCase):

  def short_path(self, limit, linked=copied, binary=None, **environment):
    return gtest_parallel_run.short_path_to(
        binary or self.binary, dict(self.test_environment, **environment), limit, linked
    )

  def test_leaves_a_suite_within_the_limit_where_it_is(self):
    with self.short_path(len(self.longest), linked=forbidden) as link:
      self.assertIsNone(link)
      self.assertEqual(told(os.getcwd()), told(self.workspace))

  def test_leaves_a_host_without_a_limit_alone(self):
    with mock.patch.object(os, 'walk', side_effect=AssertionError('the tree was read')):
      with self.short_path(None, linked=forbidden) as link:
        self.assertIsNone(link)
        self.assertEqual(told(os.getcwd()), told(self.workspace))

  def test_runs_a_suite_with_a_file_over_the_limit_from_a_link(self):
    # The binary can be started from where it is; a file of the data is
    # one character too far.
    limit = len(self.longest) - 1
    self.assertLess(len(os.path.abspath(self.binary)), limit)
    with contextlib.redirect_stdout(io.StringIO()) as said:
      with self.short_path(limit) as link:
        self.assertEqual(link, self.link)
        # The same place under the link, and the binary by the same name.
        self.assertEqual(told(os.getcwd()), told(os.path.join(self.link, '_main')))
        self.assertTrue(os.path.isfile(self.binary))
        # The whole tree: what the launcher names beside the workspace.
        self.assertTrue(os.path.isfile(os.path.join(os.pardir, 'python', 'tool.py')))
    # Afterwards: back where it was, and the link is gone.
    self.assertEqual(told(os.getcwd()), told(self.workspace))
    self.assertFalse(os.path.lexists(self.link))
    found = '%s is %d characters long, more than the %d' % (self.longest, len(self.longest), limit)
    self.assertIn(told(found), told(said.getvalue()))
    self.assertIn('; run from %s, a link to the runfiles tree.' % self.link, said.getvalue())

  def test_measures_the_binary_wherever_it_is(self):
    # A binary of another repository, further from the root than any file
    # of the workspace's part: every one of those is within the limit.
    binary = os.path.join(os.pardir, 'another_repository', 'a_binary_with_a_longer_name.exe')
    path = os.path.join(self.tree, 'another_repository', 'a_binary_with_a_longer_name.exe')
    self.assertGreater(len(path), len(self.longest))
    with contextlib.redirect_stdout(io.StringIO()) as said:
      with self.short_path(len(self.longest), binary=binary) as link:
        self.assertEqual(link, self.link)
    self.assertIn(told('%s is %d characters long' % (path, len(path))), told(said.getvalue()))

  def test_takes_the_link_away_when_the_run_fails(self):
    with contextlib.redirect_stdout(io.StringIO()):
      with self.assertRaisesRegex(RuntimeError, 'the run failed'):
        with self.short_path(len(self.longest) - 1):
          raise RuntimeError('the run failed')
    self.assertEqual(told(os.getcwd()), told(self.workspace))
    self.assertFalse(os.path.lexists(self.link))

  def test_says_where_no_test_has_its_runfiles_and_stays(self):
    for tree in ('', os.path.join(self.directory, 'another_tree')):
      with contextlib.redirect_stdout(io.StringIO()) as said:
        with self.short_path(len(self.longest) - 1, linked=forbidden, TEST_SRCDIR=tree) as link:
          self.assertIsNone(link)
          self.assertEqual(told(os.getcwd()), told(self.workspace))
      self.assertIn(
          '; no link is made: this is not the runfiles tree of a test (TEST_SRCDIR: %s).' %
          (tree or 'not set'), said.getvalue()
      )

  def test_says_a_link_that_cannot_be_made_and_stays(self):
    with contextlib.redirect_stdout(io.StringIO()) as said:
      with self.short_path(len(self.longest) - 1, linked=refused) as link:
        self.assertIsNone(link)
        self.assertEqual(told(os.getcwd()), told(self.workspace))
    self.assertIn(
        ', and no link to the runfiles tree could be made at %s: ' % self.link, said.getvalue()
    )
    self.assertIn('no link from %s to %s' % (self.link, self.tree), said.getvalue())

  def test_only_a_windows_host_has_a_limit(self):
    self.assertIsNone(gtest_parallel_run.longest_path_on('posix'))
    self.assertIsNotNone(gtest_parallel_run.longest_path_on('nt'))
    self.assertEqual(gtest_parallel_run.LONGEST_PATH, gtest_parallel_run.longest_path_on(os.name))

  def test_the_windows_limit_is_the_longest_path_a_builder_started(self):
    # A builder started a suite's binary at 257 characters and none at 259
    # (error 206): a suite whose longest path is 257 stays where it is, and
    # one character more is run from a link.
    limit = gtest_parallel_run.longest_path_on('nt')
    self.assertEqual(limit, 257)
    with mock.patch.object(gtest_parallel_run, 'longest_path', return_value='p' * 257), \
        self.short_path(limit, linked=forbidden, binary='b') as link:
      self.assertIsNone(link)
    with contextlib.redirect_stdout(io.StringIO()) as said, \
        mock.patch.object(gtest_parallel_run, 'longest_path', return_value='p' * 258), \
        self.short_path(limit, binary='b') as link:
      self.assertIsNotNone(link)
    self.assertIn('is 258 characters long, more than the 257', said.getvalue())


class MainTest(unittest.TestCase):

  def setUp(self):
    self.directory = tempfile.mkdtemp()
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    self.runner = os.path.join(self.directory, 'fake_runner.py')
    with open(self.runner, 'w', encoding='utf-8') as runner:
      runner.write(FAKE_RUNNER)
    self.record = os.path.join(self.directory, 'record.json')
    self.environment = {
        name: value
        for name, value in os.environ.items()
        if not name.startswith(('TEST_', 'GTEST_', 'FAKE_', 'FLUTTER_GTEST_', 'XML_'))
    }
    self.environment.update({'TEST_TMPDIR': self.directory, 'FAKE_RECORD': self.record})

  def run_main(self, arguments, **environment):
    self.environment.update(environment)
    status = gtest_parallel_run.main(['gtest_parallel_run.py', sys.executable, self.runner] +
                                     arguments, self.environment)
    recorded = None
    if os.path.exists(self.record):
      with open(self.record, encoding='utf-8') as record:
        recorded = json.load(record)
    return status, recorded

  def test_puts_its_options_ahead_of_the_callers(self):
    status, recorded = self.run_main(['--workers=8', '--repeat=1', 'suite.exe', '--', '--flag'])
    self.assertEqual(status, 0)
    self.assertEqual(
        recorded['argv'], ['--repeat=2', '--workers=8', '--repeat=1', 'suite.exe', '--', '--flag']
    )

  def test_passes_the_shard_on_and_touches_its_status_file(self):
    status_file = os.path.join(self.directory, 'shard.status')
    status, recorded = self.run_main(['suite.exe', '--'],
                                     TEST_TOTAL_SHARDS='3',
                                     TEST_SHARD_INDEX='1',
                                     TEST_SHARD_STATUS_FILE=status_file,
                                     GTEST_TOTAL_SHARDS='3',
                                     GTEST_SHARD_INDEX='1')
    self.assertEqual(status, 0)
    self.assertEqual(
        recorded['argv'], ['--repeat=2', '--shard_count=3', '--shard_index=1', 'suite.exe', '--']
    )
    self.assertTrue(os.path.exists(status_file))
    self.assertNotIn('GTEST_TOTAL_SHARDS', recorded['environment'])
    self.assertNotIn('GTEST_SHARD_INDEX', recorded['environment'])

  def test_keeps_bazels_result_files_from_the_tests(self):
    _, recorded = self.run_main(['suite.exe', '--'],
                                XML_OUTPUT_FILE=os.path.join(self.directory, 'test.xml'),
                                TEST_PREMATURE_EXIT_FILE=os.path.join(self.directory, 'exit'))
    self.assertNotIn('XML_OUTPUT_FILE', recorded['environment'])
    self.assertNotIn('TEST_PREMATURE_EXIT_FILE', recorded['environment'])

  def test_gives_the_tests_the_manifest_by_its_absolute_path(self):
    relative = os.path.join('package', 'vk_swiftshader_icd.json')
    _, recorded = self.run_main(['suite.exe', '--'], VK_DRIVER_FILES=relative)
    self.assertEqual(
        recorded['environment']['VK_DRIVER_FILES'], os.path.join(os.getcwd(), relative)
    )

  def test_returns_the_runners_exit_code(self):
    status, _ = self.run_main(['suite.exe', '--'], FAKE_STATUS='3')
    self.assertEqual(status, 3)

  def test_lets_a_failure_with_allowed_output_pass(self):
    status, _ = self.run_main(['suite.exe', '--'],
                              FAKE_STATUS='1',
                              FAKE_OUTPUT='the compiler said: a known message, again',
                              FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT='another\na known message')
    self.assertEqual(status, 0)

  def test_keeps_a_failure_with_other_output(self):
    status, _ = self.run_main(['suite.exe', '--'],
                              FAKE_STATUS='1',
                              FAKE_OUTPUT='a crash',
                              FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT='a known message')
    self.assertEqual(status, 1)

  def test_says_how_it_is_called(self):
    self.assertEqual(gtest_parallel_run.main(['gtest_parallel_run.py', 'python3'], {}), 2)


class MainShortPathTest(RunfilesTreeTestCase):
  """The whole wrapper on a suite in a runfiles tree, against the runner that writes things down."""

  def setUp(self):
    super().setUp()
    self.runner = os.path.join(self.directory, 'fake_runner.py')
    with open(self.runner, 'w', encoding='utf-8') as runner:
      runner.write(FAKE_RUNNER)
    self.record = os.path.join(self.directory, 'record.json')
    self.environment = {
        name: value
        for name, value in os.environ.items()
        if not name.startswith(('TEST_', 'GTEST_', 'FAKE_', 'FLUTTER_GTEST_', 'XML_', 'VK_'))
    }
    self.environment.update(self.test_environment)
    self.environment['FAKE_RECORD'] = self.record

  def run_main(self, limit, linked=copied, binary=None, **environment):
    self.environment.update(environment)
    arguments = ['gtest_parallel_run.py', sys.executable, self.runner]
    arguments += [binary or self.binary, '--', '--flag']
    # What the wrapper says goes nowhere (a stream of bytes underneath, as
    # the wrapper copies the runner's output by the byte).
    quiet = io.TextIOWrapper(io.BytesIO(), encoding='utf-8')
    with mock.patch.object(gtest_parallel_run, 'LONGEST_PATH', limit):
      with mock.patch.object(gtest_parallel_run, 'junction', linked):
        with contextlib.redirect_stdout(quiet):
          status = gtest_parallel_run.main(arguments, self.environment)
    with open(self.record, encoding='utf-8') as record:
      return status, json.load(record)

  def test_runs_a_suite_over_the_limit_from_the_link(self):
    relative = os.path.join('package', 'vk_swiftshader_icd.json')
    limit = len(self.longest) - 1
    status, recorded = self.run_main(limit, FAKE_STATUS='3', VK_DRIVER_FILES=relative)
    self.assertEqual(status, 3)
    # The same words, started from the same place under the link,
    self.assertEqual(recorded['argv'], ['--repeat=2', self.binary, '--', '--flag'])
    self.assertEqual(told(recorded['cwd']), told(os.path.join(self.link, '_main')))
    # which is where a relative name of the environment is made absolute from.
    self.assertEqual(
        told(recorded['environment']['VK_DRIVER_FILES']),
        told(os.path.join(self.link, '_main', relative))
    )
    self.assertEqual(told(os.getcwd()), told(self.workspace))
    self.assertFalse(os.path.lexists(self.link))

  def test_names_the_fixtures_from_where_the_tests_run(self):
    relative = os.path.join('package', 'assets')
    # Under the link for a suite over the limit,
    _, recorded = self.run_main(len(self.longest) - 1, FLUTTER_TEST_FIXTURES_DIR=relative)
    self.assertEqual(
        told(recorded['environment']['FLUTTER_TEST_FIXTURES_DIR']),
        told(os.path.join(self.link, '_main', relative))
    )
    # and in the tree for one within it.
    _, recorded = self.run_main(
        len(self.longest), linked=forbidden, FLUTTER_TEST_FIXTURES_DIR=relative
    )
    self.assertEqual(
        told(recorded['environment']['FLUTTER_TEST_FIXTURES_DIR']),
        told(os.path.join(self.workspace, relative))
    )

  def test_runs_a_suite_within_the_limit_where_it_is(self):
    status, recorded = self.run_main(len(self.longest), linked=forbidden)
    self.assertEqual(status, 0)
    self.assertEqual(recorded['argv'], ['--repeat=2', self.binary, '--', '--flag'])
    self.assertEqual(told(recorded['cwd']), told(self.workspace))

  def test_measures_the_binary_it_is_given(self):
    # One of another repository, further from the root than any file of
    # the workspace's part, each of which is within the limit.
    binary = os.path.join(os.pardir, 'another_repository', 'a_binary_with_a_longer_name.exe')
    status, recorded = self.run_main(len(self.longest), binary=binary)
    self.assertEqual(status, 0)
    self.assertEqual(recorded['argv'], ['--repeat=2', binary, '--', '--flag'])
    self.assertEqual(told(recorded['cwd']), told(os.path.join(self.link, '_main')))

  def test_keeps_the_link_while_an_allowed_failure_is_read(self):
    status, recorded = self.run_main(
        len(self.longest) - 1,
        FAKE_STATUS='1',
        FAKE_OUTPUT='a known message',
        FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT='a known message'
    )
    self.assertEqual(status, 0)
    self.assertEqual(told(recorded['cwd']), told(os.path.join(self.link, '_main')))
    self.assertFalse(os.path.lexists(self.link))


if __name__ == '__main__':
  unittest.main()
