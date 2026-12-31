#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of bazel_ci.py: the match of tools/gn flags against the builds table, the files.

Run from this directory: `python3 bazel_ci_test.py`; CI runs it as
//engine/src/flutter/build/bazel:bazel_ci_test.
"""

import collections
import contextlib
import io
import json
import os
import pathlib
import re
import stat
import subprocess
import sys
import tempfile
import unittest
import unittest.mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bazel_ci  # pylint: disable=wrong-import-position

HOST_DEBUG_UNOPT = {
    'file': 'linux_unopt.json',
    'name': 'ci/host_debug_unopt',
    'gn': [
        '--target-dir', 'ci/host_debug_unopt', '--runtime-mode', 'debug', '--unoptimized',
        '--prebuilt-dart-sdk', '--asan', '--dart-debug', '--rbe', '--no-goma'
    ],
    'build_directory': 'ci/host_debug_unopt',
    'config': 'ci_host_debug_unopt',
    'unsupported': [],
    'install': '//engine/src/flutter/ci/builders:ci_host_debug_unopt',
    'ninja_targets': ['flutter/tools/font_subset', 'flutter:unittests', 'sky_engine'],
    'ninja_targets_not_built': [],
    'ninja_targets_tested': [],
    'tests': {
        'suite': '//engine/src/flutter/ci/builders:ci_host_debug_unopt_tests',
        'types': {
            'dart': ['//engine/src/flutter/testing/dart:dart'],
            'engine': [
                '//engine/src/flutter/fml:fml_unittests', '//engine/src/flutter/flow:flow_unittests'
            ],
        },
        'binaries': [],
        'scripts': ['//engine/src/flutter:gn_test'],
        'missing': ['the benchmarks type'],
    },
}

# The same directory, other flags (linux_unopt.json's host_debug_no_prebuilt_dart_sdk
# shares ci/host_debug with linux_host_engine.json's ci/host_debug).
HOST_DEBUG = {
    **HOST_DEBUG_UNOPT,
    'file': 'linux_host_engine.json',
    'name': 'ci/host_debug',
    'gn': [
        '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-lto', '--rbe', '--no-goma'
    ],
    'build_directory': 'ci/host_debug',
    'config': 'ci_host_debug',
    'install': '//engine/src/flutter/ci/builders:ci_host_debug',
}
HOST_DEBUG_NO_PREBUILT = {
    **HOST_DEBUG,
    'file': 'linux_unopt.json',
    'name': 'ci/host_debug_no_prebuilt_dart_sdk',
    'gn': [
        '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-prebuilt-dart-sdk',
        '--rbe'
    ],
    'config': 'host_debug_no_prebuilt_dart_sdk',
    'install': '//engine/src/flutter/ci/builders:host_debug_no_prebuilt_dart_sdk',
}
UNSUPPORTED = {
    **HOST_DEBUG,
    'name': 'ci/host_debug_fancy',
    'gn': ['--target-dir', 'ci/host_debug_fancy', '--fancy'],
    'build_directory': 'ci/host_debug_fancy',
    'config': None,
    'unsupported': ["--fancy (not in the converter's table of tools/gn flags)"],
    'install': None,
}
BUILDS = [HOST_DEBUG_UNOPT, HOST_DEBUG, HOST_DEBUG_NO_PREBUILT, UNSUPPORTED]

# The Windows builds that upload archives, all of them Bazel's: the three
# of windows_host_engine.json, the three of windows_arm_host_engine.json and
# the six of windows_android_aot_engine.json.
WINDOWS_BUILDS_THAT_SHIP = (
    'ci\\host_debug',
    'ci\\host_profile',
    'ci\\host_release',
    'ci\\host_debug_arm64',
    'ci\\host_profile_arm64',
    'ci\\host_release_arm64',
    'ci\\android_profile',
    'ci\\android_profile_arm64',
    'ci\\android_profile_x64',
    'ci\\android_release',
    'ci\\android_release_arm64',
    'ci\\android_release_x64',
)

# A Windows machine's build, as the table has windows_host_engine.json's.
WINDOWS_HOST_DEBUG = {
    'file': 'windows_host_engine.json',
    'name': 'ci\\host_debug',
    'gn': [
        '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-lto', '--no-rbe',
        '--bazel', '--bazel-rbe'
    ],
    'build_directory': 'ci/host_debug',
    'config': 'windows_host_debug',
    'unsupported': [],
    'install': '//engine/src/flutter/ci/builders:windows_host_debug',
    'ninja_targets': ['flutter/build/archives:artifacts', 'flutter/tools/font_subset'],
    'ninja_targets_not_built': [],
    'ninja_targets_tested': [],
    'tests': {'suite': None, 'types': {}, 'binaries': [], 'scripts': [], 'missing': []},
}


class NormalizedFlagsTest(unittest.TestCase):

  def test_infrastructure_flags_and_engine_version_drop_out(self):
    self.assertEqual(
        bazel_ci.normalized_flags([
            '--bazel', '--target-dir', 'ci/x', '--rbe', '--no-goma', '--no-rbe',
            '--rbe-server-address=unix:///tmp/rbe/reproxy.sock', '--gn-args=engine_version="abc"',
            '--android-cpu=arm64', '--no-bazel-rbe', '--xcode-symlinks'
        ]), ['--target-dir', 'ci/x', '--android-cpu', 'arm64']
    )

  def test_the_rbe_flags_are_read_and_the_last_wins(self):
    self.assertIsNone(bazel_ci.rbe_flag(['--bazel', '--target-dir', 'ci/x', '--no-goma']))
    self.assertIs(bazel_ci.rbe_flag(['--bazel', '--target-dir', 'ci/x', '--no-rbe']), False)
    self.assertIs(bazel_ci.rbe_flag(['--rbe', '--bazel']), True)
    self.assertIs(bazel_ci.rbe_flag(['--bazel', '--no-bazel-rbe']), False)
    self.assertIs(bazel_ci.rbe_flag(['--bazel', '--bazel-rbe']), True)
    self.assertIs(bazel_ci.rbe_flag(['--no-bazel-rbe', '--bazel-rbe']), True)
    self.assertIs(bazel_ci.rbe_flag(['--bazel-rbe', '--no-bazel-rbe']), False)

  def test_the_recipes_no_rbe_takes_a_build_off_rbe(self):
    # A builder file's build on RBE: --no-rbe for the recipe (no reclient
    # proxy around ninja), then --bazel-rbe for the build.
    build = ['--target-dir', 'ci/x', '--no-rbe', '--xcode-symlinks', '--bazel', '--bazel-rbe']
    self.assertIs(bazel_ci.rbe_flag(build), True)
    # An official build: the recipe appends these to the same flags.
    official = build + ['--no-goma', '--no-rbe', '--gn-args=engine_version="abc"']
    self.assertIs(bazel_ci.rbe_flag(official), False)
    # A prod build of a Mac: the file's postsubmit_overrides, upstream's
    # --no-rbe and no --bazel-rbe.
    self.assertIs(bazel_ci.rbe_flag(['--target-dir', 'ci/x', '--no-rbe', '--bazel']), False)
    # The say is not among the flags a build is matched by.
    self.assertEqual(bazel_ci.normalized_flags(official), ['--target-dir', 'ci/x'])

  def test_other_gn_args_stay(self):
    self.assertEqual(
        bazel_ci.normalized_flags(['--gn-args=dart_dynamic_modules=true']),
        ['--gn-args', 'dart_dynamic_modules=true']
    )


class MatchBuildTest(unittest.TestCase):

  def test_matches_the_recipes_flags(self):
    # The recipe appends the infrastructure flags of an official build.
    build = bazel_ci.match_build(
        BUILDS, HOST_DEBUG_UNOPT['gn'] + ['--bazel', '--no-goma', '--no-rbe']
    )
    self.assertEqual(build, {**HOST_DEBUG_UNOPT, 'options': []})

  def test_the_recipes_no_lto_turns_lto_off(self):
    # cocoon's no_lto property on a presubmit's engine builds:
    # the recipe appends --no-lto to flags that lack it.
    build = bazel_ci.match_build(BUILDS, HOST_DEBUG_UNOPT['gn'] + ['--bazel', '--no-lto'])
    self.assertEqual(build['name'], HOST_DEBUG_UNOPT['name'])
    self.assertEqual(build['options'], ['--//engine/src/flutter/build/bazel:lto=false'])
    # A build whose own flags have it matches as it is.
    self.assertEqual(bazel_ci.match_build(BUILDS, HOST_DEBUG['gn'] + ['--bazel'])['options'], [])
    # A ThinLTO build the same: its --thin-lto stays among the flags, and says
    # nothing once LTO is off (tools/gn: use_thin_lto under enable_lto alone).
    thin = {
        **HOST_DEBUG,
        'file': 'linux_host_desktop_engine.json',
        'name': 'ci/host_release_desktop',
        'gn': [
            '--runtime-mode', 'release', '--thin-lto', '--target-dir', 'ci/host_release_desktop'
        ],
        'build_directory': 'ci/host_release_desktop',
        'config': 'ci_host_release_desktop',
    }
    build = bazel_ci.match_build(BUILDS + [thin], thin['gn'] + ['--bazel', '--no-lto'])
    self.assertEqual(build['name'], thin['name'])
    self.assertEqual(build['options'], ['--//engine/src/flutter/build/bazel:lto=false'])
    self.assertEqual(bazel_ci.match_build(BUILDS + [thin], thin['gn'] + ['--bazel'])['options'], [])

  def test_tells_two_builds_of_one_directory_apart(self):
    self.assertEqual(
        bazel_ci.match_build(BUILDS, HOST_DEBUG['gn'] + ['--bazel'])['name'], HOST_DEBUG['name']
    )
    self.assertEqual(
        bazel_ci.match_build(BUILDS, HOST_DEBUG_NO_PREBUILT['gn'] + ['--bazel'])['name'],
        HOST_DEBUG_NO_PREBUILT['name']
    )

  def test_no_match_names_the_directorys_builds(self):
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.match_build(
          BUILDS, ['--bazel', '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug']
      )
    message = str(raised.exception)
    self.assertIn('no build of the builder files', message)
    self.assertIn("linux_host_engine.json's ci/host_debug:", message)
    self.assertIn("linux_unopt.json's ci/host_debug_no_prebuilt_dart_sdk:", message)

  def test_no_configuration_is_refused_with_the_reason(self):
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.match_build(BUILDS, UNSUPPORTED['gn'])
    self.assertIn('has no Bazel configuration: --fancy', str(raised.exception))


def shutil_usage(total):
  """A shutil.disk_usage result of `total` bytes."""
  return collections.namedtuple('usage', 'total used free')(total, 0, total)


def host_is(test, windows):
  """For a test of what one kind of host does, on any host: Windows, or a Linux or Mac one."""
  patcher = unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=windows)
  patcher.start()
  test.addCleanup(patcher.stop)


class BuildDirectoryTest(unittest.TestCase):

  def setUp(self):
    self.tmp = tempfile.TemporaryDirectory()
    self.engine_src = os.path.join(self.tmp.name, 'checkout', 'engine', 'src')
    os.makedirs(self.engine_src)

  def tearDown(self):
    self.tmp.cleanup()

  def test_ninja_file_runs_the_install_once_for_every_target(self):
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    text = bazel_ci.ninja_file(self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk')
    # The edge runs the install through this module (which closes the
    # inherited descriptors: the Bazel server would hold ninja's pipe open
    # otherwise), from the description beside the file.
    run = [sys.executable, os.path.abspath(bazel_ci.__file__), 'install', out_dir]
    self.assertIn('\n  command = ' + bazel_ci.command_line(run) + '\n', text)
    self.assertIn(
        '  description = bazel run --config=ci_host_debug_unopt '
        f'//engine/src/flutter/ci/builders:ci_host_debug_unopt -- {out_dir}\n', text
    )
    self.assertIn('  pool = console\n', text)
    self.assertIn('\nbuild bazel_install.stamp: bazel_install\n', text)
    # ninja's escape of the colon in a GN label.
    self.assertIn('\nbuild flutter$:unittests: phony bazel_install.stamp\n', text)
    self.assertIn('\nbuild flutter/tools/font_subset: phony bazel_install.stamp\n', text)
    self.assertIn('\nbuild sky_engine: phony bazel_install.stamp\n', text)
    self.assertTrue(text.endswith('\ndefault bazel_install.stamp\n'))

  def test_install_command_from_the_description(self):
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    bazel_ci.write_build_directory(self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk')
    home = os.path.join(self.tmp.name, 'checkout', '.bazel_ci')
    description = bazel_ci.read_build_directory(out_dir)
    self.assertEqual(
        bazel_ci.install_command(description), [
            '/tools/bazelisk', '--output_user_root=' + os.path.join(home, 'output'), 'run',
            '--config=ci', '--disk_cache=' + os.path.join(home, 'disk_cache'),
            '--experimental_disk_cache_gc_max_size=40G', '--config=ci_host_debug_unopt',
            '//engine/src/flutter/ci/builders:ci_host_debug_unopt', '--', out_dir
        ]
    )
    self.assertEqual(description['environment'], {'BAZELISK_HOME': os.path.join(home, 'bazelisk')})
    # Nothing goes before PATH but on a Windows host with its runtime.
    self.assertNotIn('path', description)

  def test_the_builds_options_reach_both_commands(self):
    # The recipe's --no-lto on a build whose flags lack it: LTO off in the
    # install and in the tests.
    build = bazel_ci.match_build(BUILDS, HOST_DEBUG_UNOPT['gn'] + ['--no-lto'])
    self.assertEqual(build['options'], ['--//engine/src/flutter/build/bazel:lto=false'])
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    bazel_ci.write_build_directory(self.engine_src, build, out_dir, '/tools/bazelisk')
    description = bazel_ci.read_build_directory(out_dir)
    self.assertEqual(description['options'], ['--//engine/src/flutter/build/bazel:lto=false'])
    command = bazel_ci.install_command(description)
    self.assertEqual(
        command[command.index('--config=ci_host_debug_unopt'):], [
            '--config=ci_host_debug_unopt', '--//engine/src/flutter/build/bazel:lto=false',
            '//engine/src/flutter/ci/builders:ci_host_debug_unopt', '--', out_dir
        ]
    )
    text = bazel_ci.ninja_file(self.engine_src, build, out_dir, '/tools/bazelisk')
    self.assertIn(
        '  description = bazel run --config=ci_host_debug_unopt '
        '--//engine/src/flutter/build/bazel:lto=false '
        f'//engine/src/flutter/ci/builders:ci_host_debug_unopt -- {out_dir}\n', text
    )

  def test_install_of_a_gn_directory_is_an_error(self):
    out_dir = os.path.join(self.engine_src, 'out', 'host_debug')
    os.makedirs(out_dir)
    self.assertEqual(bazel_ci.run_install(out_dir), 1)
    self.assertEqual(bazel_ci.main(['bazel_ci.py']), 2)

  def test_a_bots_state_is_in_the_tasks_temporary_directory(self):
    # The recipe clobbers the builder cache (the checkout) at the start of
    # every build: Bazel's state goes where swarming cleans up after the
    # task, the disk cache with it -- the root .bazelrc's is in the home
    # directory, which on a bot outlives the task and nothing bounds -- and
    # the repo contents cache, which is in the home directory too, is off.
    # (A Linux or a Mac bot's: what a Windows one does is WindowsHostTest's.)
    host_is(self, windows=False)
    root = os.path.join(self.tmp.name, 'checkout')
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    # The task's temporary directory: /b/s/w/ir/tmp/t.
    task = os.path.abspath(os.path.join(os.sep, 'b', 's', 'w', 'ir', 'tmp', 't'))
    home = os.path.join(task, 'bazel_ci')
    caches = ['--disk_cache=' + os.path.join(home, 'disk_cache'), '--repo_contents_cache=']
    with unittest.mock.patch.dict(
        os.environ, {'LUCI_CONTEXT': os.path.join(task, 'luci_context.json'), 'TMPDIR': task}):
      bazel_ci.write_build_directory(
          self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk', rbe=True
      )
      description = bazel_ci.read_build_directory(out_dir)
      rbe = bazel_ci.rbe_config()
      if sys.platform.startswith('linux'):
        self.assertEqual(rbe, ['--config=rbe', bazel_ci.WRAP_RBE_FLAG])
      elif sys.platform == 'darwin':
        self.assertEqual(rbe, ['--config=rbe_mac', bazel_ci.WRAP_RBE_FLAG])
      else:
        self.assertEqual(rbe, [])
      self.assertEqual(bazel_ci.bot_cache_options(self.engine_src), caches)
      self.assertEqual(
          description['build_options'],
          bazel_ci.rbe_options(True) + bazel_ci.bot_sandbox_options() + caches
      )
      self.assertIn(
          description['build_options'], [rbe + caches, rbe + ['--sandbox_base=/dev/shm'] + caches]
      )
      # RBE is what the build's flags say (rbe_flag), on each kind of host
      # with its own config (a Windows host's: WindowsHostTest). A bot's
      # build whose flags say no, or nothing, runs on the bot: nothing but
      # the flags makes it remote, and the environment has no say.
      self.assertEqual(bazel_ci.rbe_options(True), rbe)
      self.assertEqual(bazel_ci.rbe_options(False), [])
      self.assertEqual(bazel_ci.rbe_options(), [])
      with unittest.mock.patch.dict(os.environ, {'FLUTTER_BAZEL_RBE': '1'}):
        self.assertEqual(bazel_ci.rbe_options(), [])
      for say in (False, None):
        bazel_ci.write_build_directory(
            self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk', rbe=say
        )
        local = bazel_ci.read_build_directory(out_dir)['build_options']
        # Off RBE the caches are the task's all the same: such a build takes
        # nothing from the builds the bot ran before it.
        self.assertEqual(local, bazel_ci.bot_sandbox_options() + caches)
        self.assertFalse([option for option in local if 'rbe' in option])
    self.assertEqual(
        description['startup_options'],
        ['--output_user_root=' + os.path.join(home, 'output'), '--max_idle_secs=300']
    )
    # A developer's build has no RBE unless asked (--bazel-rbe), and then a
    # Linux host's is build:rbe_dev: build:rbe with the links on the machine.
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      developer_rbe = bazel_ci.rbe_config()
      if sys.platform.startswith('linux'):
        self.assertEqual(developer_rbe, ['--config=rbe_dev', bazel_ci.WRAP_RBE_FLAG])
      else:
        self.assertEqual(developer_rbe, rbe)
      options = bazel_ci.build_options(self.engine_src)
      self.assertNotIn('--config=rbe', options)
      self.assertNotIn('--config=rbe_dev', options)
      self.assertEqual(
          bazel_ci.build_options(self.engine_src, rbe=True)[:len(developer_rbe)], developer_rbe
      )
    # The Bazel commands' own TMPDIR, and so their local actions', is beside
    # the output root and not around it: the sandbox makes an action's
    # TMPDIR writable, and the task's holds the output root.
    self.assertEqual(
        description['environment'], {
            'BAZELISK_HOME': os.path.join(home, 'bazelisk'),
            'TMPDIR': os.path.join(home, 'tmp'),
        }
    )
    output_root = description['startup_options'][0].split('=', 1)[1]
    self.assertFalse(output_root.startswith(description['environment']['TMPDIR'] + os.sep))
    # The sandboxes go to the tmpfs when it is there and large enough.
    with unittest.mock.patch.object(bazel_ci.os.path, 'isdir', return_value=True), \
        unittest.mock.patch.object(bazel_ci.shutil, 'disk_usage') as usage:
      usage.return_value = shutil_usage(64 * 1024**3)
      self.assertEqual(bazel_ci.bot_sandbox_options(), ['--sandbox_base=/dev/shm'])
      usage.return_value = shutil_usage(8 * 1024**3)
      self.assertEqual(bazel_ci.bot_sandbox_options(), [])
    with unittest.mock.patch.object(bazel_ci.os.path, 'isdir', return_value=False):
      self.assertEqual(bazel_ci.bot_sandbox_options(), [])
    with unittest.mock.patch.dict(os.environ,
                                  {'LUCI_CONTEXT': os.path.join(task, 'luci_context.json')}):
      os.environ.pop('TMPDIR', None)
      self.assertEqual(bazel_ci.bazel_home(self.engine_src), home)
    with unittest.mock.patch.dict(os.environ, {'BAZEL_CI_HOME': '/elsewhere'}):
      self.assertEqual(bazel_ci.bazel_home(self.engine_src), '/elsewhere')
    # A developer: under the checkout, with the disk cache.
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      self.assertEqual(bazel_ci.bazel_home(self.engine_src), os.path.join(root, '.bazel_ci'))
      self.assertEqual(
          bazel_ci.build_options(self.engine_src)[0],
          '--disk_cache=' + os.path.join(root, '.bazel_ci', 'disk_cache')
      )

  def test_shell_quoting_of_a_path_with_a_space(self):
    self.assertEqual(bazel_ci.shell_quote('/a b/c'), "'/a b/c'")
    self.assertEqual(bazel_ci.shell_quote('/a/b'), '/a/b')
    self.assertEqual(bazel_ci.shell_quote("it's"), "'it'\\''s'")

  def test_writes_and_reads_back_the_description(self):
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    written = bazel_ci.write_build_directory(
        self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk'
    )
    self.assertEqual([os.path.basename(p) for p in written], ['build.ninja', 'bazel.json'])
    description = bazel_ci.read_build_directory(out_dir)
    self.assertEqual(description['config'], 'ci_host_debug_unopt')
    self.assertEqual(description['tests'], HOST_DEBUG_UNOPT['tests'])
    self.assertEqual(description['repo_root'], os.path.join(self.tmp.name, 'checkout'))
    self.assertEqual(description['bazelisk'], '/tools/bazelisk')
    with open(os.path.join(out_dir, 'bazel.json'), encoding='utf-8') as written_json:
      self.assertEqual(json.load(written_json), description)

  def test_writing_the_directory_again_removes_the_stamp(self):
    # A persistent build directory (the bots', a developer's): ninja would
    # otherwise find the stamp up to date and run no install.
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    bazel_ci.write_build_directory(self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk')
    stamp = os.path.join(out_dir, 'bazel_install.stamp')
    with open(stamp, 'w', encoding='utf-8'):
      pass
    bazel_ci.write_build_directory(self.engine_src, HOST_DEBUG_UNOPT, out_dir, '/tools/bazelisk')
    self.assertFalse(os.path.exists(stamp))
    self.assertTrue(os.path.exists(os.path.join(out_dir, 'build.ninja')))

  def test_a_gn_directory_has_no_description(self):
    out_dir = os.path.join(self.engine_src, 'out', 'host_debug_unopt')
    os.makedirs(out_dir)
    self.assertIsNone(bazel_ci.read_build_directory(out_dir))


def bazel_at_hand(test):
  """For a test that mocks the step's command: bazelisk has its Bazel already."""
  patcher = unittest.mock.patch.object(bazel_ci, 'ensure_bazel', return_value=True)
  patcher.start()
  test.addCleanup(patcher.stop)


