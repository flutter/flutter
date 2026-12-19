# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of gtest_parallel_run.py, the Windows form of gtest_parallel_run.sh.

What the wrapper does to the runner's command line and environment, held to
on every host: against a runner that writes down what it was started with.
"""

import json
import os
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gtest_parallel_run  # pylint: disable=wrong-import-position

# A stand-in for gtest-parallel: writes its arguments and its environment to
# the file $FAKE_RECORD names, prints $FAKE_OUTPUT and exits with $FAKE_STATUS.
FAKE_RUNNER = """
import json, os, sys
with open(os.environ['FAKE_RECORD'], 'w', encoding='utf-8') as record:
  json.dump({'argv': sys.argv[1:], 'environment': dict(os.environ)}, record)
print(os.environ.get('FAKE_OUTPUT', ''))
sys.exit(int(os.environ.get('FAKE_STATUS', '0')))
"""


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


if __name__ == '__main__':
  unittest.main()