class TestSuitesTest(unittest.TestCase):

  def setUp(self):
    bazel_at_hand(self)

  def test_the_types_suites_in_order_without_repeats(self):
    description = {'file': 'f', 'name': 'n', 'tests': HOST_DEBUG_UNOPT['tests']}
    self.assertEqual(
        bazel_ci.test_suites(description, ['engine', 'dart', 'engine']), [
            '//engine/src/flutter/fml:fml_unittests', '//engine/src/flutter/flow:flow_unittests',
            '//engine/src/flutter/testing/dart:dart'
        ]
    )

  def test_binaries_are_the_steps_test_executables(self):
    tests = {
        **HOST_DEBUG_UNOPT['tests'],
        'binaries': ['//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner']
    }
    description = {'file': 'f', 'name': 'n', 'tests': tests}
    self.assertEqual(
        bazel_ci.test_suites(description, ['binaries']),
        ['//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner']
    )

  def test_a_type_the_build_does_not_run_is_an_error(self):
    description = {'file': 'f', 'name': 'n', 'tests': HOST_DEBUG_UNOPT['tests']}
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.test_suites(description, ['engine', 'java'])
    self.assertIn('runs no java tests under Bazel (its types: dart, engine)', str(raised.exception))

  def test_the_embedder_api_flag_names_the_types_run_with_it(self):
    # The iOS simulator builder's twin: its objc step passes
    # --enable-embedder-api, and the description has the type under that
    # flag alone. With the flag the type is that test; without it the build
    # runs no objc tests, and with it no other type -- the tests without the
    # flag never stand for the tests with it, nor the other way round.
    tests = {
        'suite': '//engine/src/flutter/ci/builders:ios_debug_unopt_sim_arm64_embedder_api_tests',
        'types': {},
        'embedder_api_types': {
            'objc': ['//engine/src/flutter/testing/ios:ios_unit_tests_embedder_api']
        },
        'binaries': ['//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner'],
        'scripts': [],
        'missing': [],
    }
    description = {'file': 'f', 'name': 'n', 'tests': tests}
    self.assertEqual(
        bazel_ci.test_suites(description, ['objc'], embedder_api=True),
        ['//engine/src/flutter/testing/ios:ios_unit_tests_embedder_api']
    )
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.test_suites(description, ['objc'])
    self.assertIn('runs no objc tests under Bazel (its types: none)', str(raised.exception))
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.test_suites(description, ['objc', 'binaries'], embedder_api=True)
    self.assertIn(
        'runs no binaries tests under Bazel with --enable-embedder-api '
        '(its types with --enable-embedder-api: objc)', str(raised.exception)
    )
    # A build whose steps never pass the flag has no type with it.
    plain = {'file': 'f', 'name': 'n', 'tests': HOST_DEBUG_UNOPT['tests']}
    with self.assertRaises(bazel_ci.BazelCiError) as raised:
      bazel_ci.test_suites(plain, ['engine'], embedder_api=True)
    self.assertIn(
        'runs no engine tests under Bazel with --enable-embedder-api '
        '(its types with --enable-embedder-api: none)', str(raised.exception)
    )

  def test_the_wrap_rbe_env_file_carries_the_bots_metadata_server(self):
    # On a bot with LUCI's emulated metadata server: the three names and the
    # switch to GCE credentials; nothing off a bot, nothing without it. (A
    # Linux or a Mac bot: a Windows one wraps no GN build, WindowsHostTest.)
    host_is(self, windows=False)
    environ = {
        'LUCI_CONTEXT': '/b/s/w/ir/tmp/t/luci_context.json',
        'GCE_METADATA_HOST': '127.0.0.1:38553',
        'GCE_METADATA_IP': '127.0.0.1:38553',
        'GCE_METADATA_ROOT': '127.0.0.1:38553',
    }
    with tempfile.TemporaryDirectory() as home:
      with unittest.mock.patch.dict(os.environ, environ):
        path = bazel_ci.write_wrap_rbe_env(home=home, environ=environ)
      self.assertEqual(
          path, os.path.join(home, '.cache', 'flutter_engine_bazel', 'wrap_rbe_env.json')
      )
      with open(path, encoding='utf-8') as env_file:
        self.assertEqual(
            json.load(env_file), {
                'GCE_METADATA_HOST': '127.0.0.1:38553',
                'GCE_METADATA_IP': '127.0.0.1:38553',
                'GCE_METADATA_ROOT': '127.0.0.1:38553',
                'RBE_use_gce_credentials': 'true',
                'RBE_use_application_default_credentials': 'false',
            }
        )
      with unittest.mock.patch.dict(os.environ, environ):
        self.assertIsNone(bazel_ci.write_wrap_rbe_env(home=home, environ={'LUCI_CONTEXT': 'x'}))
      with unittest.mock.patch.dict(os.environ):
        os.environ.pop('LUCI_CONTEXT', None)
        self.assertIsNone(bazel_ci.write_wrap_rbe_env(home=home, environ=environ))

  def test_the_engines_tests_run_on_the_machine(self):
    # TEST_OPTIONS keeps the engine's suites off the RBE workers (a display,
    # a GPU, a device), before whatever the step adds and the suites. A
    # Linux or a Mac host's: a Windows host's are WindowsRunTestsTest's.
    host_is(self, windows=False)
    description = {
        'file': 'f',
        'name': 'n',
        'tests': HOST_DEBUG_UNOPT['tests'],
        'bazelisk': '/tools/bazelisk',
        'startup_options': [],
        'build_options': ['--config=rbe'],
        'config': 'ci_host_debug_unopt',
        'repo_root': '/checkout',
        'environment': {},
    }
    with unittest.mock.patch.object(bazel_ci.subprocess, 'run') as run:
      run.return_value.returncode = 3
      self.assertEqual(
          bazel_ci.run_tests(description, ['engine'], extra_arguments=['--runs_per_test=2']), 3
      )
    command = run.call_args.args[0]
    self.assertEqual(
        command[command.index('--config=ci_host_debug_unopt') + 1:], [
            '--strategy=TestRunner=sandboxed,local', '--runs_per_test=2',
            '//engine/src/flutter/fml:fml_unittests', '//engine/src/flutter/flow:flow_unittests'
        ]
    )
    self.assertEqual(run.call_args.kwargs['cwd'], '/checkout')


def file_uri(path):
  """A file's URI as Bazel writes it: file:///tmp/a%20b, and file:///C:/a%20b on Windows."""
  return pathlib.Path(path).as_uri()


def summary_event(label, status, failed=(), passed=()):
  """A testSummary line of --build_event_json_file (path conversion off)."""
  return json.dumps({
      'id': {'testSummary': {'label': label, 'configuration': {'id': 'c0'}}},
      'testSummary': {
          'overallStatus': status,
          'failed': [{'uri': file_uri(path)} for path in failed],
          'passed': [{'uri': file_uri(path)} for path in passed],
      },
  })


class FailedTestLogsTest(unittest.TestCase):
  """The failed runs' logs: Bazel's account of them, and their copies."""

  def setUp(self):
    self.scratch = tempfile.TemporaryDirectory()
    self.addCleanup(self.scratch.cleanup)
    self.root = self.scratch.name
    self.testlogs = os.path.join(self.root, 'execroot', '_main', 'bazel-out', 'k8-dbg', 'testlogs')
    self.logs_dir = os.path.join(self.root, 'flutter_logs_dir')
    self.events = os.path.join(self.root, 'events.json')
    bazel_at_hand(self)

  def log(self, relative, text='log\n'):
    """A test log as Bazel leaves it: read-only."""
    path = os.path.join(self.testlogs, *relative.split('/'))
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as log:
      log.write(text)
    os.chmod(path, 0o555)
    return path

  def write_events(self, *lines):
    with open(self.events, 'w', encoding='utf-8') as events:
      events.write(''.join(line + '\n' for line in lines))

  def test_the_logs_are_those_of_the_runs_bazel_says_failed(self):
    passed = self.log('engine/a/passes/test.log')
    failed = self.log('engine/a/fails/test.log')
    shard = self.log('engine/a/sharded/shard_2_of_3/test.log')
    attempt = self.log('engine/a/flaky/test_attempts/attempt_1.log')
    retried = self.log('engine/a/flaky/test.log')
    self.write_events(
        json.dumps({'id': {'started': {}}, 'started': {'uuid': 'u'}}),
        json.dumps({'id': {'progress': {'opaqueCount': 1}}, 'progress': {'stderr': 'FAILED'}}),
        summary_event('//engine/a:passes', 'PASSED', passed=[passed]),
        summary_event('//engine/a:fails', 'FAILED', failed=[failed]),
        '{"id": {"testSummary": {"label": "//engine/a:cut", "confi',
        summary_event('//engine/a:sharded', 'FAILED', failed=[shard], passed=[passed]),
        summary_event('//engine/a:flaky', 'FLAKY', failed=[attempt], passed=[retried]),
        json.dumps({
            'id': {'testSummary': {'label': '//engine/a:remote'}},
            'testSummary': {
                'overallStatus': 'FAILED', 'failed': [{'uri': 'bytestream://cas/blobs/1/2'}]
            },
        }),
        json.dumps({'id': {'testSummary': {'label': '//engine/a:unbuilt'}}, 'testSummary': {}}),
        '[]',
        summary_event('//engine/a:fails', 'FAILED', failed=[failed]),
    )
    self.assertEqual(bazel_ci.failed_test_logs(self.events), [failed, shard, attempt])

  def test_a_path_with_a_space_comes_back_from_its_uri(self):
    failed = self.log('engine/a b/fails/test.log')
    self.assertIn('/a%20b/', file_uri(failed))
    self.write_events(summary_event('//engine/a b:fails', 'FAILED', failed=[failed]))
    self.assertEqual(bazel_ci.failed_test_logs(self.events), [failed])

  def test_no_events_file_names_no_log(self):
    self.assertEqual(bazel_ci.failed_test_logs(os.path.join(self.root, 'absent.json')), [])
    self.assertEqual(
        bazel_ci.copy_failed_test_logs(os.path.join(self.root, 'absent.json'), self.logs_dir), 0
    )
    self.assertFalse(os.path.exists(self.logs_dir))

  def test_a_copy_is_named_after_the_logs_place_under_testlogs(self):
    out = '/b/x/execroot/_main/bazel-out/linux_x64_debug-dbg/testlogs/'
    self.assertEqual(
        bazel_ci.test_log_name(out + 'engine/src/flutter/fml/fml_unittests/test.log'),
        'engine_src_flutter_fml_fml_unittests.test.log'
    )
    self.assertEqual(
        bazel_ci.test_log_name(out + 'engine/a/sharded/shard_2_of_3/test.log'),
        'engine_a_sharded_shard_2_of_3.test.log'
    )
    self.assertEqual(
        bazel_ci.test_log_name(out + 'engine/a/flaky/test_attempts/attempt_1.log'),
        'engine_a_flaky_test_attempts_attempt_1.test.log'
    )
    self.assertEqual(
        bazel_ci.test_log_name('/elsewhere/fails/test.log'), 'elsewhere_fails.test.log'
    )

  def test_copies_the_failed_runs_logs_and_no_other(self):
    passed = self.log('engine/a/passes/test.log', 'passes\n')
    failed = self.log('engine/a/fails/test.log', 'fails\n')
    self.write_events(
        summary_event('//engine/a:passes', 'PASSED', passed=[passed]),
        summary_event('//engine/a:fails', 'FAILED', failed=[failed]),
    )
    stderr = io.StringIO()
    with contextlib.redirect_stderr(stderr):
      self.assertEqual(bazel_ci.copy_failed_test_logs(self.events, self.logs_dir), 1)
    self.assertEqual(os.listdir(self.logs_dir), ['engine_a_fails.test.log'])
    with open(os.path.join(self.logs_dir, 'engine_a_fails.test.log'), encoding='utf-8') as copy:
      self.assertEqual(copy.read(), 'fails\n')
    self.assertIn('1 test log(s) copied to ' + self.logs_dir, stderr.getvalue())

  def test_a_later_attempt_writes_over_an_earlier_ones_copy(self):
    # The recipe runs a failed step up to three times into one logs
    # directory. With a cache Bazel's logs are read-only: a copy with their
    # mode is one the next attempt could not write (PermissionError, which
    # failed attempts whose tests had all passed).
    failed = self.log('engine/a/fails/test.log', 'first\n')
    self.write_events(summary_event('//engine/a:fails', 'FAILED', failed=[failed]))
    copy = os.path.join(self.logs_dir, 'engine_a_fails.test.log')
    with contextlib.redirect_stderr(io.StringIO()):
      self.assertEqual(bazel_ci.copy_failed_test_logs(self.events, self.logs_dir), 1)
      self.assertTrue(os.stat(copy).st_mode & stat.S_IWUSR)
      # What an earlier version left behind: a copy no one can write.
      os.chmod(copy, 0o555)
      os.chmod(failed, 0o755)
      with open(failed, 'w', encoding='utf-8') as log:
        log.write('second\n')
      os.chmod(failed, 0o555)
      self.assertEqual(bazel_ci.copy_failed_test_logs(self.events, self.logs_dir), 1)
    with open(copy, encoding='utf-8') as log:
      self.assertEqual(log.read(), 'second\n')
    self.assertTrue(os.stat(copy).st_mode & stat.S_IWUSR)

  def test_a_log_that_cannot_be_copied_is_reported_not_raised(self):
    failed = self.log('engine/a/fails/test.log')
    gone = os.path.join(self.testlogs, 'engine', 'a', 'gone', 'test.log')
    self.write_events(
        summary_event('//engine/a:gone', 'FAILED', failed=[gone]),
        summary_event('//engine/a:fails', 'FAILED', failed=[failed]),
    )
    stderr = io.StringIO()
    with contextlib.redirect_stderr(stderr):
      self.assertEqual(bazel_ci.copy_failed_test_logs(self.events, self.logs_dir), 1)
    self.assertEqual(os.listdir(self.logs_dir), ['engine_a_fails.test.log'])
    self.assertIn(gone + ' not copied', stderr.getvalue())

  def description(self):
    return {
        'file': 'f',
        'name': 'n',
        'tests': HOST_DEBUG_UNOPT['tests'],
        'bazelisk': '/tools/bazelisk',
        'startup_options': [],
        'build_options': [],
        'config': 'ci_host_debug_unopt',
        'repo_root': self.root,
        'environment': {},
    }

  def test_a_run_with_a_logs_directory_copies_from_its_events(self):
    # The log and its address are this machine's own, so the host is the one
    # the test runs on: copy_failed_test_logs reads an address as its host
    # writes it, and on a Windows machine a test that says it is on another
    # host copies nothing. The strategy among the command's words is then
    # this host's; each host's command is held word for word elsewhere
    # (test_the_engines_tests_run_on_the_machine, WindowsRunTestsTest). Off
    # a bot, wherever the test runs: a Windows bot's command has a word more
    # and a second command after it.
    off_a_bot = unittest.mock.patch.object(bazel_ci, 'on_bot', return_value=False)
    off_a_bot.start()
    self.addCleanup(off_a_bot.stop)
    strategy = (
        '--strategy=TestRunner=local'
        if bazel_ci.on_windows() else '--strategy=TestRunner=sandboxed,local'
    )
    failed = self.log('engine/src/flutter/fml/fml_unittests/test.log', 'fails\n')
    seen = {}

    def bazel(command, **_):
      # The test command: writes its events where it was told to.
      option = [word for word in command if word.startswith('--build_event_json_file=')]
      seen['events'] = option[0].split('=', 1)[1]
      seen['command'] = command
      with open(seen['events'], 'w', encoding='utf-8') as events:
        events.write(
            summary_event('//engine/src/flutter/fml:fml_unittests', 'FAILED', failed=[failed]) +
            '\n'
        )
      return unittest.mock.Mock(returncode=3)

    with unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=bazel) as run, \
        contextlib.redirect_stderr(io.StringIO()):
      status = bazel_ci.run_tests(
          self.description(), ['engine'],
          logs_dir=self.logs_dir,
          extra_arguments=['--runs_per_test=2']
      )
    self.assertEqual(status, 3)
    self.assertEqual(run.call_count, 1)
    command = seen['command']
    self.assertEqual(
        command[command.index('--config=ci_host_debug_unopt') + 1:], [
            strategy, '--build_event_json_file=' + seen['events'],
            '--build_event_json_file_path_conversion=false', '--runs_per_test=2',
            '//engine/src/flutter/fml:fml_unittests', '//engine/src/flutter/flow:flow_unittests'
        ]
    )
    self.assertEqual(os.listdir(self.logs_dir), ['engine_src_flutter_fml_fml_unittests.test.log'])
    self.assertFalse(os.path.exists(seen['events']))

  def test_the_exit_status_is_bazels_whatever_becomes_of_the_copy(self):
    stderr = io.StringIO()
    no_copy = unittest.mock.patch.object(
        bazel_ci, 'copy_failed_test_logs', side_effect=RuntimeError('no copy')
    )
    with no_copy, unittest.mock.patch.object(bazel_ci.subprocess, 'run') as run, \
        contextlib.redirect_stderr(stderr):
      run.return_value.returncode = 0
      self.assertEqual(
          bazel_ci.run_tests(self.description(), ['engine'], logs_dir=self.logs_dir), 0
      )
    self.assertIn('RuntimeError: no copy', stderr.getvalue())

  def test_without_a_logs_directory_the_command_asks_for_no_events(self):
    with unittest.mock.patch.object(bazel_ci.subprocess, 'run') as run, \
        contextlib.redirect_stderr(io.StringIO()):
      run.return_value.returncode = 0
      self.assertEqual(bazel_ci.run_tests(self.description(), ['engine']), 0)
    self.assertFalse([word for word in run.call_args.args[0] if 'build_event' in word])


class EnsureBazelTest(unittest.TestCase):
  """bazelisk's download of Bazel, asked for before a step's command."""

  DESCRIPTION = {
      'bazelisk': '/tools/bazelisk',
      'repo_root': '/checkout',
      'environment': {'BAZELISK_HOME': '/task/bazel_ci/bazelisk'},
  }

  def ensure(self, statuses):
    """ensure_bazel when `bazelisk --version` returns `statuses` in turn.

    What it said, the mock of the command, and the pauses it took.
    """
    slept = []
    results = [unittest.mock.Mock(returncode=status) for status in statuses]
    with unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=results) as run, \
        contextlib.redirect_stderr(io.StringIO()):
      got = bazel_ci.ensure_bazel(self.DESCRIPTION, sleep=slept.append)
    return got, run, slept

  def test_one_command_when_bazelisk_has_or_gets_bazel(self):
    got, run, slept = self.ensure([0])
    self.assertTrue(got)
    self.assertEqual(run.call_count, 1)
    self.assertEqual(run.call_args.args[0], ['/tools/bazelisk', '--version'])
    self.assertEqual(run.call_args.kwargs['cwd'], '/checkout')
    self.assertEqual(run.call_args.kwargs['env']['BAZELISK_HOME'], '/task/bazel_ci/bazelisk')
    self.assertEqual(slept, [])

  def test_a_failed_download_is_asked_for_again_after_a_pause(self):
    got, run, slept = self.ensure([1, 0])
    self.assertTrue(got)
    self.assertEqual(run.call_count, 2)
    self.assertEqual(slept, [bazel_ci.BAZEL_DOWNLOAD_PAUSES[0]])

  def test_three_attempts_and_no_more(self):
    got, run, slept = self.ensure([1, 1, 1])
    self.assertFalse(got)
    self.assertEqual(run.call_count, 3)
    self.assertEqual(slept, list(bazel_ci.BAZEL_DOWNLOAD_PAUSES))
    self.assertEqual(len(bazel_ci.BAZEL_DOWNLOAD_PAUSES), 2)

  def test_a_step_without_bazel_fails_and_runs_nothing(self):
    description = {
        'file': 'f',
        'name': 'n',
        'tests': HOST_DEBUG_UNOPT['tests'],
        'bazelisk': '/tools/bazelisk',
        'startup_options': [],
        'build_options': [],
        'config': 'ci_host_debug_unopt',
        'repo_root': '/checkout',
        'environment': {},
    }
    with unittest.mock.patch.object(bazel_ci, 'ensure_bazel', return_value=False), \
        unittest.mock.patch.object(bazel_ci.subprocess, 'run') as run, \
        contextlib.redirect_stderr(io.StringIO()):
      self.assertEqual(bazel_ci.run_tests(description, ['engine']), 1)
    run.assert_not_called()


def run_main(*words):
  """main's status for `bazel_ci.py <words>`, and the mock of test_labels it called or did not."""
  with unittest.mock.patch.object(bazel_ci, 'test_labels', return_value=5) as test_labels, \
      unittest.mock.patch.dict(os.environ, {'FLUTTER_LOGS_DIR': '/logs'}), \
      contextlib.redirect_stderr(io.StringIO()):
    status = bazel_ci.main(['bazel_ci.py', *words])
  return status, test_labels


class LabelsTestCase(unittest.TestCase):
  """What the tests of `bazel_ci.py test` share: a checkout, and test_labels over fake commands."""

  def setUp(self):
    bazel_at_hand(self)
    self.tmp = tempfile.TemporaryDirectory()
    self.repo = os.path.join(self.tmp.name, 'checkout')
    self.engine_src = os.path.join(self.repo, 'engine', 'src')
    os.makedirs(self.engine_src)
    patcher = unittest.mock.patch.object(bazel_ci, 'find_bazelisk', return_value='/tools/bazelisk')
    patcher.start()
    self.addCleanup(patcher.stop)

  def tearDown(self):
    self.tmp.cleanup()

  def context(self, realm):
    """A LUCI_CONTEXT file of the realm; its path."""
    path = os.path.join(self.tmp.name, 'luci_context.json')
    with open(path, 'w', encoding='utf-8') as context:
      json.dump({'realm': {'name': realm}, 'local_auth': {}}, context)
    return path

  def run_test_labels(self, statuses, **arguments):
    """test_labels when its commands return `statuses` in turn: its status and the commands."""
    results = [unittest.mock.Mock(returncode=status, stdout='0123abc\n') for status in statuses]
    with unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=results) as run, \
        contextlib.redirect_stderr(io.StringIO()):
      status = bazel_ci.test_labels(self.engine_src, ['--keep_going', '//a:tests'], **arguments)
    return status, run


class TestLabelsTest(LabelsTestCase):
  """`bazel_ci.py test`: tests of no build directory (the web engine's suites on a bot)."""

  def test_the_realm_is_the_luci_contexts(self):
    self.assertEqual(
        bazel_ci.luci_realm({'LUCI_CONTEXT': self.context('flutter:try')}), 'flutter:try'
    )
    self.assertEqual(
        bazel_ci.luci_realm({'LUCI_CONTEXT': self.context('flutter:prod')}), 'flutter:prod'
    )
    # Off a bot, and with a file that is none or says nothing of a realm.
    self.assertIsNone(bazel_ci.luci_realm({}))
    self.assertIsNone(bazel_ci.luci_realm({'LUCI_CONTEXT': os.path.join(self.tmp.name, 'gone')}))
    path = os.path.join(self.tmp.name, 'other.json')
    for text in ('{"local_auth": {}}', '[]', 'not json'):
      with open(path, 'w', encoding='utf-8') as context:
        context.write(text)
      self.assertIsNone(bazel_ci.luci_realm({'LUCI_CONTEXT': path}), text)

  def test_a_try_run_takes_the_commits_own_engine(self):
    revision = unittest.mock.Mock(stdout='0123abc\n')
    with unittest.mock.patch.object(bazel_ci.subprocess, 'run', return_value=revision) as run:
      self.assertEqual(
          bazel_ci.prebuilt_engine_environment(
              self.repo, {'LUCI_CONTEXT': self.context('flutter:try')}
          ), {'FLUTTER_PREBUILT_ENGINE_VERSION': '0123abc', 'FLUTTER_REALM': 'flutter_archives_v2'}
      )
      self.assertEqual(run.call_args.args[0], ['git', '-C', self.repo, 'rev-parse', 'HEAD'])
      run.reset_mock()
      # Post-submit, a developer, and a task that was told its engine: the
      # tool's own choice, and git is not asked.
      prod = {'LUCI_CONTEXT': self.context('flutter:prod')}
      self.assertEqual(bazel_ci.prebuilt_engine_environment(self.repo, prod), {})
      self.assertEqual(bazel_ci.prebuilt_engine_environment(self.repo, {}), {})
      told = {
          'LUCI_CONTEXT': self.context('flutter:try'), 'FLUTTER_PREBUILT_ENGINE_VERSION': 'fedcba9'
      }
      self.assertEqual(bazel_ci.prebuilt_engine_environment(self.repo, told), {})
      run.assert_not_called()

  def test_the_command_is_bazels_under_the_ci_options(self):
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      status, run = self.run_test_labels([4])
    self.assertEqual(status, 4)
    self.assertEqual(run.call_count, 1)
    home = os.path.join(self.repo, '.bazel_ci')
    self.assertEqual(
        run.call_args.args[0], [
            '/tools/bazelisk', '--output_user_root=' + os.path.join(home, 'output'), 'test',
            '--config=ci', '--disk_cache=' + os.path.join(home, 'disk_cache'),
            '--experimental_disk_cache_gc_max_size=' + bazel_ci.DISK_CACHE_GC_MAX_SIZE,
            '--keep_going', '//a:tests'
        ]
    )
    self.assertEqual(run.call_args.kwargs['cwd'], self.repo)
    self.assertEqual(run.call_args.kwargs['env']['BAZELISK_HOME'], os.path.join(home, 'bazelisk'))

  def test_a_bots_commands_get_a_tmpdir_beside_the_output_root(self):
    # A Linux or a Mac bot's: Bazel on Windows hands its actions no TMPDIR.
    host_is(self, windows=False)
    task = os.path.join(self.tmp.name, 'task')
    os.makedirs(task)
    environ = {'LUCI_CONTEXT': self.context('flutter:try'), 'TMPDIR': task}
    with unittest.mock.patch.dict(os.environ, environ):
      os.environ.pop('BAZEL_CI_HOME', None)
      status, run = self.run_test_labels([0])
      # The script's own TMPDIR is the task's still.
      self.assertEqual(os.environ['TMPDIR'], task)
    self.assertEqual(status, 0)
    command, environment = run.call_args.args[0], run.call_args.kwargs['env']
    actions_tmp = os.path.join(task, 'bazel_ci', 'tmp')
    self.assertEqual(environment['TMPDIR'], actions_tmp)
    # Made before Bazel runs; the output root is its sibling, not inside it.
    self.assertTrue(os.path.isdir(actions_tmp))
    self.assertIn('--output_user_root=' + os.path.join(task, 'bazel_ci', 'output'), command)

  def test_off_a_bot_the_temporary_directory_is_left_alone(self):
    with unittest.mock.patch.dict(os.environ, {'TMPDIR': self.tmp.name}):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      status, run = self.run_test_labels([0])
      self.assertNotIn('TMPDIR', bazel_ci.bazel_environment(self.engine_src))
    self.assertEqual(status, 0)
    self.assertEqual(run.call_args.kwargs['env']['TMPDIR'], self.tmp.name)

  def test_rbe_and_the_prebuilt_engine_are_asked_for_by_name(self):
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      status, run = self.run_test_labels([0, 0], rbe=True, prebuilt_engine=['web'])
      rbe = bazel_ci.rbe_options(True)
    self.assertEqual(status, 0)
    # The precache first, in the checkout, with nothing added off a bot.
    precache, test = run.call_args_list
    self.assertEqual(
        precache.args[0], [os.path.join(self.repo, 'bin', 'flutter'), 'precache', '--web']
    )
    self.assertEqual(precache.kwargs['cwd'], self.repo)
    self.assertNotIn('FLUTTER_REALM', precache.kwargs['env'])
    command = test.args[0]
    self.assertEqual(command[command.index('--config=ci') + 1:][:len(rbe)], rbe)
    self.assertEqual(command[-3:], ['--config=prebuilt_engine', '--keep_going', '//a:tests'])

  def test_a_try_runs_precache_is_given_the_commits_engine(self):
    # A Linux or a Mac bot's commands: a Windows bot's test command is
    # followed by one more, its server's shutdown (WindowsHostTest).
    host_is(self, windows=False)
    environ = {'LUCI_CONTEXT': self.context('flutter:try'), 'TMPDIR': self.tmp.name}
    with unittest.mock.patch.dict(os.environ, environ):
      os.environ.pop('FLUTTER_PREBUILT_ENGINE_VERSION', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      # git's answer, the precache, the tests.
      status, run = self.run_test_labels([0, 0, 0], prebuilt_engine=['web'])
    self.assertEqual(status, 0)
    _, precache, test = run.call_args_list
    self.assertEqual(precache.kwargs['env']['FLUTTER_PREBUILT_ENGINE_VERSION'], '0123abc')
    self.assertEqual(precache.kwargs['env']['FLUTTER_REALM'], 'flutter_archives_v2')
    # The tests' own environment is not given them: the cache is laid.
    self.assertNotIn('FLUTTER_REALM', test.kwargs['env'])

  def test_a_precache_that_fails_is_the_status_and_no_test_runs(self):
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      status, run = self.run_test_labels([7], prebuilt_engine=[])
    self.assertEqual(status, 7)
    self.assertEqual(run.call_count, 1)
    # No artifact set named: the ones the tool always lays.
    self.assertEqual(run.call_args.args[0][1:], ['precache'])

  def test_the_failed_runs_logs_go_to_the_logs_directory(self):
    logs = os.path.join(self.tmp.name, 'logs')
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      status, run = self.run_test_labels([3], logs_dir=logs)
    self.assertEqual(status, 3)
    command = run.call_args.args[0]
    events = [word for word in command if word.startswith('--build_event_json_file=')]
    self.assertEqual(len(events), 1)
    self.assertEqual(command[-2:], ['--keep_going', '//a:tests'])
    self.assertFalse(os.path.exists(events[0].split('=', 1)[1]))

  def test_main_takes_its_options_and_hands_bazel_the_rest(self):
    status, test_labels = run_main(
        'test', '--rbe', '--prebuilt-engine=web,linux', '--test_output=all', '--rbe', '//a:tests'
    )
    self.assertEqual(status, 5)
    self.assertEqual(test_labels.call_args.args[1], ['--test_output=all', '--rbe', '//a:tests'])
    asked = {'rbe': True, 'prebuilt_engine': ['web', 'linux'], 'logs_dir': '/logs'}
    self.assertEqual(test_labels.call_args.kwargs, {**asked, 'screenshots': False})
    self.assertTrue(
        os.path.isfile(
            os.path.join(test_labels.call_args.args[0], 'flutter', 'build', 'bazel', 'bazel_ci.py')
        )
    )
    # Two dashes end main's options: what follows is Bazel's, `--rbe` too.
    status, test_labels = run_main('test', '--', '--rbe', '//a:tests')
    self.assertEqual(test_labels.call_args.args[1], ['--rbe', '//a:tests'])
    self.assertFalse(test_labels.call_args.kwargs['rbe'])
    # The tree's engine unless the prebuilt one is asked for; asked for
    # without a set, it is precached with none named.
    self.assertIsNone(test_labels.call_args.kwargs['prebuilt_engine'])
    status, test_labels = run_main('test', '--prebuilt-engine', '//a:tests')
    self.assertEqual(test_labels.call_args.kwargs['prebuilt_engine'], [])
    # The screenshots are recorded and sent when asked for.
    self.assertFalse(test_labels.call_args.kwargs['screenshots'])
    status, test_labels = run_main('test', '--rbe', '--screenshots', '//a:tests')
    self.assertTrue(test_labels.call_args.kwargs['screenshots'])
    self.assertEqual(test_labels.call_args.args[1], ['//a:tests'])

  def test_main_refuses_a_test_without_labels(self):
    options = ('--rbe', '--prebuilt-engine=web', '--screenshots')
    for words in [['test'], ['build']] + [['test', option] for option in options]:
      status, test_labels = run_main(*words)
      self.assertEqual(status, 2, words)
      test_labels.assert_not_called()

  def test_main_says_what_is_missing(self):
    stderr = io.StringIO()
    with unittest.mock.patch.object(
        bazel_ci, 'test_labels',
        side_effect=bazel_ci.BazelCiError('no bazelisk')), contextlib.redirect_stderr(stderr):
      self.assertEqual(bazel_ci.main(['bazel_ci.py', 'test', '//a:tests']), 1)
    self.assertIn('no bazelisk', stderr.getvalue())


class ScreenshotsTest(LabelsTestCase):
  """`bazel_ci.py test --screenshots`: the tests record their screenshots, sent afterwards."""

  def run_with_screenshots(self, statuses):
    """run_test_labels with screenshots, off a bot: its status and the commands' words."""
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      status, run = self.run_test_labels(statuses, screenshots=True)
    return status, [call.args[0] for call in run.call_args_list]

  def test_screenshots_are_recorded_and_sent_after_the_tests(self):
    # The tests, where their outputs are, the sending.
    status, (test, info, send) = self.run_with_screenshots([0, 0, 0])
    self.assertEqual(status, 0)
    self.assertEqual(
        test[-3:], ['--//build_defs/web:record_screenshots', '--keep_going', '//a:tests']
    )
    # Both commands after the tests run under the tests' own options.
    options = test[test.index('test') + 1:-2]
    before = test[:test.index('test')]
    self.assertEqual(info, before + ['info'] + options + ['bazel-testlogs'])
    self.assertEqual(
        send, before + ['run'] + options +
        ['//engine/src/flutter/lib/web_ui:send_screenshots', '--', '--testlogs=0123abc']
    )

  def test_failed_tests_send_their_screenshots_and_still_fail(self):
    status, commands = self.run_with_screenshots([3, 0, 0])
    self.assertEqual(status, 3)
    self.assertEqual([command[2] for command in commands], ['test', 'info', 'run'])

  def test_a_sending_that_fails_fails_tests_that_passed(self):
    status, commands = self.run_with_screenshots([0, 0, 6])
    self.assertEqual(status, 6)
    self.assertEqual(len(commands), 3)
    # The tests' own failure stays the status.
    status, _ = self.run_with_screenshots([3, 0, 6])
    self.assertEqual(status, 3)

  def test_no_screenshot_is_sent_when_the_tests_did_not_run(self):
    # A build that failed: nothing was recorded.
    status, commands = self.run_with_screenshots([1])
    self.assertEqual(status, 1)
    self.assertEqual(len(commands), 1)

  def test_no_screenshot_is_sent_without_the_outputs_directory(self):
    status, commands = self.run_with_screenshots([0, 37])
    self.assertEqual(status, 37)
    self.assertEqual([command[2] for command in commands], ['test', 'info'])

  def test_without_the_option_nothing_is_recorded_or_sent(self):
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      status, run = self.run_test_labels([0])
    self.assertEqual(status, 0)
    self.assertEqual(run.call_count, 1)
    self.assertNotIn('--//build_defs/web:record_screenshots', run.call_args.args[0])


class WindowsHostCase(unittest.TestCase):
  """What the tests of a Windows host share: the module takes the host's word from on_windows.

  The paths are this host's own (its separators, its PATH's), as the module
  makes them: on Windows they are the ones a bot has.
  """

  def setUp(self):
    host_is(self, windows=True)
    bazel_at_hand(self)
    self.tmp = tempfile.TemporaryDirectory()
    self.addCleanup(self.tmp.cleanup)
    self.engine_src = os.path.join(self.tmp.name, 'checkout', 'engine', 'src')
    os.makedirs(self.engine_src)
    self.toolchain = os.path.join(
        self.engine_src, 'flutter', 'third_party', 'depot_tools', 'win_toolchain'
    )
    self.windows = os.path.join(self.tmp.name, 'Windows')

  def touch(self, *parts):
    """An empty file under the temporary directory; its path."""
    path = os.path.join(self.tmp.name, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8'):
      pass
    return path

  def runtime(self, name='sys64', dlls=bazel_ci.VC_RUNTIME_DLLS):
    """A runtime directory of the checkout's Visual Studio package with `dlls`; its path."""
    directory = os.path.join(self.toolchain, 'vs_files', '27370823e7', name)
    os.makedirs(directory)
    for dll in dlls:
      self.touch(directory, dll)
    return directory

  def record(self, data):
    """depot_tools' record of the package: data.json beside it."""
    os.makedirs(self.toolchain, exist_ok=True)
    with open(os.path.join(self.toolchain, 'data.json'), 'w', encoding='utf-8') as record:
      record.write(data if isinstance(data, str) else json.dumps(data))

  def environ(self, *path, **more):
    """A Windows environment whose PATH has the directories `path`."""
    return {'PATH': os.pathsep.join(path), 'SYSTEMROOT': self.windows, **more}

  def system_directories(self):
    return [
        self.windows,
        os.path.join(self.windows, 'System32'),
        os.path.join(self.windows, 'System32', 'WindowsPowerShell', 'v1.0'),
    ]


class WindowsHostTest(WindowsHostCase):
  """What a Windows host does, on any host."""

  def test_bazelisk_with_or_without_its_extension(self):
    directory = os.path.join(self.engine_src, 'flutter', 'third_party', 'bazelisk')
    with unittest.mock.patch.object(bazel_ci.shutil, 'which', return_value=None):
      with self.assertRaises(bazel_ci.BazelCiError) as raised:
        bazel_ci.find_bazelisk(self.engine_src)
      self.assertIn(os.path.join(directory, 'bazelisk') + ')', str(raised.exception))
      # DEPS' package has `bazelisk` on Windows too.
      plain = self.touch(directory, 'bazelisk')
      self.assertEqual(bazel_ci.find_bazelisk(self.engine_src), plain)
      with_extension = self.touch(directory, 'bazelisk.exe')
      self.assertEqual(bazel_ci.find_bazelisk(self.engine_src), with_extension)
      # No other host looks for the extension.
      os.remove(plain)
      with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
        with self.assertRaises(bazel_ci.BazelCiError):
          bazel_ci.find_bazelisk(self.engine_src)

  def test_the_runtime_directory_is_the_one_depot_tools_records(self):
    # No record: a checkout that builds with an installed Visual Studio.
    self.assertIsNone(bazel_ci.vc_runtime_directory(self.engine_src))
    incomplete = self.runtime('sys64', dlls=bazel_ci.VC_RUNTIME_DLLS[:2])
    complete = self.runtime('sysarm64')
    self.record({'path': os.path.dirname(complete), 'runtime_dirs': [incomplete, complete]})
    # The first that has every DLL.
    self.assertEqual(bazel_ci.vc_runtime_directory(self.engine_src), complete)
    self.touch(incomplete, bazel_ci.VC_RUNTIME_DLLS[2])
    self.assertEqual(bazel_ci.vc_runtime_directory(self.engine_src), incomplete)
    # A record that names none, or is none.
    for data in ({'path': 'x'}, {'runtime_dirs': 'sys64'}, {'runtime_dirs': [7, None]}, [],
                 'not json'):
      self.record(data)
      self.assertIsNone(bazel_ci.vc_runtime_directory(self.engine_src), data)

  def test_the_shell_is_bazel_shs_or_the_first_bash_on_path(self):
    empty = os.path.join(self.tmp.name, 'empty')
    os.makedirs(empty)
    git = self.touch('git', 'bin', 'bash.exe')
    msys = self.touch('msys64', 'usr', 'bin', 'bash.exe')
    wsl = self.touch('Windows', 'System32', 'bash.exe')
    directory = os.path.dirname
    self.assertEqual(
        bazel_ci.windows_shell(self.environ(empty, directory(git), directory(msys))), git
    )
    # A quoted directory, as PATH may have one; an empty entry.
    self.assertEqual(
        bazel_ci.windows_shell(self.environ('', '"' + directory(msys) + '"', directory(git))), msys
    )
    # The system directory's bash is the Windows Subsystem for Linux's.
    self.assertEqual(bazel_ci.windows_shell(self.environ(directory(wsl), directory(git))), git)
    self.assertIsNone(bazel_ci.windows_shell(self.environ(directory(wsl), empty)))
    self.assertIsNone(bazel_ci.windows_shell({}))
    # BAZEL_SH has the say, as it has with Bazel.
    named = self.environ(directory(git), BAZEL_SH='C:/tools/msys64/usr/bin/bash.exe')
    self.assertEqual(bazel_ci.windows_shell(named), 'C:/tools/msys64/usr/bin/bash.exe')

  def test_the_actions_path_is_the_runtime_then_bazels_own(self):
    root = os.path.join(self.tmp.name, 'tools')
    environ = self.environ()

    def path(*shell):
      return bazel_ci.windows_action_path(os.path.join(root, *shell), 'RUNTIME',
                                          environ).split(os.pathsep)

    # A shell in `bin`: its directory, then `usr\bin` beside it (a bot's git).
    self.assertEqual(
        path('git', 'bin', 'bash.exe'), [
            'RUNTIME',
            os.path.join(root, 'git', 'bin'),
            os.path.join(root, 'git', 'usr', 'bin'), *self.system_directories()
        ]
    )
    # A shell in `usr\bin`: then the root's `bin` (an MSYS2 installation).
    self.assertEqual(
        path('msys64', 'usr', 'bin', 'bash.exe'), [
            'RUNTIME',
            os.path.join(root, 'msys64', 'usr', 'bin'),
            os.path.join(root, 'msys64', 'bin'), *self.system_directories()
        ]
    )
    # Windows tells no `Bin` from `bin`.
    self.assertEqual(
        path('Git', 'Bin', 'bash.exe')[1:3],
        [os.path.join(root, 'Git', 'Bin'),
         os.path.join(root, 'Git', 'usr', 'bin')]
    )
    # A shell anywhere else: its directory alone.
    self.assertEqual(
        path('portable', 'bash.exe'),
        ['RUNTIME', os.path.join(root, 'portable'), *self.system_directories()]
    )
    # Without SYSTEMROOT Bazel takes C:\Windows.
    system = os.pathsep.join([
        'C:\\Windows',
        os.path.join('C:\\Windows', 'System32'),
        os.path.join('C:\\Windows', 'System32', 'WindowsPowerShell', 'v1.0'),
    ])
    self.assertEqual(
        bazel_ci.windows_action_path(os.path.join(root, 'portable', 'bash.exe'), 'RUNTIME', {}),
        os.pathsep.join(['RUNTIME', os.path.join(root, 'portable'), system])
    )

  def test_it_names_its_runtime_its_shell_and_the_actions_path(self):
    runtime = self.runtime()
    self.record({'path': os.path.dirname(runtime), 'runtime_dirs': [runtime]})
    shell = self.touch('git', 'bin', 'bash.exe')
    actions = os.pathsep.join([
        runtime,
        os.path.dirname(shell),
        os.path.join(self.tmp.name, 'git', 'usr', 'bin'), *self.system_directories()
    ])
    options = ['--action_env=PATH=' + actions, '--host_action_env=PATH=' + actions]
    environ = self.environ(os.path.dirname(shell), LUCI_CONTEXT='luci_context.json')
    with unittest.mock.patch.dict(os.environ, environ):
      os.environ.pop('BAZEL_SH', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      os.environ.pop('GCE_METADATA_HOST', None)
      os.environ['TMPDIR'] = self.tmp.name
      self.assertEqual(
          bazel_ci.windows_settings(self.engine_src),
          {'path': [runtime], 'environment': {'BAZEL_SH': shell}, 'options': options}
      )
      # A bot's commands: the shell named, and no TMPDIR of their own (Bazel
      # on Windows hands its actions TMP).
      home = os.path.join(self.tmp.name, 'bazel_ci')
      self.assertEqual(
          bazel_ci.bazel_environment(self.engine_src),
          {'BAZELISK_HOME': os.path.join(home, 'bazelisk'), 'BAZEL_SH': shell}
      )
      self.assertEqual(bazel_ci.build_options(self.engine_src)[-2:], options)
      self.assertEqual(bazel_ci.bazel_path(self.engine_src), [runtime])
      # The command of `bazel_ci.py test`: the options before the labels, the
      # runtime before whatever PATH the command is started with.
      with unittest.mock.patch.object(bazel_ci, 'find_bazelisk', return_value='bazelisk'), \
          unittest.mock.patch.object(bazel_ci.subprocess, 'run') as run, \
          contextlib.redirect_stderr(io.StringIO()):
        run.return_value.returncode = 0
        os.environ['PATH'] = 'later' + os.pathsep + os.path.dirname(shell)
        self.assertEqual(bazel_ci.test_labels(self.engine_src, ['//a:tests']), 0)
      # The first of a bot's two commands; its server's shutdown follows.
      test = run.call_args_list[0]
      command, environment = test.args[0], test.kwargs['env']
      self.assertEqual(command[-3:], options + ['//a:tests'])
      self.assertEqual(
          environment['PATH'], os.pathsep.join([runtime, 'later',
                                                os.path.dirname(shell)])
      )
      self.assertEqual(environment['BAZEL_SH'], shell)
      self.assertEqual(environment['TMPDIR'], self.tmp.name)
      # Without a shell on PATH: the runtime for Bazel's own program, and the
      # actions' PATH left to Bazel.
      os.environ['PATH'] = self.tmp.name
      self.assertEqual(
          bazel_ci.windows_settings(self.engine_src),
          {'path': [runtime], 'environment': {}, 'options': []}
      )
      # Any other host adds none of it.
      with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
        self.assertEqual(bazel_ci.bazel_path(self.engine_src), [])
        self.assertFalse([
            option for option in bazel_ci.build_options(self.engine_src) if 'action_env' in option
        ])
        self.assertNotIn('BAZEL_SH', bazel_ci.bazel_environment(self.engine_src))

  def test_a_checkout_without_the_package_runs_bazel_as_it_is(self):
    shell = self.touch('git', 'bin', 'bash.exe')
    with unittest.mock.patch.dict(os.environ, self.environ(os.path.dirname(shell))):
      os.environ.pop('LUCI_CONTEXT', None)
      os.environ.pop('BAZEL_CI_HOME', None)
      self.assertEqual(
          bazel_ci.windows_settings(self.engine_src),
          {'path': [], 'environment': {}, 'options': []}
      )
      home = os.path.join(self.tmp.name, 'checkout', '.bazel_ci')
      self.assertEqual(
          bazel_ci.bazel_environment(self.engine_src),
          {'BAZELISK_HOME': os.path.join(home, 'bazelisk')}
      )
      with unittest.mock.patch.object(bazel_ci, 'find_bazelisk', return_value='bazelisk'):
        description = bazel_ci.labels_description(self.engine_src)
      self.assertNotIn('path', description)
      self.assertEqual(bazel_ci.command_environment(description)['PATH'], os.path.dirname(shell))

  def test_a_windows_bots_wrap_file_is_at_the_output_user_root(self):
    # An action's environment names no home directory there for gn_build.py
    # to look in: the file for the wrapped builds goes where the Bazel
    # command's startup options put the output user root, and nothing goes
    # into the home directory. The host's RBE options have the flag that
    # makes a wrapped build read it.
    self.assertIn(bazel_ci.WRAP_RBE_FLAG, bazel_ci.rbe_config())
    environ = {'LUCI_CONTEXT': 'luci_context.json', 'GCE_METADATA_HOST': '127.0.0.1:38553'}
    home = os.path.join(self.tmp.name, 'home')
    root = os.path.join(self.tmp.name, 'bazel_ci', 'output')
    startup = ['--output_user_root=' + root, '--max_idle_secs=300']
    with unittest.mock.patch.dict(os.environ, environ):
      # No startup options, no telling where.
      self.assertIsNone(bazel_ci.write_wrap_rbe_env(home=home, environ=environ))
      path = bazel_ci.write_wrap_rbe_env(home=home, environ=environ, startup=startup)
      self.assertEqual(path, os.path.join(root, bazel_ci.WRAP_RBE_ENV_NAME))
      with open(path, encoding='utf-8') as written:
        values = json.load(written)
      self.assertEqual(values['GCE_METADATA_HOST'], '127.0.0.1:38553')
      self.assertEqual(values['RBE_use_gce_credentials'], 'true')
      self.assertFalse(os.path.exists(home))
      # Without the metadata server's address there is nothing to write.
      self.assertIsNone(
          bazel_ci.write_wrap_rbe_env(home=home, environ={'LUCI_CONTEXT': 'x'}, startup=startup)
      )
      with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
        self.assertEqual(
            bazel_ci.write_wrap_rbe_env(home=home, environ=environ, startup=startup),
            os.path.join(home, bazel_ci.WRAP_RBE_ENV_FILE)
        )

  def test_rbe_on_a_windows_host_is_its_compiles_on_the_workers(self):
    # build:rbe_win -- the config's platform is the checkout's to name
    # (@rbe_windows), and this module reads none of it -- and the flag that
    # takes a wrapped GN build's compiles to the same workers.
    windows = ['--config=rbe_win', bazel_ci.WRAP_RBE_FLAG]
    self.assertEqual(bazel_ci.rbe_config(), windows)
    self.assertEqual(bazel_ci.rbe_options(True), windows)
    for say in (False, None):
      self.assertEqual(bazel_ci.rbe_options(say), [])
    shell = self.touch('git', 'bin', 'bash.exe')
    developer = self.environ(os.path.dirname(shell))
    ran = unittest.mock.Mock(returncode=0)
    with unittest.mock.patch.dict(os.environ, developer, clear=True), \
        unittest.mock.patch.object(bazel_ci, 'find_bazelisk', return_value='bazelisk'), \
        unittest.mock.patch.object(bazel_ci.subprocess, 'run', return_value=ran) as run, \
        contextlib.redirect_stderr(io.StringIO()):
      labels = ['-c', 'dbg', '//a:tests']
      self.assertEqual(bazel_ci.test_labels(self.engine_src, labels, rbe=True), 0)
      asked = run.call_args.args[0]
      self.assertEqual(bazel_ci.test_labels(self.engine_src, labels), 0)
      unasked = run.call_args.args[0]
    # `test --rbe`: the two follow --config=ci, ahead of the caches and of
    # what the step names; without --rbe the command has neither.
    after = asked.index('--config=ci') + 1
    self.assertEqual(asked[after:after + 2], windows)
    self.assertEqual(asked[-3:], labels)
    self.assertEqual([word for word in asked if word not in unasked], windows)
    # Any other host's options are its own.
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      self.assertNotIn('--config=rbe_win', bazel_ci.rbe_config())

  def test_a_windows_bots_test_command_ends_with_a_shutdown(self):
    # A bot's Bazel state is in the task's directory, which Windows cannot
    # remove under a server that idles there with its files open.
    shell = self.touch('git', 'bin', 'bash.exe')
    bot = self.environ(
        os.path.dirname(shell), LUCI_CONTEXT='luci_context.json', TMPDIR=self.tmp.name
    )

    def commands_of(status, environ, shutdown=None):
      results = [
          unittest.mock.Mock(returncode=status), shutdown or unittest.mock.Mock(returncode=0)
      ]
      with unittest.mock.patch.dict(os.environ, environ, clear=True), \
          unittest.mock.patch.object(bazel_ci, 'find_bazelisk', return_value='bazelisk'), \
          unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=results) as run, \
          contextlib.redirect_stderr(io.StringIO()):
        self.assertEqual(bazel_ci.test_labels(self.engine_src, ['//a:tests']), status)
      return run.call_args_list

    home = os.path.join(self.tmp.name, 'bazel_ci')
    started = [
        'bazelisk', '--output_user_root=' + os.path.join(home, 'output'), '--max_idle_secs=300'
    ]
    # Whatever the tests' status: the shutdown follows, with the command's
    # startup options, directory and environment, and a time limit.
    for status in (0, 3):
      test, shutdown = commands_of(status, bot)
      self.assertEqual(test.args[0][:4], started + ['test'])
      self.assertEqual(shutdown.args[0], started + ['shutdown'])
      self.assertEqual(shutdown.kwargs['cwd'], test.kwargs['cwd'])
      self.assertEqual(shutdown.kwargs['env'], test.kwargs['env'])
      self.assertEqual(shutdown.kwargs['timeout'], bazel_ci.SERVER_SHUTDOWN_LIMIT_SECS)
    # A shutdown that cannot be started, or does not end, decides nothing.
    for failure in (OSError('no bazelisk'), subprocess.TimeoutExpired('bazelisk', 1)):
      self.assertEqual(len(commands_of(3, bot, shutdown=failure)), 2)
    # A developer's Windows machine keeps its server, under the checkout.
    developer = self.environ(os.path.dirname(shell))
    self.assertEqual(len(commands_of(0, developer)), 1)
    # And a Linux or a Mac bot: its directory goes from under the server.
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      self.assertEqual(len(commands_of(0, bot)), 1)

  def test_a_windows_hosts_builds_are_the_tables_windows_ones(self):
    self.assertEqual(bazel_ci.host_os(), 'windows')
    table = bazel_ci.builds_table(self.engine_src)
    os.makedirs(os.path.dirname(table))
    with open(table, 'w', encoding='utf-8') as table_file:
      json.dump({'builds': {'linux': [HOST_DEBUG], 'mac': [], 'windows': [WINDOWS_HOST_DEBUG]}},
                table_file)
    self.assertEqual(bazel_ci.load_builds(self.engine_src), [WINDOWS_HOST_DEBUG])
    # The recipe's flags for the build: the file's own, with its own after.
    build = bazel_ci.match_build(
        bazel_ci.load_builds(self.engine_src), [
            '--target-dir', 'ci/host_debug', '--runtime-mode', 'debug', '--no-lto', '--no-rbe',
            '--bazel', '--bazel-rbe', '--gn-args=engine_version="0123"'
        ]
    )
    self.assertEqual(build['install'], '//engine/src/flutter/ci/builders:windows_host_debug')
    self.assertEqual(build['options'], [])
    # Any other host takes its own table, by Python's name for it. The name
    # is given here as well as the answer to "is this Windows": a Windows
    # machine's own is win32 whatever the test says of on_windows, and that
    # is none of the hosts -- which is the last case's.
    for platform, host in (('linux', 'linux'), ('darwin', 'mac')):
      with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False), \
          unittest.mock.patch.object(bazel_ci.sys, 'platform', platform):
        self.assertEqual(bazel_ci.host_os(), host)
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False), \
        unittest.mock.patch.object(bazel_ci.sys, 'platform', 'freebsd14'):
      with self.assertRaises(bazel_ci.BazelCiError) as raised:
        bazel_ci.host_os()
    self.assertIn('this is freebsd14', str(raised.exception))

  def test_a_windows_bots_install_ends_with_a_shutdown(self):
    # As its test command does: the task's directory, with Bazel's state in
    # it, cannot be removed under a server that idles there.
    shell = self.touch('git', 'bin', 'bash.exe')
    bot = self.environ(
        os.path.dirname(shell), LUCI_CONTEXT='luci_context.json', TMPDIR=self.tmp.name
    )
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug')
    stamp = os.path.join(out_dir, 'bazel_install.stamp')
    build = {**WINDOWS_HOST_DEBUG, 'options': []}

    def commands_of(status, environ):
      results = [unittest.mock.Mock(returncode=status), unittest.mock.Mock(returncode=0)]
      with unittest.mock.patch.dict(os.environ, environ, clear=True), \
          unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=results) as run, \
          contextlib.redirect_stdout(io.StringIO()):
        bazel_ci.write_build_directory(self.engine_src, build, out_dir, 'bazelisk')
        self.assertEqual(bazel_ci.run_install(out_dir), status)
      return run.call_args_list

    for status in (0, 1):
      install, shutdown = commands_of(status, bot)
      self.assertIn('--config=windows_host_debug', install.args[0])
      # No convenience links: junctions there, into what goes with the task.
      self.assertEqual(
          install.args[0][-4:], [
              '--experimental_convenience_symlinks=ignore',
              '//engine/src/flutter/ci/builders:windows_host_debug', '--', out_dir
          ]
      )
      self.assertEqual(shutdown.args[0][0], 'bazelisk')
      self.assertEqual(shutdown.args[0][-1], 'shutdown')
      self.assertEqual(shutdown.kwargs['cwd'], install.kwargs['cwd'])
      self.assertEqual(shutdown.kwargs['env'], install.kwargs['env'])
      # The stamp ninja waits for is the install's success alone.
      self.assertEqual(os.path.exists(stamp), status == 0)
    # A developer's Windows machine keeps its server; so does any other bot.
    # Both keep the links, which a developer reads the build through.
    developer = self.environ(os.path.dirname(shell))
    own = commands_of(0, developer)
    self.assertEqual(len(own), 1)
    self.assertNotIn(bazel_ci.NO_LINKS_OPTION, own[0].args[0])
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      other = commands_of(0, bot)
    self.assertEqual(len(other), 1)
    self.assertNotIn(bazel_ci.NO_LINKS_OPTION, other[0].args[0])

  def test_a_command_line_is_quoted_for_windows(self):
    words = ['C:\\a b\\python3.exe', 'C:\\x\\bazel_ci.py', 'install', 'C:\\out\\ci\\host_debug']
    self.assertEqual(
        bazel_ci.command_line(words),
        '"C:\\a b\\python3.exe" C:\\x\\bazel_ci.py install C:\\out\\ci\\host_debug'
    )
    self.assertEqual(bazel_ci.command_line(words), subprocess.list2cmdline(words))
    # ninja starts the edge's command without a shell there.
    text = bazel_ci.ninja_file(self.engine_src, HOST_DEBUG_UNOPT, words[-1], 'bazelisk')
    self.assertIn(' install C:\\out\\ci\\host_debug\n', text)
    self.assertNotIn("'C:", text)
    # For a POSIX shell on any other host.
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      self.assertEqual(bazel_ci.command_line(['/a b/python3', 'x=1']), "'/a b/python3' x=1")

  def test_a_windows_file_uri_names_a_windows_path(self):
    # Bazel's URI of C:\b\out\a b\test.log.
    uri = 'file:///C:/b/out/a%20b/test.log'
    self.assertEqual(bazel_ci.local_file(uri), 'C:\\b\\out\\a b\\test.log')
    self.assertIsNone(bazel_ci.local_file('bytestream://cas/blobs/1/2'))
    self.assertIsNone(bazel_ci.local_file(''))
    events = self.touch('events.json')
    with open(events, 'w', encoding='utf-8') as lines:
      lines.write(
          json.dumps({
              'id': {'testSummary': {'label': '//a:fails'}},
              'testSummary': {'overallStatus': 'FAILED', 'failed': [{'uri': uri}]},
          }) + '\n'
      )
    self.assertEqual(bazel_ci.failed_test_logs(events), ['C:\\b\\out\\a b\\test.log'])
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      self.assertEqual(bazel_ci.local_file('file:///b/out/a%20b/test.log'), '/b/out/a b/test.log')

  def test_a_read_only_copy_is_made_writable_before_it_is_removed(self):
    # Windows removes no read-only file.
    log = self.touch('test.log')
    copy = self.touch('logs', 'a.test.log')
    with unittest.mock.patch.object(bazel_ci.os, 'chmod') as chmod:
      self.assertTrue(bazel_ci.copy_test_log(log, copy))
      chmod.assert_called_once_with(copy, stat.S_IWRITE)
      chmod.reset_mock()
      with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
        self.assertTrue(bazel_ci.copy_test_log(log, copy))
      chmod.assert_not_called()


class WindowsRunTestsTest(WindowsHostCase):
  """run_tests.py's tests for a Windows host's build directory: no sandbox; on a bot no links."""

  def test_the_command_is_a_windows_hosts(self):
    shell = self.touch('git', 'bin', 'bash.exe')
    bot = self.environ(
        os.path.dirname(shell), LUCI_CONTEXT='luci_context.json', TMPDIR=self.tmp.name
    )
    out_dir = os.path.join(self.engine_src, 'out', 'ci', 'host_debug')
    tests = {
        'suite': '//engine/src/flutter/ci/builders:windows_host_debug_tests',
        'types': {'engine': ['//a:first', '//b:second']},
        'binaries': [],
        'scripts': [],
        'missing': [],
    }
    build = {**WINDOWS_HOST_DEBUG, 'options': [], 'tests': tests}

    def test_command(environ):
      results = [unittest.mock.Mock(returncode=0), unittest.mock.Mock(returncode=0)]
      with unittest.mock.patch.dict(os.environ, environ, clear=True), \
          unittest.mock.patch.object(bazel_ci.subprocess, 'run', side_effect=results) as run, \
          contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
        bazel_ci.write_build_directory(self.engine_src, build, out_dir, 'bazelisk')
        description = bazel_ci.read_build_directory(out_dir)
        self.assertEqual(bazel_ci.run_tests(description, ['engine']), 0)
      return run.call_args_list[0].args[0]

    # On a bot: the tests on the machine, by a strategy a Windows host has
    # (it has no sandbox, and Bazel there no strategy of the name), and no
    # convenience links -- as the install's (WindowsHostTest), they would
    # be junctions in a checkout the bot's next task gets.
    command = test_command(bot)
    self.assertIn('--config=windows_host_debug', command)
    self.assertEqual(
        command[-4:], [
            '--strategy=TestRunner=local', '--experimental_convenience_symlinks=ignore',
            '//a:first', '//b:second'
        ]
    )
    self.assertFalse([word for word in command if 'sandboxed' in word])
    # A developer's Windows machine keeps the links, which a developer reads
    # the build through.
    developer = self.environ(os.path.dirname(shell))
    self.assertEqual(
        test_command(developer)[-3:], ['--strategy=TestRunner=local', '//a:first', '//b:second']
    )
    # Another host's bot has the sandbox first, and its links.
    with unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=False):
      self.assertEqual(
          test_command(bot)[-3:],
          ['--strategy=TestRunner=sandboxed,local', '//a:first', '//b:second']
      )


class RealTableTest(unittest.TestCase):
  """The checked-in table: every configured Linux and Windows build matches its own flags."""

  def test_the_tables_builds_match_their_own_flags(self):
    # build/bazel/ -> build/ -> flutter/ -> engine/src.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    if not os.path.isfile(bazel_ci.builds_table(engine_src)):
      self.skipTest('no builds.json beside the module')
    checked = {}
    for host in ('linux', 'windows'):
      builds = bazel_ci.load_builds(engine_src, host)
      checked[host] = 0
      for build in builds:
        if build['config'] is None or build['install'] is None:
          continue
        # CI's ci/wasm_release and local_engine.json's linux/wasm_release are
        # one build under two names: the match is the first of them.
        matched = bazel_ci.match_build(builds, build['gn'] + ['--bazel'])
        self.assertEqual((matched['config'], matched['install']),
                         (build['config'], build['install']), build['name'])
        checked[host] += 1
    self.assertGreater(checked['linux'], 10)
    # A Windows machine's: the build that uploads a debug engine, at least.
    self.assertGreater(checked['windows'], 0)

  def test_every_bazel_build_says_where_it_runs(self):
    # ... and with what the recipe appends to an official build's flags,
    # every one of them runs on the bot.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    if not os.path.isfile(bazel_ci.builds_table(engine_src)):
      self.skipTest('no builds.json beside the module')
    remote = local = 0
    of_windows = []
    for host in ('linux', 'mac', 'windows'):
      for build in bazel_ci.load_builds(engine_src, host):
        flags = build['gn']
        if '--bazel' not in flags:
          continue
        if host == 'windows':
          of_windows.append(build['name'])
        # The file's own say: --no-rbe for the recipe, --bazel-rbe after it
        # for a build on RBE.
        self.assertIn('--no-rbe', flags, build['name'])
        self.assertNotIn('--rbe', flags, build['name'])
        say = bazel_ci.rbe_flag(flags)
        self.assertIsNotNone(say, build['name'])
        remote += say
        local += not say
        # With what the recipe appends to an official build's flags.
        self.assertIs(bazel_ci.rbe_flag(flags + ['--no-goma', '--no-rbe']), False, build['name'])
    self.assertGreater(remote, 10)
    self.assertGreater(local, 0)
    # A Windows machine's: the three x64 host builds, the three for arm64
    # and the Android builders' six, at least.
    for name in WINDOWS_BUILDS_THAT_SHIP:
      self.assertIn(name, of_windows)

  def test_the_builds_that_ship_are_found_by_the_recipes_flags(self):
    # The recipe hands tools/gn the file's flags, and in a presubmit
    # --no-lto after those that lack it: the same build either way, a
    # presubmit's with its link-time optimization turned off.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    builders = os.path.join(engine_src, 'flutter', 'ci', 'builders')
    files = [
        os.path.join(builders, name) for name in (
            'windows_host_engine.json', 'windows_arm_host_engine.json',
            'windows_android_aot_engine.json'
        )
    ]
    if not os.path.isfile(bazel_ci.builds_table(engine_src)) or not all(map(os.path.isfile, files)):
      self.skipTest('no builds.json or no builder file beside the module')
    of_file = {}
    for builder_file in files:
      with open(builder_file, encoding='utf-8') as stream:
        of_file.update({build['name']: build['gn'] for build in json.load(stream)['builds']})
    self.assertEqual(sorted(of_file), sorted(WINDOWS_BUILDS_THAT_SHIP))
    builds = bazel_ci.load_builds(engine_src, 'windows')
    for name, flags in of_file.items():
      self.assertIn('--bazel', flags, name)
      # --no-rbe for the recipe, which then starts no proxy of its own.
      self.assertIn('--no-rbe', flags, name)
      self.assertNotIn('--rbe', flags, name)
      own = bazel_ci.match_build(builds, flags)
      self.assertEqual((own['name'], own['options']), (name, []))
      self.assertIsNotNone(own['install'], name)
      self.assertIs(bazel_ci.rbe_flag(flags), True, name)
      as_recipe = flags if bazel_ci.NO_LTO_FLAG in flags else flags + [bazel_ci.NO_LTO_FLAG]
      presubmit = bazel_ci.match_build(builds, as_recipe)
      self.assertEqual((presubmit['name'], presubmit['config']), (name, own['config']))
      # A debug build says --no-lto itself, and the recipe adds no second:
      # nothing to turn off. The four host builds with ThinLTO have theirs
      # turned off, and so have the six Android builds the default they
      # ask for, which puts no flag on a Windows compile either way.
      expected = [] if bazel_ci.NO_LTO_FLAG in flags else [bazel_ci.LTO_OFF_OPTION]
      self.assertEqual(presubmit['options'], expected, name)

  def test_the_unit_test_build_is_found_by_the_recipes_flags(self):
    # The Windows test builder's build of the host's unit tests
    # (windows_host_engine_test.json) uploads nothing: it builds the tests
    # and its step runs them with run_tests.py, whose engine type has its
    # suites in the table. A debug build that says --no-lto itself: a
    # presubmit's flags are the file's.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    builder_file = os.path.join(
        engine_src, 'flutter', 'ci', 'builders', 'windows_host_engine_test.json'
    )
    if not os.path.isfile(bazel_ci.builds_table(engine_src)) or not os.path.isfile(builder_file):
      self.skipTest('no builds.json or no builder file beside the module')
    with open(builder_file, encoding='utf-8') as stream:
      of_file = json.load(stream)['builds']
    self.assertEqual([build['name'] for build in of_file], ['ci\\host_debug_test'])
    self.assertNotIn('archives', of_file[0])
    flags = of_file[0]['gn']
    self.assertIn('--bazel', flags)
    # --no-rbe for the recipe, which then starts no proxy of its own.
    self.assertIn('--no-rbe', flags)
    self.assertNotIn('--rbe', flags)
    self.assertIn(bazel_ci.NO_LTO_FLAG, flags)
    own = bazel_ci.match_build(bazel_ci.load_builds(engine_src, 'windows'), flags)
    self.assertEqual((own['name'], own['config'], own['options']),
                     ('ci\\host_debug_test', 'windows_host_debug_test', []))
    self.assertIsNotNone(own['install'])
    self.assertIs(bazel_ci.rbe_flag(flags), True)
    # What its step runs: the engine type's suites, the 24 programs
    # run_tests.py runs on a Windows host.
    self.assertEqual(sorted(own['tests']['types']), ['engine'])
    self.assertEqual(len(own['tests']['types']['engine']), 24)

  def test_the_test_builders_build_is_found_by_the_recipes_flags(self):
    # The Windows test builder's own build (standalone/windows_unopt.json)
    # names no ninja target: its install is the install of everything, and
    # its step runs run_tests.py's engine and font-subset types, whose
    # suites the table has. The file does not say --no-lto: a presubmit's
    # flags are the file's with the word after them, and find the same
    # build with link-time optimization turned off.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    builder_file = os.path.join(
        engine_src, 'flutter', 'ci', 'builders', 'standalone', 'windows_unopt.json'
    )
    if not os.path.isfile(bazel_ci.builds_table(engine_src)) or not os.path.isfile(builder_file):
      self.skipTest('no builds.json or no builder file beside the module')
    with open(builder_file, encoding='utf-8') as stream:
      of_file = json.load(stream)
    self.assertEqual(of_file['name'], 'ci\\host_debug_unopt')
    self.assertNotIn('targets', of_file['ninja'])
    flags = of_file['gn']
    self.assertIn('--bazel', flags)
    # --no-rbe for the recipe, which then starts no proxy of its own.
    self.assertIn('--no-rbe', flags)
    self.assertNotIn('--rbe', flags)
    self.assertNotIn(bazel_ci.NO_LTO_FLAG, flags)
    self.assertIs(bazel_ci.rbe_flag(flags), True)
    builds = bazel_ci.load_builds(engine_src, 'windows')
    presubmit = flags + [bazel_ci.NO_LTO_FLAG]
    for as_recipe, options in ((flags, []), (presubmit, [bazel_ci.LTO_OFF_OPTION])):
      own = bazel_ci.match_build(builds, as_recipe)
      self.assertEqual((own['name'], own['config'], own['options']),
                       ('ci\\host_debug_unopt', 'windows_host_debug_unopt', options))
      self.assertEqual(own['install'], '//engine/src/flutter/ci/builders:windows_host_debug_unopt')
      # What its step runs: the engine type's 24 programs and the font
      # subsetter's test.
      types = own['tests']['types']
      self.assertEqual(sorted(types), ['engine', 'font-subset'])
      self.assertEqual((len(types['engine']), len(types['font-subset'])), (24, 1))

  def test_every_bazel_build_brings_bazelisk(self):
    # tools/gn --bazel runs the checkout's bazelisk, which the sync fetches
    # for a build whose file asks for it (download_bazelisk) and for no
    # other: a Bazel build without the variable has nothing to run.
    this = os.path.abspath(__file__)
    engine_src = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(this))))
    builders = pathlib.Path(engine_src) / 'flutter' / 'ci' / 'builders'
    files = sorted(builders.glob('*.json')) + sorted(builders.glob('standalone/*.json'))
    if not files:
      self.skipTest('no builder files beside the module')
    checked = collections.Counter()
    for path in files:
      description = json.loads(path.read_text(encoding='utf-8'))
      # A standalone file is one build; the others list theirs.
      for build in description.get('builds', [description]):
        if '--bazel' not in (build.get('gn') or []):
          continue
        variables = build.get('gclient_variables') or {}
        self.assertIs(
            variables.get('download_bazelisk'), True, '%s: %s' % (path.name, build.get('name'))
        )
        checked[path.name.split('_')[0]] += 1
    self.assertGreater(checked['linux'], 10)
    self.assertGreater(checked['mac'], 10)
    self.assertGreaterEqual(checked['windows'], len(WINDOWS_BUILDS_THAT_SHIP))


class RootBazelrcTest(unittest.TestCase):
  """The checked-in root .bazelrc: its caches' places; what a Windows build on RBE fetches."""

  def _lines(self):
    """The file's lines; skips the test where no root .bazelrc is above the module."""
    # build/bazel/ -> build/ -> flutter/ -> engine/src -> engine/ -> the checkout.
    root = os.path.abspath(__file__)
    for _ in range(6):
      root = os.path.dirname(root)
    bazelrc = os.path.join(root, '.bazelrc')
    if not os.path.isfile(bazelrc):
      self.skipTest('no root .bazelrc above the module')
    with open(bazelrc, encoding='utf-8') as file:
      return file.read().splitlines()

  def test_the_repository_caches_are_outside_the_disk_cache(self):
    # Bazel's disk cache collector takes every file under --disk_cache for
    # an entry and deletes the oldest once the cache is over its size: a
    # repository cache in there loses its downloads, the repo contents
    # cache every file of its repositories (seen on a Mac).
    caches = {}
    for line in self._lines():
      match = re.match(
          r'(?:build|common)\s+--(disk_cache|repository_cache|repo_contents_cache)=(\S+)', line
      )
      if match:
        caches[match.group(1)] = match.group(2).rstrip('/') + '/'
    self.assertEqual(sorted(caches), ['disk_cache', 'repo_contents_cache', 'repository_cache'])
    for name in ('repository_cache', 'repo_contents_cache'):
      self.assertFalse(caches[name].startswith(caches['disk_cache']), f'{name}: {caches[name]}')

  def test_rbe_win_fetches_a_cache_hits_outputs_with_the_hit(self):
    # Bazel's default leaves a cache hit's outputs with the instance until
    # an action on the machine asks for them. An object the instance no
    # longer has then fails the archive or link that asks ("lost inputs
    # with digests"), and the build again that Bazel answers with stops
    # on a Windows machine ("Failed to delete stale downloads ...
    # (Permission denied)"): a presubmit's arm64 release host build, 72
    # seconds in. Fetched with the hit, a missing object makes the hit a
    # miss. What makes that cheap is in the same config: only compiles
    # run on the workers and nothing the machine builds is uploaded, so
    # every hit is a compile, whose object an archive or a link on the
    # machine takes anyway.
    options = [
        option for line in self._lines() if line.startswith('build:rbe_win ')
        for option in line.split()[1:]
    ]
    self.assertIn('--remote_download_outputs=all', options)
    self.assertIn('--spawn_strategy=worker,local', options)
    self.assertIn('--strategy=CppCompile=remote,worker,local', options)
    self.assertIn('--noremote_upload_local_results', options)


if __name__ == '__main__':
  unittest.main()
