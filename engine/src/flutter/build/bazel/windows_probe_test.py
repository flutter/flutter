#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of windows_probe.py: its promises, on whatever machine runs them.

The probe runs for real on a Windows CI machine only. What it promises there
can be held to on any machine: it ends, with status 0, whatever happens in
it; a command over its limit is ended; nothing but the listed values of the
environment reaches the report.

Run from this directory: `python3 windows_probe_test.py`; as a Bazel test it
is //engine/src/flutter/build/bazel:windows_probe_test.
"""

import contextlib
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
import unittest.mock
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import windows_probe  # pylint: disable=wrong-import-position

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'windows_probe.py')

# A stand-in for bazel_ci.py, the script of the builder's Bazel steps: it
# records how it was started, prints its arguments and a line the test gives
# it, and ends with the status one of its arguments names.
STEP_STAND_IN = """import json
import os
import sys

with open(os.environ['WINDOWS_PROBE_TEST_RECORD'], 'a', encoding='utf-8') as record:
  record.write(
      json.dumps({
          'arguments': sys.argv[1:],
          'directory': os.getcwd(),
          'marker': os.environ.get('WINDOWS_PROBE_TEST_MARKER'),
      }) + '\\n'
  )
print('the step was given: ' + ' '.join(sys.argv[1:]))
print(os.environ.get('WINDOWS_PROBE_TEST_SAYS', 'and that was all'))
statuses = [word.split('=')[1] for word in sys.argv[1:] if word.startswith('--exit-with=')]
sys.exit(int(statuses[0]) if statuses else 0)
"""

# The tests of a builder file as the stage reads it: this script's own step,
# GN's tests, then two steps of bazel_ci.py.
BUILDER_TESTS = [
    {
        'name': 'windows_bazel_probe',
        'language': 'python3',
        'script': 'flutter/build/bazel/windows_probe.py',
        'parameters': ['--variant', 'ci/host_debug_unopt'],
    },
    {
        'name': 'test: Host Tests for host_debug_unopt',
        'language': 'python3',
        'script': 'flutter/testing/run_tests.py',
        'parameters': ['--variant', 'ci/host_debug_unopt', '--type', 'engine'],
    },
    {
        'name': 'Bazel: the suites',
        'language': 'python3',
        'script': 'flutter/build/bazel/bazel_ci.py',
        'parameters': ['test', '--rbe', '//a:suite'],
    },
    {
        'name': 'Tests of the rules',
        'language': 'python3',
        'script': 'flutter/build/bazel/bazel_ci.py',
        'parameters': ['test', '//build_defs:tests'],
    },
]


def lay_builder(engine_src, tests, stand_in=STEP_STAND_IN):
  """Puts a builder file with `tests` and a stand-in for bazel_ci.py into a checkout; the script."""
  builder = os.path.join(engine_src, *windows_probe.BUILDER_FILE.split('/'))
  os.makedirs(os.path.dirname(builder), exist_ok=True)
  with open(builder, 'w', encoding='utf-8') as stream:
    json.dump({'name': 'ci\\host_debug_unopt', 'tests': tests}, stream)
  script = os.path.join(engine_src, *windows_probe.STEP_SCRIPT.split('/'))
  os.makedirs(os.path.dirname(script), exist_ok=True)
  with open(script, 'w', encoding='utf-8') as stream:
    stream.write(stand_in)
  return script


class ProbeTestCase(unittest.TestCase):
  """A probe with its logs in a temporary directory."""

  def setUp(self):
    self.directory = tempfile.mkdtemp(prefix='windows_probe_test')
    self.addCleanup(shutil.rmtree, self.directory, ignore_errors=True)
    # The probe speaks to standard output too; the tests read its report.
    quiet = contextlib.redirect_stdout(io.StringIO())
    quiet.__enter__()  # pylint: disable=no-member
    self.addCleanup(quiet.__exit__, None, None, None)
    self.logs = os.path.join(self.directory, 'logs')
    os.makedirs(self.logs)
    self.engine_src = os.path.join(self.directory, 'engine', 'src')
    os.makedirs(self.engine_src)

  def probe(self, budget=600):
    """A probe of the temporary checkout; its report is closed at the test's end."""
    probe = windows_probe.Probe(self.engine_src, self.logs, budget)
    self.addCleanup(shutil.rmtree, probe.scratch, ignore_errors=True)
    self.addCleanup(probe.report.close)
    return probe

  def report(self):
    """The report written so far."""
    with open(os.path.join(self.logs, windows_probe.PREFIX + 'report.txt'),
              encoding='utf-8') as stream:
      return stream.read()


class HelpersTest(ProbeTestCase):
  """The functions that read and shape."""

  def test_bounded_cuts_a_long_line(self):
    self.assertEqual(windows_probe.bounded('short\r\n'), 'short')
    self.assertEqual(windows_probe.bounded('x' * 400, 10), 'x' * 10 + ' ...')

  def test_runnable_leaves_a_command_with_a_path_alone(self):
    command = [os.path.join(self.directory, 'tool'), '--version']
    self.assertEqual(windows_probe.runnable(command), command)

  def test_workers_platform_reads_the_properties(self):
    directory = os.path.join(self.engine_src, 'flutter', 'build', 'rbe')
    os.makedirs(directory)
    with open(os.path.join(directory, 'rewrapper-windows-x64.cfg'), 'w', encoding='utf-8') as cfg:
      cfg.write('platform=container-image=docker://image@sha256:abc,OSFamily=Windows\n')
      cfg.write('server_address=pipe://reproxy.pipe\n')
    self.assertEqual(
        windows_probe.workers_platform(self.engine_src),
        ['container-image=docker://image@sha256:abc', 'OSFamily=Windows']
    )

  def test_workers_platform_without_the_file(self):
    self.assertEqual(windows_probe.workers_platform(self.engine_src), [])

  def test_bazel_version_reads_the_repository_file(self):
    with open(os.path.join(self.directory, '.bazelversion'), 'w', encoding='utf-8') as stream:
      stream.write('8.8.1\n')
    self.assertEqual(windows_probe.bazel_version(self.directory), '8.8.1')
    self.assertEqual(windows_probe.bazel_version(self.engine_src), '')

  def test_an_environment_file_by_its_toolchain_variables_only(self):
    path = os.path.join(self.directory, 'environment.x64')
    with open(path, 'wb') as stream:
      stream.write(b'INCLUDE=C:\\vs\\include;C:\\kit\\include\0LUCI_CONTEXT=C:\\secret\\place\0\0')
    probe = self.probe()
    windows_probe.environment_file(probe, path)
    report = self.report()
    self.assertIn('C:\\kit\\include', report)
    self.assertNotIn('secret', report)
    self.assertNotIn('LUCI_CONTEXT', report)

  def test_a_windows_status_is_named(self):
    self.assertEqual(windows_probe.status_note('exit 0'), '')
    self.assertEqual(windows_probe.status_note('exit 3'), '')
    self.assertEqual(windows_probe.status_note('TIMEOUT after 5 s'), '')
    self.assertEqual(
        windows_probe.status_note('exit 3221225781'),
        ' (0xC0000135: a DLL the program needs was not found)'
    )
    self.assertEqual(
        windows_probe.status_note('exit 3221226505'),
        ' (0xC0000409: a fast fail, or a stack buffer overrun)'
    )
    self.assertEqual(windows_probe.status_note('exit 3221225794'), ' (0xC0000142)')

  def test_this_process_is_no_bazel_server(self):
    self.assertFalse(windows_probe.is_bazel_server(os.getpid()))

  def test_end_servers_without_an_output_root(self):
    windows_probe.end_servers(self.probe(), os.path.join(self.directory, 'none'))

  def touch(self, *parts):
    """An empty file under the temporary directory; its path."""
    path = os.path.join(self.directory, *parts)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8'):
      pass
    return path

  def test_a_tree_with_read_only_parts_is_removed(self):
    # What Bazel leaves: read-only files, and read-only directories that
    # hold files -- and directories.
    tree = os.path.join(self.directory, 'tree')
    held = os.path.join(tree, 'out', 'held')
    os.makedirs(os.path.join(held, 'deeper'))
    for path in (os.path.join(held, 'a.txt'), os.path.join(held, 'deeper', 'b.txt')):
      with open(path, 'w', encoding='utf-8'):
        pass
      os.chmod(path, 0o444)
    for directory in (os.path.join(held, 'deeper'), held):
      os.chmod(directory, 0o555)
    windows_probe.remove_tree(tree)
    self.assertFalse(os.path.lexists(tree))
    # A tree that is not there is left at that.
    windows_probe.remove_tree(tree)

  def test_bazelisk_by_either_name(self):
    self.addCleanup(os.environ.__setitem__, 'PATH', os.environ.get('PATH', ''))
    os.environ['PATH'] = self.logs
    self.assertIsNone(windows_probe.find_bazelisk(self.engine_src))
    plain = self.touch('engine', 'src', 'flutter', 'third_party', 'bazelisk', 'bazelisk')
    self.assertEqual(windows_probe.find_bazelisk(self.engine_src), plain)
    with_extension = self.touch(
        'engine', 'src', 'flutter', 'third_party', 'bazelisk', 'bazelisk.exe'
    )
    self.assertEqual(windows_probe.find_bazelisk(self.engine_src), with_extension)

  def test_ninja_at_the_repository_s_root(self):
    ninja = self.touch('third_party', 'ninja', 'ninja' + windows_probe.EXE)
    self.assertEqual(windows_probe.find_ninja(self.engine_src), ninja)

  def test_the_package_from_an_environment_file(self):
    path = os.path.join(self.directory, 'environment.x64')
    with open(path, 'wb') as stream:
      stream.write(
          b'INCLUDE=C:\\b\\vs_files\\abc\\Windows Kits\\10\\Include\\10.0\\um;'
          b'C:\\b\\vs_files\\abc\\VC\\Tools\\MSVC\\14.34\\include\0LIB=C:\\b\\lib\0\0'
      )
    values = windows_probe.environment_entries(path)
    self.assertEqual(sorted(values), ['include', 'lib'])
    self.assertEqual(windows_probe.package_root(values), 'C:\\b\\vs_files\\abc')
    self.assertIsNone(windows_probe.package_root({'include': 'C:\\kit\\include'}))
    self.assertEqual(windows_probe.environment_entries(os.path.join(self.directory, 'none')), {})

  def test_the_package_in_the_checkout(self):
    self.assertIsNone(windows_probe.find_package(self.engine_src))
    packages = os.path.join(
        self.engine_src, 'flutter', 'third_party', 'depot_tools', 'win_toolchain', 'vs_files'
    )
    os.makedirs(os.path.join(packages, 'abc', 'VC'))
    self.assertEqual(windows_probe.find_package(self.engine_src), os.path.join(packages, 'abc'))

  def test_the_toolchain_packages(self):
    clang = os.path.join(self.directory, 'clang')
    os.makedirs(os.path.join(clang, 'lib', 'clang', '24', 'include'))
    self.assertEqual(
        windows_probe.clang_resources(clang), os.path.join(clang, 'lib', 'clang', '24')
    )
    self.assertIsNone(windows_probe.clang_resources(self.logs))
    self.assertEqual(windows_probe.toolchain_packages(None, clang, {}, 'C:\\tmp'), {})
    environment = {
        'include': 'C:\\b\\vs\\VC\\Tools\\MSVC\\1\\include;C:\\b\\vs\\kit',
        'lib': 'C:\\b\\vs\\lib',
        'path': 'C:\\Windows',
    }
    packages = windows_probe.toolchain_packages('C:\\b\\vs', clang, environment, 'C:\\tmp')
    self.assertEqual(sorted(packages), ['toolchain_environment', 'toolchain_sysroot'])
    sysroot, flags = packages['toolchain_sysroot']
    self.assertEqual(flags, ['--copt=/winsysrootC:\\b\\vs', '--host_copt=/winsysrootC:\\b\\vs'])
    self.assertIn('"/winsysroot:C:\\\\b\\\\vs"', sysroot)
    self.assertIn('msvc_env_include = "windows_probe_unused"', sysroot)
    self.assertIn('msvc_env_path = "C:\\\\Windows"', sysroot)
    self.assertIn('msvc_env_tmp = "C:\\\\tmp"', sysroot)
    self.assertIn('/bin/clang-cl.exe"', sysroot)
    self.assertNotIn('%(', sysroot)
    by_environment, flags = packages['toolchain_environment']
    self.assertEqual(flags, [])
    include = 'C:\\\\b\\\\vs\\\\VC\\\\Tools\\\\MSVC\\\\1\\\\include;C:\\\\b\\\\vs\\\\kit'
    self.assertIn('msvc_env_include = "%s"' % include, by_environment)
    self.assertIn('msvc_env_lib = "C:\\\\b\\\\vs\\\\lib"', by_environment)
    self.assertIn('"C:\\\\b\\\\vs\\\\kit", ', by_environment)
    self.assertNotIn('%(', by_environment)
    # No attribute of the rule is empty: it refuses an empty INCLUDE or LIB.
    for text in (sysroot, by_environment):
      self.assertNotIn(' = "",', text)

  def test_what_of_the_workers_platform_is_hidden(self):
    # Each property, each value of some length, and what a message may
    # quote of an image short of all of it: without its scheme, and before
    # and after its `@` (this digest is too short a word to hide).
    self.assertEqual(
        windows_probe.hidden(['container-image=docker://image@sha256:abc', 'OSFamily=Windows']), [
            'container-image=docker://image@sha256:abc', 'OSFamily=Windows',
            'docker://image@sha256:abc', 'image@sha256:abc', 'docker://image'
        ]
    )
    self.assertEqual(windows_probe.hidden([]), [])

  def test_a_listing_keeps_to_its_depth_and_marks_links(self):
    self.touch('tree', 'one', 'two', 'three.txt')
    self.touch('tree', 'file.txt')
    tree = os.path.join(self.directory, 'tree')
    try:
      os.symlink(os.path.join(tree, 'file.txt'), os.path.join(tree, 'link'))
      linked = True
    except (OSError, NotImplementedError):
      linked = False
    probe = self.probe()
    windows_probe.listing(probe, tree, 2)
    report = self.report()
    self.assertIn('  one' + os.sep, report)
    self.assertIn('    two' + os.sep, report)
    self.assertNotIn('three.txt', report)
    if linked:
      self.assertIn('  link (symbolic link)', report)
    self.assertNotIn('file.txt (', report)

  def test_repository_commands_leave_the_checkout_alone(self):
    output_root = os.path.join(self.directory, 'o')
    commands = windows_probe.repository_commands(output_root)
    self.assertEqual([name for name, _, _, _ in commands][-1], 'shutdown')
    for name, arguments, limit, _ in commands:
      self.assertGreater(limit, 0)
      if name == 'shutdown':
        continue
      # No command rewrites the lock file: one reads it and fails where it
      # is not current, the others leave it out.
      modes = [item for item in arguments if item.startswith('--lockfile_mode=')]
      self.assertEqual(
          modes, ['--lockfile_mode=error' if name == 'mod_deps_lock' else '--lockfile_mode=off'],
          name
      )
      self.assertIn('--repo_contents_cache=', arguments, name)
      caches = [item for item in arguments if item.startswith('--repository_cache=')]
      self.assertEqual(len(caches), 1, name)
      self.assertTrue(caches[0].startswith('--repository_cache=' + output_root + os.sep), name)
      if arguments[0] in ('build', 'test'):
        self.assertIn('--disk_cache=', arguments, name)
        self.assertIn('--experimental_convenience_symlinks=ignore', arguments, name)
      else:
        self.assertIn(arguments[0], ('info', 'mod', 'query'), name)


class RunTest(ProbeTestCase):
  """Probe.run and Probe.stage."""

  def test_a_command_s_status_and_output(self):
    probe = self.probe()
    verdict, path = probe.run(
        'hello', [sys.executable, '-c', 'print("hello"); raise SystemExit(3)'], 60
    )
    self.assertEqual(verdict, 'exit 3')
    self.assertEqual(path, os.path.join(self.logs, windows_probe.PREFIX + 'hello.txt'))
    self.assertIn('| hello', self.report())

  def test_a_command_over_its_limit_is_ended(self):
    probe = self.probe()
    started = time.time()
    verdict, _ = probe.run('sleeper', [sys.executable, '-c', 'import time; time.sleep(120)'], 5)
    self.assertTrue(verdict.startswith('TIMEOUT'), verdict)
    self.assertLess(time.time() - started, 60)
    self.assertIsNotNone(probe.children[-1].poll())

  def test_a_program_that_is_not_there(self):
    probe = self.probe()
    verdict, _ = probe.run('missing', [os.path.join(self.directory, 'no_such_program')], 60)
    self.assertTrue(verdict.startswith('not started'), verdict)

  def test_nothing_runs_when_the_time_is_up(self):
    probe = self.probe(budget=0)
    marker = os.path.join(self.directory, 'ran')
    verdict, _ = probe.run('late', [sys.executable, '-c', 'open(%r, "w").close()' % marker], 60)
    self.assertEqual(verdict, 'not run')
    self.assertFalse(os.path.exists(marker))

  def test_big_output_stays_out_of_the_logs(self):
    probe = self.probe()
    _, path = probe.run('big', [sys.executable, '-c', 'print("x")'], 60, show=0, big=True)
    self.assertTrue(path.startswith(probe.scratch))
    probe.archive('big', [path])
    self.assertTrue(os.path.isfile(os.path.join(self.logs, windows_probe.PREFIX + 'big.zip')))

  def test_a_command_is_reported_as_shown(self):
    probe = self.probe()
    probe.run(
        'quiet', [sys.executable, '-c', 'pass', 'the-secret-word'], 60, shown=['python', '...']
    )
    self.assertNotIn('the-secret-word', self.report())

  def test_what_is_hidden_reaches_neither_the_report_nor_the_logs(self):
    probe = self.probe()
    _, path = probe.run(
        'hush', [sys.executable, '-c', 'print("no worker for image-name@sha256:abc here")'],
        60,
        shown=['python', '...'],
        hide=['image-name@sha256:abc', '']
    )
    self.assertEqual(path, os.path.join(self.logs, windows_probe.PREFIX + 'hush.txt'))
    self.assertIn('| no worker for (not printed) here', self.report())
    for name in os.listdir(self.logs):
      with open(os.path.join(self.logs, name), encoding='utf-8') as stream:
        self.assertNotIn('image-name', stream.read(), name)

  def test_a_stage_s_exception_is_a_line_of_the_report(self):
    probe = self.probe()

    def broken():
      raise RuntimeError('the stage broke')

    probe.stage('broken', broken)
    probe.stage('after', lambda: probe.say('the next stage ran'))
    report = self.report()
    self.assertIn('EXCEPTION RuntimeError: the stage broke', report)
    self.assertIn('the next stage ran', report)

  def test_the_machine_stage_reports_names_not_values(self):
    probe = self.probe()
    os.environ['WINDOWS_PROBE_TEST_SECRET'] = 'hunter2'
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_SECRET', None)
    probe.stage('machine', windows_probe.machine, probe)
    report = self.report()
    self.assertIn('WINDOWS_PROBE_TEST_SECRET', report)
    self.assertNotIn('hunter2', report)
    self.assertNotIn('EXCEPTION', report)


class CmdTest(ProbeTestCase):
  """What cmd.exe gives itself: asked on a Windows machine, in an environment of two variables."""

  def test_a_bare_environment_is_the_systems_root_and_its_system32(self):
    self.assertEqual(
        windows_probe.bare_environment({'SYSTEMROOT': r'D:\Windows', 'LUCI_CONTEXT': 'secret'}),
        {'SYSTEMROOT': r'D:\Windows', 'PATH': r'D:\Windows\System32'}
    )
    self.assertEqual(
        windows_probe.bare_environment({}),
        {'SYSTEMROOT': r'C:\Windows', 'PATH': r'C:\Windows\System32'}
    )

  def test_cmd_is_asked_for_its_variables_in_a_bare_environment(self):
    probe = self.probe()
    with unittest.mock.patch.object(probe, 'run') as run:
      windows_probe.cmd_own_variables(probe)
    (name, command, _), keywords = run.call_args
    self.assertEqual(name, 'cmd_own_variables')
    self.assertEqual(command, ['cmd.exe', '/c', 'set'])
    self.assertEqual(sorted(keywords['env']), ['PATH', 'SYSTEMROOT'])

  def test_the_machine_stage_asks_cmd_on_a_windows_machine_alone(self):
    probe = self.probe()
    # None of the stage's commands is started: a Windows machine's are
    # started another way than the others'.
    with unittest.mock.patch.object(windows_probe, 'cmd_own_variables') as asked, \
         unittest.mock.patch.object(probe, 'run'):
      with unittest.mock.patch.object(windows_probe, 'IS_WINDOWS', False):
        probe.stage('machine', windows_probe.machine, probe)
      asked.assert_not_called()
      with unittest.mock.patch.object(windows_probe, 'IS_WINDOWS', True):
        probe.stage('machine', windows_probe.machine, probe)
      asked.assert_called_once_with(probe)
    self.assertNotIn('EXCEPTION', self.report())


@unittest.skipIf(windows_probe.IS_WINDOWS, 'the stand-in for bazelisk is a shell script')
class BazelStageTest(ProbeTestCase):
  """The Bazel stage's commands, with a stand-in for bazelisk that records them."""

  def setUp(self):
    super().setUp()
    self.record = os.path.join(self.directory, 'commands.txt')
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_RECORD', None)
    os.environ['WINDOWS_PROBE_TEST_RECORD'] = self.record
    self.home = os.path.join(self.directory, 'home')
    os.makedirs(self.home)

  def bazelisk(self, body='exit 0', mode=0o755):
    """Puts a stand-in for bazelisk in the checkout: it records its arguments, then runs `body`."""
    directory = os.path.join(self.engine_src, 'flutter', 'third_party', 'bazelisk')
    os.makedirs(directory, exist_ok=True)
    path = os.path.join(directory, 'bazelisk')
    # printf, not echo: a Mac's sh has an echo that rewrites backslash
    # sequences, and the words recorded here are Windows paths.
    with open(path, 'w', encoding='utf-8') as stream:
      stream.write(
          '#!/bin/sh\n'
          'printf \'%%s\\n\' "$*" >> "$WINDOWS_PROBE_TEST_RECORD"\n'
          '%s\n' % body
      )
    os.chmod(path, mode)
    return path

  def commands(self):
    """The recorded command lines."""
    with open(self.record, encoding='utf-8') as stream:
      return stream.read().splitlines()

  def test_bazelisk_as_it_is(self):
    bazelisk = self.bazelisk()
    probe = self.probe()
    self.assertEqual(
        windows_probe.usable_bazelisk(probe, self.home, dict(os.environ), windows=True), bazelisk
    )
    self.assertEqual(self.commands(), ['--version'])

  def test_bazelisk_as_a_copy_where_it_does_not_start(self):
    # The stand-in is not executable: the system does not start it as it is.
    self.bazelisk(mode=0o644)
    probe = self.probe()
    self.assertEqual(
        windows_probe.usable_bazelisk(probe, self.home, dict(os.environ), windows=True),
        os.path.join(self.home, 'bazelisk.exe')
    )
    self.assertEqual(self.commands(), ['--version'])
    self.assertIn('-- bazel_version: not started', self.report())
    self.assertIn('-- bazel_version_of_a_copy: exit 0', self.report())

  def test_the_runtime_beside_bazel_where_path_does_not_help(self):
    # The stand-in "downloads" a Bazel and fails until the runtime's DLLs are beside it.
    bazelisk = self.bazelisk(
        'mkdir -p "$BAZELISK_HOME/x/bin"; : > "$BAZELISK_HOME/x/bin/bazel.exe"; '
        'for name in msvcp140.dll vcruntime140.dll vcruntime140_1.dll; do '
        '[ -f "$BAZELISK_HOME/x/bin/$name" ] || exit 53; done'
    )
    runtime = os.path.join(self.directory, 'runtime')
    os.makedirs(runtime)
    for name in windows_probe.RUNTIME_DLLS:
      with open(os.path.join(runtime, name), 'w', encoding='utf-8'):
        pass
    environment = dict(os.environ, BAZELISK_HOME=os.path.join(self.home, 'bazelisk'))
    probe = self.probe()
    self.assertEqual(
        windows_probe.usable_bazelisk(probe, self.home, environment, runtime, windows=True),
        bazelisk
    )
    self.assertEqual(self.commands(), ['--version', '--version'])
    self.assertIn('-- bazel_version: exit 53', self.report())
    self.assertIn('-- bazel_version_with_the_runtime_beside_it: exit 0', self.report())
    # Without a directory that has the DLLs there is no second try.
    os.remove(os.path.join(self.home, 'bazelisk', 'x', 'bin', 'msvcp140.dll'))
    self.assertIsNone(
        windows_probe.usable_bazelisk(probe, self.home, environment, None, windows=True)
    )

  def test_the_runtime_on_path(self):
    package = os.path.join(self.directory, 'vs')
    self.assertEqual(windows_probe.runtime_directories(package), [])
    for directory in ('sys64', os.path.join('VC', 'bin', 'amd64')):
      os.makedirs(os.path.join(package, directory))
      for name in windows_probe.RUNTIME_DLLS[:2]:
        with open(os.path.join(package, directory, name), 'w', encoding='utf-8'):
          pass
    # A directory without all of them does not count.
    self.assertEqual(windows_probe.runtime_directories(package), [])
    last = windows_probe.RUNTIME_DLLS[2]
    with open(os.path.join(package, 'sys64', last), 'w', encoding='utf-8'):
      pass
    sys64 = os.path.join(package, 'sys64')
    self.assertEqual(windows_probe.runtime_directories(package), [sys64])
    self.assertEqual(windows_probe.found_on_path(last, self.logs + os.pathsep + sys64), sys64)
    self.assertIsNone(windows_probe.found_on_path(last, self.logs))
    probe = self.probe()
    environment = {'PATH': self.logs}
    self.assertIsNone(windows_probe.with_runtime(probe, dict(environment)))
    probe.package = package
    self.assertEqual(windows_probe.with_runtime(probe, environment), sys64)
    self.assertEqual(environment['PATH'], sys64 + os.pathsep + self.logs)
    self.assertIn('%-20s on PATH: nowhere' % last, self.report())

  def test_a_bazelisk_that_does_not_get_bazel(self):
    self.bazelisk('exit 1')
    probe = self.probe()
    probe.stage('bazel', windows_probe.bazel, probe, self.home)
    self.assertEqual(self.commands(), ['--version'])
    self.assertIn('the Bazel commands are not tried', self.report())
    self.assertNotIn('EXCEPTION', self.report())

  def test_the_stage_s_commands(self):
    self.bazelisk()
    with open(os.path.join(self.directory, '.bazelversion'), 'w', encoding='utf-8') as stream:
      stream.write('8.8.1\n')
    probe = self.probe()
    probe.stage('bazel', windows_probe.bazel, probe, self.home)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    commands = self.commands()
    self.assertEqual(commands[0], '--version')
    self.assertEqual(commands[-1].split()[-1], 'shutdown')
    output_root = '--output_user_root=' + os.path.join(self.home, 'o')
    self.assertTrue(all(command.startswith(output_root) for command in commands[1:]), commands)
    workspace = os.path.join(self.home, 'ws')
    for name in ('MODULE.bazel', 'BUILD.bazel', 'hello.cc', 'data.txt', 'sh_test.sh'):
      self.assertTrue(os.path.isfile(os.path.join(workspace, name)), name)
    with open(os.path.join(workspace, '.bazelversion'), encoding='utf-8') as stream:
      self.assertEqual(stream.read(), '8.8.1\n')
    # The tests: as they are, under the strict action environment, and with
    # links for runfiles, which is another server and the one shut down.
    tests = [command for command in commands if '//:sh_test' in command]
    self.assertEqual(len(tests), 3)
    for test in tests:
      self.assertIn('--enable_runfiles', test)
      self.assertIn('--keep_going', test)
    self.assertNotIn('--incompatible_strict_action_env', tests[0])
    self.assertIn('--incompatible_strict_action_env', tests[1])
    self.assertIn('--windows_enable_symlinks test ', tests[2])
    self.assertEqual([command for command in commands if '--windows_enable_symlinks' in command
                     ][-1].split()[-1], 'shutdown')
    self.assertTrue(os.access(os.path.join(workspace, 'sh_test.sh'), os.X_OK))
    # The remote action names the workers' platform to Bazel and to nobody else.
    remote = [command for command in commands if '//:remote' in command]
    self.assertEqual(len(remote), 1)
    self.assertIn('--remote_default_exec_properties=container-image=', remote[0])
    self.assertNotIn('container-image=', report)
    # The command shown has words in their place -- at its end, which a
    # long temporary directory (twice in the command) pushes past the
    # length the probe shows of a command.
    shown = [line for line in report.splitlines() if line.startswith('-- scratch_remote_genrule:')]
    self.assertEqual(len(shown), 1, shown)
    self.assertTrue(
        shown[0].endswith("(the platform's properties) //:remote") or shown[0].endswith(' ...'),
        shown[0]
    )
    # The repository's commands ran in the repository: its repositories one
    # by one, then the Windows toolchain's test in both modes.
    self.assertIn('-- repository_query_win_toolchain: exit 0', report)
    self.assertIn('-- repository_test_toolchain: exit 0', report)
    self.assertIn('-- repository_test_probe_test: exit 0', report)
    self.assertIn('-- repository_test_script_tests: exit 0', report)
    self.assertTrue(any('--lockfile_mode=off' in command for command in commands))
    toolchain = [command for command in commands if windows_probe.TOOLCHAIN_TEST in command]
    self.assertEqual(len(toolchain), 3)
    self.assertIn(' -c dbg ', toolchain[0])
    self.assertIn(' -c opt ', toolchain[1])
    for command in toolchain:
      self.assertIn('--disk_cache= ', command)
      self.assertIn('--experimental_convenience_symlinks=ignore', command)
      # No PATH was read from the stand-in's build: none is named.
      self.assertNotIn('--action_env', command)

  def test_the_c_plus_plus_commands_of_a_windows_machine(self):
    probe = self.probe()
    probe.package = os.path.join(self.directory, 'vs')
    probe.environment = {'include': 'C:\\vs\\include', 'lib': 'C:\\vs\\lib', 'path': 'C:\\Windows'}
    workspace = os.path.join(self.home, 'ws')
    scratch = windows_probe.Scratch(probe, workspace, [self.bazelisk()], dict(os.environ))
    os.makedirs(workspace)
    probe.stage('cc', windows_probe.windows_cc, scratch)
    self.assertNotIn('EXCEPTION', self.report())
    commands = self.commands()
    toolchains = [
        word for command in commands for word in command.split()
        if word.startswith('--extra_toolchains=//')
    ]
    self.assertEqual(
        toolchains, [
            '--extra_toolchains=//toolchain_sysroot:clang_cl',
            '--extra_toolchains=//toolchain_environment:clang_cl',
        ]
    )
    self.assertIn('--features=static_link_msvcrt --host_features=static_link_msvcrt', commands[-2])
    self.assertIn('--host_copt=/winsysroot' + probe.package, commands[-2])
    for name in ('toolchain_sysroot', 'toolchain_environment'):
      self.assertTrue(os.path.isfile(os.path.join(workspace, name, 'BUILD.bazel')), name)
      self.assertTrue(os.path.isfile(os.path.join(workspace, name, 'nop.bat')), name)

  def test_the_tests_under_the_strict_action_environment(self):
    # The stand-in's build of //:path leaves an action's PATH where Bazel
    # would -- with printf, as the stand-in records its arguments.
    strict = 'C:\\msys\\usr\\bin;C:\\Windows'
    bazelisk = self.bazelisk(
        'case "$*" in *//:path*) mkdir -p bazel-bin; '
        "printf '%%s\\n' '%s' > bazel-bin/path.txt;; esac" % strict
    )
    workspace = os.path.join(self.home, 'ws')
    os.makedirs(workspace)
    probe = self.probe()
    scratch = windows_probe.Scratch(probe, workspace, [bazelisk], dict(os.environ))
    runtime = 'C:\\vs\\sys64'
    named = runtime + os.pathsep + strict
    self.assertEqual(windows_probe.strict_environment(scratch, ['--built'], runtime), named)
    commands = self.commands()
    self.assertEqual(len(commands), 3)
    self.assertEqual(
        commands[0], 'build --color=no --curses=no --incompatible_strict_action_env //:path'
    )
    for command in commands[1:]:
      self.assertTrue(command.startswith('test --built --test_output=all'), command)
      self.assertIn('--incompatible_strict_action_env', command)
      self.assertTrue(command.endswith('//:hello_test //:sh_test'), command)
    self.assertNotIn('--action_env', commands[1])
    self.assertIn('--action_env=PATH=%s --host_action_env=PATH=%s ' % (named, named), commands[2])
    self.assertIn('PATH of an action under the strict environment: ' + strict, self.report())
    # Without a directory that has the runtime there is no PATH to name.
    self.assertIsNone(windows_probe.strict_environment(scratch, ['--built'], None))
    self.assertEqual(len(self.commands()), 5)

  def test_the_path_the_repository_s_commands_name(self):
    commands = windows_probe.repository_commands('/o', 'C:\\vs\\sys64;C:\\Windows')
    by_name = {name: arguments for name, arguments, _, _ in commands}
    named = [
        '--action_env=PATH=C:\\vs\\sys64;C:\\Windows',
        '--host_action_env=PATH=C:\\vs\\sys64;C:\\Windows'
    ]
    for name in ('test_toolchain', 'test_toolchain_optimized', 'test_engine_test',
                 'test_probe_test', 'test_script_tests'):
      self.assertEqual([word for word in by_name[name] if 'action_env' in word], named, name)
    # The engine's suite follows the toolchain's own test, and its analysis
    # precedes it.
    names = [name for name, _, _, _ in commands]
    # The version's repository unstamped, then as a build of CI stamps it.
    self.assertEqual(
        names.index('query_engine_version_stamped'),
        names.index('query_engine_version') + 1
    )
    self.assertIn('--repo_env=FLUTTER_BAZEL_STAMP=1', by_name['query_engine_version_stamped'])
    self.assertNotIn('--repo_env=FLUTTER_BAZEL_STAMP=1', by_name['query_engine_version'])
    self.assertLess(names.index('test_toolchain_strict'), names.index('analysis_engine_test'))
    self.assertLess(names.index('analysis_engine_test'), names.index('test_engine_test'))
    self.assertEqual(by_name['test_engine_test'][-1], windows_probe.ENGINE_TEST)
    # The probe's own tests as a Bazel test, then the other script tests,
    # the launcher's own first.
    self.assertLess(names.index('test_probe_test'), names.index('test_script_tests'))
    script_tests = by_name['test_script_tests'][-len(windows_probe.SCRIPT_TESTS):]
    self.assertEqual(script_tests, windows_probe.SCRIPT_TESTS)
    self.assertEqual(script_tests[0], '//build_defs/testing:all')
    self.assertIn('--keep_going', by_name['test_script_tests'])
    # Once as the root .bazelrc alone has it.
    self.assertEqual([word for word in by_name['test_toolchain_strict'] if 'action_env' in word],
                     [])
    # No command but a build names the disk cache; none rewrites the lock
    # file (test_repository_commands_leave_the_checkout_alone has the modes).
    self.assertEqual(by_name['mod_deps_lock'][-2:], ['--lockfile_mode=error', 'deps'])
    self.assertEqual(commands[-1][0], 'shutdown')

  def test_response_files_and_a_last_line(self):
    output = os.path.join(self.directory, 'bazel-out')
    os.makedirs(os.path.join(output, 'x64_windows-dbg', 'bin', '_objs'))
    names = ('a.obj.params', 'test.exe-0.params')
    for name in names + ('a.obj',):
      with open(os.path.join(output, 'x64_windows-dbg', 'bin', '_objs', name), 'w',
                encoding='utf-8'):
        pass
    self.assertEqual([os.path.basename(path) for path in windows_probe.response_files(output)],
                     list(names))
    # Archived under their paths from the output directory: two
    # configurations have files of one name.
    probe = self.probe()
    probe.archive('toolchain_params', windows_probe.response_files(output), root=output)
    with zipfile.ZipFile(os.path.join(self.logs, 'windows_probe_toolchain_params.zip')) as archive:
      self.assertEqual(
          sorted(archive.namelist()), ['x64_windows-dbg/bin/_objs/' + name for name in names]
      )
    text = os.path.join(self.directory, 'info.txt')
    with open(text, 'w', encoding='utf-8') as stream:
      stream.write('INFO: Invocation ID\nC:/o/execroot/_main/bazel-out\n\n')
    self.assertEqual(windows_probe.last_line(text), 'C:/o/execroot/_main/bazel-out')
    self.assertIsNone(windows_probe.last_line(os.path.join(self.directory, 'none.txt')))


class StepsTestCase(ProbeTestCase):
  """A probe's checkout whose stand-in for bazel_ci.py records how it was started.

  The stage asks bazel_ci.py for its output root -- the real script, beside
  the probe, whose answer is this machine's. Here the stage is told there is
  none, unless a test gives it one.
  """

  def setUp(self):
    super().setUp()
    self.record = os.path.join(self.directory, 'steps.txt')
    variables = {
        'WINDOWS_PROBE_TEST_RECORD': self.record,
        'WINDOWS_PROBE_TEST_MARKER': 'from the recipe',
    }
    for name, value in variables.items():
      self.addCleanup(os.environ.pop, name, None)
      os.environ[name] = value
    self.output_root_of = windows_probe.steps_output_root
    no_root = unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=None)
    no_root.start()
    self.addCleanup(no_root.stop)

  def starts(self):
    """How the stand-in was started, a record a start."""
    try:
      with open(self.record, encoding='utf-8') as stream:
        return [json.loads(line) for line in stream.read().splitlines()]
    except OSError:
      return []


class StepsStageTest(StepsTestCase):
  """The builder's Bazel steps, as the stage finds and starts them."""

  def test_the_steps_are_the_tests_that_run_bazel_ci(self):
    lay_builder(self.engine_src, BUILDER_TESTS)
    self.assertEqual(
        windows_probe.builder_steps(self.engine_src), [
            ('Bazel: the suites', ['test', '--rbe', '//a:suite']),
            ('Tests of the rules', ['test', '//build_defs:tests']),
        ]
    )

  def test_a_builder_file_of_several_builds(self):
    with open(os.path.join(self.engine_src, 'several.json'), 'w', encoding='utf-8') as stream:
      json.dump({
          'builds': [{'tests': BUILDER_TESTS[:3]}, {'name': 'a build without tests'},
                     {'tests': BUILDER_TESTS[3:]}]
      }, stream)
    self.assertEqual([
        name for name, _ in windows_probe.builder_steps(self.engine_src, 'several.json')
    ], ['Bazel: the suites', 'Tests of the rules'])

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the file is the same on every host')
  def test_the_builder_s_own_file(self):
    # The file of the checkout these tests are a part of. This script's step
    # stands before GN's tests and the Bazel steps stand after them, which is
    # what the stage is for; and the stage finds those steps. A Windows
    # host's test has the file among its inputs like any other's, and does
    # not read it: what it would find, the others find.
    engine_src = os.path.normpath(os.path.join(os.path.dirname(SCRIPT), '..', '..', '..'))
    with open(os.path.join(engine_src, *windows_probe.BUILDER_FILE.split('/')),
              encoding='utf-8') as stream:
      scripts = [test.get('script') for test in json.load(stream)['tests']]
    gn_tests = scripts.index('flutter/testing/run_tests.py')
    self.assertLess(scripts.index('flutter/build/bazel/windows_probe.py'), gn_tests)
    after = [index for index, script in enumerate(scripts) if script == windows_probe.STEP_SCRIPT]
    self.assertTrue(after)
    self.assertGreater(min(after), gn_tests)
    found = windows_probe.builder_steps(engine_src)
    self.assertEqual(len(found), len(after))
    for name, parameters in found:
      self.assertTrue(name)
      self.assertEqual(parameters[0], 'test', name)
      # A word such as ${FLUTTER_LOGS_DIR}, which other builder files' steps
      # have, is the recipe's to fill in. The stage hands a step's words on
      # as they are, so these steps must have none.
      self.assertEqual([word for word in parameters if '${' in word], [], name)
    # The labels on trial are the ones no step names yet, and there is a
    # step to take their command from.
    named = {word for _, parameters in found for word in parameters if word.startswith('//')}
    self.assertEqual(sorted(named.intersection(windows_probe.TRIAL_LABELS)), [])
    self.assertEqual(len(set(windows_probe.TRIAL_LABELS)), len(windows_probe.TRIAL_LABELS))
    if windows_probe.TRIAL_LABELS:
      trial = windows_probe.trial_parameters(
          found, windows_probe.TRIAL_LABELS, windows_probe.TRIAL_OPTIONS
      )
      self.assertIsNotNone(trial)
      self.assertEqual(trial[0], 'test')
      self.assertEqual([word for word in trial if word.startswith('//')],
                       list(windows_probe.TRIAL_LABELS))
      self.assertEqual([word for word in trial if '${' in word], [])
      # The trial's own options are Bazel's, each one word, and none is a
      # label: the labels are what follows them.
      for option in windows_probe.TRIAL_OPTIONS:
        self.assertRegex(option, r'^--[a-z_]+=\S+$')
        self.assertIn(option, trial)

  def test_the_command_of_a_step(self):
    script = lay_builder(self.engine_src, BUILDER_TESTS)
    probe = self.probe()
    with unittest.mock.patch.object(probe, 'run', return_value=('exit 0', '')) as run:
      windows_probe.steps(probe)
    # The script the builder file names, under this Python, with the file's
    # parameters: nothing added, nothing left out.
    self.assertEqual([call[0][:2] for call in run.call_args_list], [
        ('step_1', [sys.executable, script, 'test', '--rbe', '//a:suite']),
        ('step_2', [sys.executable, script, 'test', '//build_defs:tests']),
    ])
    for call in run.call_args_list:
      self.assertEqual(call[0][2], windows_probe.STEP_LIMIT_SECS)
      # The recipe's working directory and environment are this process's:
      # the stage names neither.
      self.assertNotIn('cwd', call[1])
      self.assertNotIn('env', call[1])

  def test_each_step_is_started_as_the_recipe_starts_it(self):
    lay_builder(self.engine_src, BUILDER_TESTS)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers:
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    starts = self.starts()
    self.assertEqual([start['arguments'] for start in starts],
                     [['test', '--rbe', '//a:suite'], ['test', '//build_defs:tests']])
    for start in starts:
      self.assertEqual(os.path.realpath(start['directory']), os.path.realpath(os.getcwd()))
      self.assertEqual(start['marker'], 'from the recipe')
    self.assertIn('step 1 of 2: Bazel: the suites', report)
    self.assertIn('step 2 of 2: Tests of the rules', report)
    self.assertIn('-- step_1: exit 0', report)
    self.assertIn('-- step_2: exit 0', report)
    self.assertIn('| the step was given: test --rbe //a:suite', report)
    self.assertEqual([
        (name, verdict) for name, verdict, _ in probe.results if name.startswith('  step_')
    ], [('  step_1', 'exit 0'), ('  step_2', 'exit 0')])
    # Steps that ended by themselves have shut their servers down.
    end_servers.assert_not_called()

  def test_a_step_that_fails_does_not_stop_the_next(self):
    failing = dict(BUILDER_TESTS[2], parameters=['test', '--exit-with=3', '//a:suite'])
    lay_builder(self.engine_src, [failing, BUILDER_TESTS[3]])
    probe = self.probe()
    probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- step_1: exit 3', report)
    self.assertIn('-- step_2: exit 0', report)
    self.assertEqual(len(self.starts()), 2)

  def test_the_workers_platform_is_hidden_in_what_a_step_prints(self):
    lay_builder(self.engine_src, BUILDER_TESTS[2:3])
    directory = os.path.join(self.engine_src, 'flutter', 'build', 'rbe')
    os.makedirs(directory)
    image = 'docker://registry.test/an-image@sha256:0123456789abcdef'
    with open(os.path.join(directory, 'rewrapper-windows-x64.cfg'), 'w', encoding='utf-8') as cfg:
      cfg.write('platform=container-image=%s,OSFamily=Windows\n' % image)
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_SAYS', None)
    os.environ['WINDOWS_PROBE_TEST_SAYS'] = 'no worker for ' + image
    probe = self.probe()
    probe.stage('steps', windows_probe.steps, probe)
    self.assertIn('| no worker for (not printed)', self.report())
    for name in os.listdir(self.logs):
      with open(os.path.join(self.logs, name), encoding='utf-8') as stream:
        text = stream.read()
      self.assertNotIn('registry.test', text, name)
      self.assertNotIn('0123456789abcdef', text, name)

  def test_a_step_over_its_limit_and_the_servers_it_left(self):
    lay_builder(self.engine_src, BUILDER_TESTS[2:3], stand_in='import time\ntime.sleep(300)\n')
    probe = self.probe()
    started = time.time()
    with unittest.mock.patch.object(windows_probe, 'STEP_LIMIT_SECS', 5), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value='the root'), \
         unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers:
      probe.stage('steps', windows_probe.steps, probe)
    self.assertLess(time.time() - started, 60)
    self.assertIn('-- step_1: TIMEOUT after 5 s', self.report())
    self.assertIsNotNone(probe.children[-1].poll())
    end_servers.assert_called_once_with(probe, 'the root')

  def test_the_output_root_is_the_one_bazel_ci_names(self):
    home = os.path.join(self.directory, 'home')
    with unittest.mock.patch.dict(os.environ, {'BAZEL_CI_HOME': home}):
      self.assertEqual(self.output_root_of(self.engine_src), os.path.join(home, 'output'))

  def test_a_checkout_without_the_builder_file(self):
    probe = self.probe()
    probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertIn('the builder file is not read', report)
    self.assertNotIn('EXCEPTION', report)
    self.assertEqual(self.starts(), [])

  def test_a_builder_file_without_a_bazel_step(self):
    lay_builder(self.engine_src, BUILDER_TESTS[:2])
    probe = self.probe()
    probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertIn('has no test that runs flutter/build/bazel/bazel_ci.py', report)
    self.assertNotIn('EXCEPTION', report)
    self.assertEqual(self.starts(), [])


class TrialTest(StepsTestCase):
  """The labels on trial: their command, after the builder's steps, and their verdicts."""

  def test_the_trial_s_command_is_the_engine_step_s(self):
    engine_step = ['test', '--rbe', '-c', 'dbg', '//engine/a:suite', '//engine/b:tool']
    found = [
        ('Tests of the rules', ['test', '//build_defs:tests']),
        ('Bazel: the suites', engine_step),
        ('Bazel: more suites', ['test', '//engine/z:suite']),
    ]
    self.assertEqual(
        windows_probe.trial_parameters(found, ('//engine/c:new', '//engine/d:newer')), [
            'test', '--rbe', '-c', 'dbg', '--keep_going', '--show_result=2', '//engine/c:new',
            '//engine/d:newer'
        ]
    )
    # The trial's own options: after the step's, before the labels.
    self.assertEqual(
        windows_probe.trial_parameters(
            found, ('//engine/c:new',), ('--extra_toolchains=//engine/t:other', '--an=option')
        ), [
            'test', '--rbe', '-c', 'dbg', '--extra_toolchains=//engine/t:other', '--an=option',
            '--keep_going', '--show_result=1', '//engine/c:new'
        ]
    )

  def test_no_trial_without_labels_or_without_a_step_of_the_engine(self):
    found = [('Tests of the rules', ['test', '//build_defs:tests']),
             ('Bazel: the suites', ['test', '//engine/a:suite'])]
    self.assertIsNone(windows_probe.trial_parameters(found, ()))
    self.assertIsNone(windows_probe.trial_parameters(found[:1], ('//engine/c:new',)))
    self.assertIsNone(windows_probe.trial_parameters([], ('//engine/c:new',)))

  def test_a_label_s_verdict_is_its_last_line_of_the_summary(self):
    output = os.path.join(self.directory, 'trial.txt')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(
          'bazel_ci.py: bazelisk test --keep_going //engine/a:new //engine/b:new //engine/c:new\n'
          'ERROR: C:/b/BUILD.bazel:3:1: Linking engine/b/new.exe failed: //engine/b:new\n'
          'Target //engine/a:new up-to-date:\n'
          '  C:/b/out/engine/a/new.exe\n'
          'Target //engine/b:new failed to build\n'
          'Target //engine/e:library up-to-date (nothing to build)\n'
          'Target //engine/f:library up-to-date:\n'
          'Target //engine/g:library failed to build\n'
          '//engine/a:new                 FAILED in 3.0s\n'
          '//engine/a:new        (cached) PASSED in 1.4s\n'
          '  //engine/c:new               PASSED in 9.9s\n'
          '//engine/b:new                 FAILED TO BUILD\n'
          '//engine/a:newer               PASSED in 0.1s\n'
          '//engine/d:new\n'
          'Executed 1 out of 3 tests: 1 test passes, 1 fails to build.\n'
      )
    labels = (
        '//engine/a:new', '//engine/b:new', '//engine/c:new', '//engine/d:new',
        '//engine/e:library', '//engine/f:library', '//engine/g:library'
    )
    self.assertEqual(
        windows_probe.trial_verdicts(output, labels), [
            ('//engine/a:new', '(cached) PASSED in 1.4s'),
            ('//engine/b:new', 'FAILED TO BUILD'),
            ('//engine/c:new', 'PASSED in 9.9s'),
            ('//engine/d:new', 'no line of the output names it'),
            ('//engine/e:library', 'up-to-date (nothing to build)'),
            ('//engine/f:library', 'up-to-date'),
            ('//engine/g:library', 'failed to build'),
        ]
    )

  def test_the_verdicts_of_an_output_that_is_not_there(self):
    self.assertEqual(
        windows_probe.trial_verdicts(os.path.join(self.directory, 'none.txt'), ('//engine/a:new',)),
        [('//engine/a:new', 'no line of the output names it')]
    )

  def test_a_label_that_was_not_analysed_is_said_so(self):
    # Bazel's words under --keep_going for a target whose analysis failed --
    # here a repository it depends on that was not fetched; no line of the
    # summary and no `Target` line names such a label.
    warning = (
        "(08:05:28) WARNING: errors encountered while analyzing target '%s', "
        'it will not be built.\n'
    )
    output = os.path.join(self.directory, 'trial.txt')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(
          "(08:04:40) ERROR: no such package '@@angle//': gn_to_bazel failed:\n" +
          warning % '//engine/a:new' + 'Analysis failed\n' + warning % '//engine/b:new' +
          warning % '//engine/x:other' + 'Target //engine/c:library up-to-date:\n'
          '//engine/b:new                 PASSED in 0.7s\n'
      )
    labels = ('//engine/d:new', '//engine/a:new', '//engine/b:new', '//engine/c:library')
    self.assertEqual(
        windows_probe.trial_verdicts(output, labels),
        [
            ('//engine/d:new', 'no line of the output names it'),
            ('//engine/a:new', 'not analysed: errors in its analysis'),
            # A verdict of the summary counts before a warning.
            ('//engine/b:new', 'PASSED in 0.7s'),
            ('//engine/c:library', 'up-to-date'),
        ]
    )

  def test_a_label_the_platform_cannot_have_is_said_so(self):
    # Bazel's words under --keep_going for a label that is incompatible with
    # the platform built for (a Windows suite, on another host): the warning
    # of its analysis; that it is incompatible; the chain of dependencies,
    # whose lines begin with a label as a test's line of the summary does,
    # with the mark of a configuration where that line has its verdict; and
    # that it failed to build.
    incompatible = 'is incompatible and cannot be built, but was explicitly requested.'
    output = os.path.join(self.directory, 'trial.txt')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(
          "(13:09:56) WARNING: errors encountered while analyzing target '//engine/a:new', "
          'it will not be built.\n'
          'Target //engine/a:new %s\n'
          'Dependency chain:\n'
          '    //engine/a:new (5b86ce)\n'
          '    //engine/a:new_binary (5b86ce)   <-- target platform (@@platforms//host:host) '
          "didn't satisfy constraint @@platforms//:incompatible\n"
          '(13:09:56) INFO: Found 3 targets and 1 test target...\n'
          'Target //engine/a:new failed to build\n'
          'Target //engine/b:library failed to build\n'
          '//engine/c:new                 PASSED in 0.7s\n' % incompatible
      )
    labels = ('//engine/a:new', '//engine/b:library', '//engine/c:new')
    self.assertEqual(
        windows_probe.trial_verdicts(output, labels),
        [
            ('//engine/a:new', 'not built: incompatible with the platform built for'),
            # Of a label that Bazel does not call incompatible, its last word.
            ('//engine/b:library', 'failed to build'),
            ('//engine/c:new', 'PASSED in 0.7s'),
        ]
    )

  def test_the_trial_follows_the_builder_s_steps(self):
    engine = dict(BUILDER_TESTS[2], parameters=['test', '--rbe', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine, BUILDER_TESTS[3]])
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_SAYS', None)
    os.environ['WINDOWS_PROBE_TEST_SAYS'] = '//engine/c:new        PASSED in 0.2s'
    probe = self.probe()
    labels = ('//engine/c:new', '//engine/d:newer')
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', labels), \
         unittest.mock.patch.object(windows_probe, 'TRIAL_OPTIONS', ('--of=the_trial',)), \
         unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers:
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    # The builder's two steps as they are, then the trial: the first step's
    # words, the trial's own option, and the labels on trial for the step's.
    self.assertEqual([start['arguments'] for start in self.starts()], [
        ['test', '--rbe', '//engine/a:suite'],
        ['test', '//build_defs:tests'],
        [
            'test', '--rbe', '--of=the_trial', '--keep_going', '--show_result=2', '//engine/c:new',
            '//engine/d:newer'
        ],
    ])
    for start in self.starts():
      self.assertEqual(os.path.realpath(start['directory']), os.path.realpath(os.getcwd()))
      self.assertEqual(start['marker'], 'from the recipe')
    self.assertIn('trial of 2 label(s) no step of the builder names', report)
    self.assertIn('trial: with --of=the_trial\n', report)
    self.assertIn('-- trial: exit 0', report)
    self.assertIn('trial: //engine/c:new: PASSED in 0.2s', report)
    self.assertIn('trial: //engine/d:newer: no line of the output names it', report)
    ran = [(name.strip(), verdict) for name, verdict, _ in probe.results]
    self.assertEqual(ran[:3], [('step_1', 'exit 0'), ('step_2', 'exit 0'), ('trial', 'exit 0')])
    end_servers.assert_not_called()

  def test_the_workers_platform_is_hidden_in_what_the_trial_prints(self):
    image = 'docker://registry.test/an-image@sha256:0123456789abcdef'
    # A stand-in that says the image as the trial and nothing as a step.
    says_it_as_the_trial = (
        "import sys\nif '--keep_going' in sys.argv:\n  print('no worker for %s')\n" % image
    )
    engine = dict(BUILDER_TESTS[2], parameters=['test', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine], stand_in=says_it_as_the_trial)
    directory = os.path.join(self.engine_src, 'flutter', 'build', 'rbe')
    os.makedirs(directory)
    with open(os.path.join(directory, 'rewrapper-windows-x64.cfg'), 'w', encoding='utf-8') as cfg:
      cfg.write('platform=container-image=%s,OSFamily=Windows\n' % image)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)):
      probe.stage('steps', windows_probe.steps, probe)
    self.assertIn('| no worker for (not printed)', self.report())
    for name in os.listdir(self.logs):
      with open(os.path.join(self.logs, name), encoding='utf-8') as stream:
        text = stream.read()
      self.assertNotIn('registry.test', text, name)
      self.assertNotIn('0123456789abcdef', text, name)

  def test_a_trial_that_fails_is_lines_of_the_report(self):
    engine = dict(BUILDER_TESTS[2], parameters=['test', '--exit-with=3', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine])
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)):
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- trial: exit 3', report)
    self.assertIn('trial: //engine/c:new: no line of the output names it', report)
    self.assertEqual(probe.results[-1][:2], ('steps', 'done'))

  def test_no_trial_where_no_step_names_the_engine(self):
    lay_builder(self.engine_src, BUILDER_TESTS)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)):
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertNotIn('trial', report)
    self.assertEqual(len(self.starts()), 2)

  def test_a_trial_over_its_limit_and_the_servers_it_left(self):
    # A stand-in that ends at once as a step of the builder and never as the
    # trial.
    hangs_as_the_trial = (
        "import sys\nimport time\nif '--keep_going' in sys.argv:\n  time.sleep(300)\n"
    )
    engine = dict(BUILDER_TESTS[2], parameters=['test', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine], stand_in=hangs_as_the_trial)
    probe = self.probe()
    started = time.time()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)), \
         unittest.mock.patch.object(windows_probe, 'STEP_LIMIT_SECS', 5), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value='the root'), \
         unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers:
      probe.stage('steps', windows_probe.steps, probe)
    self.assertLess(time.time() - started, 60)
    report = self.report()
    self.assertIn('-- step_1: exit 0', report)
    self.assertIn('-- trial: TIMEOUT after 5 s', report)
    self.assertIsNotNone(probe.children[-1].poll())
    end_servers.assert_called_once_with(probe, 'the root')


def lay_table(engine_src, builds):
  """Puts a builds' table with a Windows host's `builds` into a checkout."""
  table = os.path.join(engine_src, 'flutter', 'build', 'bazel', 'builds.json')
  os.makedirs(os.path.dirname(table), exist_ok=True)
  with open(table, 'w', encoding='utf-8') as stream:
    json.dump({'builds': {'linux': [], 'mac': [], 'windows': builds}}, stream)


# The builder's own build as the table has it while the builder file gives
# it to GN: no install, and the suites of its run_tests.py types.
OWN_BUILD = {
    'file': 'windows_unopt.json',
    'name': 'ci\\host_debug_unopt',
    'gn': [
        '--target-dir', 'ci/host_debug_unopt', '--runtime-mode', 'debug', '--unoptimized', '--rbe'
    ],
    'config': 'windows_host_debug_unopt',
    'install': None,
    'tests': {
        'suite': '//engine/src/flutter/ci/builders:windows_host_debug_unopt_tests',
        'types': {
            'engine': ['//engine/a:suite', '//engine/b:suite'], 'font-subset': ['//engine/c:test']
        },
        'binaries': [],
        'scripts': [],
        'missing': [],
    },
}


class OwnBuildTest(StepsTestCase):
  """The builder's own build under Bazel: its command, when there is none, and its place."""

  def setUp(self):
    super().setUp()
    import bazel_ci  # pylint: disable=import-outside-toplevel
    # The probe is a Windows bot's script: what bazel_ci.py says of the host
    # is a Windows host's word here, on every host.
    windows = unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=True)
    windows.start()
    self.addCleanup(windows.stop)

  def parameters(self, realm=None):
    with self.realm(realm):
      return windows_probe.own_build_parameters(self.engine_src)

  @staticmethod
  def realm(name=None):
    """The LUCI realm the module is told of: none, unless a test names one."""
    import bazel_ci  # pylint: disable=import-outside-toplevel
    return unittest.mock.patch.object(bazel_ci, 'luci_realm', return_value=name)

  def test_the_command_is_run_tests_own_for_the_build(self):
    lay_table(self.engine_src, [OWN_BUILD])
    labels = ['//engine/a:suite', '//engine/b:suite', '//engine/c:test', windows_probe.EVERYTHING]
    # No presubmit: the build's configuration, the tests' strategy, no
    # links; then the trial's two, the types' suites and everything.
    self.assertEqual(
        self.parameters(), ([
            'test', '--rbe', '--config=windows_host_debug_unopt', '--strategy=TestRunner=local',
            '--experimental_convenience_symlinks=ignore', '--keep_going', '--show_result=4'
        ] + labels, labels)
    )
    # A presubmit: the recipe puts --no-lto after the build's flags, which
    # lack it, and tools/gn turns the optimization off.
    in_presubmit, _ = self.parameters('flutter:try')
    self.assertEqual(
        in_presubmit[2:4],
        ['--config=windows_host_debug_unopt', '--//engine/src/flutter/build/bazel:lto=false']
    )
    self.assertEqual(len(in_presubmit), len(self.parameters()[0]) + 1)
    # A build that says --no-lto itself gets no second word for it.
    lay_table(self.engine_src, [{**OWN_BUILD, 'gn': OWN_BUILD['gn'] + ['--no-lto']}])
    self.assertEqual(self.parameters('flutter:try'), self.parameters())

  def test_no_trial_without_the_build_or_what_it_needs(self):
    # No table at all.
    parameters, why = self.parameters()
    self.assertIsNone(parameters)
    self.assertIn('builds.json', why)
    cases = (
        ([], 'the table has 0 builds named ci\\host_debug_unopt'),
        ([OWN_BUILD, OWN_BUILD], 'the table has 2 builds named ci\\host_debug_unopt'),
        ([{**OWN_BUILD, 'name': 'ci\\host_debug'}], 'the table has 0 builds named'),
        ([{**OWN_BUILD, 'config': None}], 'has no configuration'),
        # The builder file has given the build to Bazel: the builder runs
        # all of this itself.
        ([{**OWN_BUILD, 'gn': OWN_BUILD['gn'][:-1] + ['--no-rbe', '--bazel', '--bazel-rbe']}],
         'is a Bazel build already'),
        # A type without suites in the table, and suites the table lacks.
        ([{**OWN_BUILD, 'tests': {**OWN_BUILD['tests'], 'types': {'engine': ['//engine/a:suite']}}}
         ], 'runs no font-subset tests under Bazel'),
        ([{**OWN_BUILD, 'tests': {**OWN_BUILD['tests'], 'missing': ['the engine type']}}],
         'not run, no Bazel test yet: the engine type'),
    )
    for builds, reason in cases:
      with self.subTest(reason):
        lay_table(self.engine_src, builds)
        parameters, why = self.parameters()
        self.assertIsNone(parameters)
        self.assertIn(reason, why)

  def test_the_own_build_follows_the_steps_and_the_trial(self):
    engine = dict(BUILDER_TESTS[2], parameters=['test', '--rbe', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine, BUILDER_TESTS[3]])
    lay_table(self.engine_src, [OWN_BUILD])
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_SAYS', None)
    os.environ['WINDOWS_PROBE_TEST_SAYS'] = (
        '//engine/b:suite        FAILED in 0.2s\nTarget %s up-to-date:' % windows_probe.EVERYTHING
    )
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/n:new',)), \
         unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers, self.realm():
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    starts = [start['arguments'] for start in self.starts()]
    self.assertEqual(len(starts), 4)
    self.assertEqual(starts[2][-1], '//engine/n:new')
    own, labels = self.parameters()
    self.assertEqual(starts[3], own)
    self.assertIn(
        'own build: ci\\host_debug_unopt under Bazel, as its builder would run it: 4 label(s)\n',
        report
    )
    self.assertIn(
        'own build: with --rbe --config=windows_host_debug_unopt '
        '--strategy=TestRunner=local --experimental_convenience_symlinks=ignore '
        '--keep_going --show_result=4\n', report
    )
    self.assertIn('-- own_build: exit 0', report)
    self.assertIn('own build: //engine/a:suite: no line of the output names it', report)
    self.assertIn('own build: //engine/b:suite: FAILED in 0.2s', report)
    self.assertIn('own build: %s: up-to-date' % labels[-1], report)
    ran = [name.strip() for name, _, _ in probe.results]
    self.assertEqual(ran[:4], ['step_1', 'step_2', 'trial', 'own_build'])
    end_servers.assert_not_called()

  def test_a_checkout_without_the_table_has_the_steps_and_no_more(self):
    lay_builder(self.engine_src, BUILDER_TESTS)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ()):
      probe.stage('steps', windows_probe.steps, probe)
    self.assertEqual(len(self.starts()), 2)
    self.assertIn('own build: not tried: ', self.report())
    self.assertNotIn('EXCEPTION', self.report())

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the files are the same on every host')
  def test_the_checked_in_build_is_gns_and_the_table_has_its_suites(self):
    # The table and the builder file of the checkout these tests are a
    # part of: the build is GN's still, so the stage tries it; its suites
    # are run_tests.py's engine type on a Windows host, 24 programs, and
    # the font subsetter's test; everything is the last label.
    engine_src = os.path.normpath(os.path.join(os.path.dirname(SCRIPT), '..', '..', '..'))
    if not os.path.isfile(os.path.join(engine_src, 'flutter', 'build', 'bazel', 'builds.json')):
      self.skipTest('no builds.json beside the module')
    with self.realm():
      parameters, labels = windows_probe.own_build_parameters(engine_src)
    self.assertIsNotNone(parameters, labels)
    self.assertEqual(parameters[:3], ['test', '--rbe', '--config=windows_host_debug_unopt'])
    self.assertEqual(len(labels), 26)
    self.assertEqual(len(set(labels)), 26)
    self.assertEqual(labels[-1], windows_probe.EVERYTHING)
    self.assertIn('//engine/src/flutter/shell/platform/windows:flutter_windows_unittests', labels)
    self.assertIn('//engine/src/flutter/tools/font_subset:font_subset_test', labels)
    with open(os.path.join(engine_src, *windows_probe.BUILDER_FILE.split('/')),
              encoding='utf-8') as stream:
      builder = json.load(stream)
    self.assertEqual(builder['name'], windows_probe.OWN_BUILD)
    self.assertNotIn('--bazel', builder['gn'])
    types = [
        test['parameters'][test['parameters'].index('--type') + 1]
        for test in builder['tests']
        if test.get('script') == 'flutter/testing/run_tests.py'
    ]
    self.assertEqual(types, [','.join(windows_probe.OWN_BUILD_TYPES)])


# The builder's own build as the table has it while the builder file gives
# it to GN, with the install the converter gives a build of everything: what
# tools/gn --bazel reads of a build (bazel_ci.match_build and
# write_build_directory).
OWN_BUILD_INSTALLED = {
    **OWN_BUILD,
    'build_directory': 'ci/host_debug_unopt',
    'unsupported': [],
    'install': '//engine/src/flutter/ci/builders:windows_host_debug_unopt',
    'ninja_targets': [],
    'ninja_targets_not_built': [],
}

# A stand-in for ninja over the directory. It records the directory and the
# two files it finds there, lays four files as an install would -- three of
# them under directories -- and one of ninja's own, says what an install
# says at its end, and ends with the status the test names.
INSTALL_STAND_IN = """import json
import os
import sys

directory = sys.argv[1]
with open(os.path.join(directory, 'bazel.json'), encoding='utf-8') as stream:
  description = json.load(stream)
with open(os.path.join(directory, 'build.ninja'), encoding='utf-8') as stream:
  ninja = stream.read()
with open(os.environ['WINDOWS_PROBE_TEST_RECORD'], 'a', encoding='utf-8') as record:
  found = {'directory': directory, 'description': description, 'ninja': ninja}
  record.write(json.dumps(found) + '\\n')
laid = {
    'flutter_windows.dll': 'a' * 10,
    'dart-sdk/bin/dart.exe': 'b' * 20,
    'dart-sdk/version': 'c',
    'gen/only_bazel.txt': 'd',
}
for path, text in laid.items():
  full = os.path.join(directory, *path.split('/'))
  os.makedirs(os.path.dirname(full), exist_ok=True)
  with open(full, 'w', encoding='utf-8') as stream:
    stream.write(text)
with open(os.path.join(directory, '.ninja_log'), 'w', encoding='utf-8') as stream:
  stream.write('# ninja log v6')
print('%d files into %s' % (len(laid), directory))
sys.exit(int(os.environ.get('WINDOWS_PROBE_TEST_INSTALL_STATUS', '0')))
"""


# New with the stage they test, and on a Windows machine a case is new as a
# file is: a Windows host skips these. The stage itself runs there, in the
# probe, where it can fail nothing; these would run in a step that can.
@unittest.skipIf(
    windows_probe.IS_WINDOWS, 'the stage runs on a Windows machine before its tests do'
)
class OwnInstallTest(StepsTestCase):
  """The install of the builder's own build: how it is found, where it is laid, what is said."""

  INSTALL = '//engine/src/flutter/ci/builders:windows_host_debug_unopt'
  LTO_OFF = '--//engine/src/flutter/build/bazel:lto=false'

  def setUp(self):
    super().setUp()
    import bazel_ci  # pylint: disable=import-outside-toplevel
    # The probe is a Windows bot's script: what bazel_ci.py says of the host
    # is a Windows host's word here, on every host. No server is shut down
    # for a test.
    windows = unittest.mock.patch.object(bazel_ci, 'on_windows', return_value=True)
    windows.start()
    self.addCleanup(windows.stop)
    shutdown = unittest.mock.patch.object(bazel_ci, 'end_server', return_value=None)
    self.end_server = shutdown.start()
    self.addCleanup(shutdown.stop)
    # A checkout has bazelisk where DEPS puts it.
    bazelisk = os.path.join(self.engine_src, 'flutter', 'third_party', 'bazelisk', 'bazelisk')
    os.makedirs(os.path.dirname(bazelisk))
    with open(bazelisk, 'w', encoding='utf-8') as stream:
      stream.write('no program')
    self.stand_in = os.path.join(self.directory, 'ninja_stand_in.py')
    with open(self.stand_in, 'w', encoding='utf-8') as stream:
      stream.write(INSTALL_STAND_IN)
    self.of_gn = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')

  @staticmethod
  def realm(name=None):
    """The LUCI realm the module is told of: none, unless a test names one."""
    import bazel_ci  # pylint: disable=import-outside-toplevel
    return unittest.mock.patch.object(bazel_ci, 'luci_realm', return_value=name)

  def lay_gn(self, files):
    """GN's build directory with `files`, texts by their paths."""
    for path, text in files.items():
      full = os.path.join(self.of_gn, *path.split('/'))
      os.makedirs(os.path.dirname(full), exist_ok=True)
      with open(full, 'w', encoding='utf-8') as stream:
        stream.write(text)

  def stage(self, realm=None, ninja="the checkout's ninja"):
    """Runs the stage with the stand-in for ninja's command; the probe."""
    probe = self.probe()
    command = lambda _, directory: [sys.executable, self.stand_in, directory]
    with unittest.mock.patch.object(windows_probe, 'own_install_command', side_effect=command), \
         unittest.mock.patch.object(windows_probe, 'find_ninja', return_value=ninja), \
         self.realm(realm):
      probe.stage('install', windows_probe.own_install, probe, 'ci/host_debug_unopt')
    return probe

  def kept(self, name):
    """A file the stage kept in the logs directory, or None."""
    try:
      with open(os.path.join(self.logs, windows_probe.PREFIX + name), encoding='utf-8') as stream:
        return stream.read()
    except OSError:
      return None

  def test_the_build_is_found_by_the_builder_s_flags(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    # No presubmit: the file's flags as they are, and no option of the match.
    with self.realm():
      build, flags = windows_probe.own_install_build(self.engine_src)
    self.assertEqual(flags, OWN_BUILD['gn'])
    self.assertEqual(build['install'], self.INSTALL)
    self.assertEqual(build['config'], 'windows_host_debug_unopt')
    self.assertEqual(build['options'], [])
    # A presubmit: the recipe puts --no-lto after the flags, which lack it,
    # and tools/gn's match turns the optimization off.
    with self.realm('flutter:try'):
      build, flags = windows_probe.own_install_build(self.engine_src)
    self.assertEqual(flags, OWN_BUILD['gn'] + ['--no-lto'])
    self.assertEqual(build['options'], [self.LTO_OFF])
    # A build that says --no-lto itself is found by its flags as they are.
    lay_table(self.engine_src, [{**OWN_BUILD_INSTALLED, 'gn': OWN_BUILD['gn'] + ['--no-lto']}])
    with self.realm('flutter:try'):
      build, flags = windows_probe.own_install_build(self.engine_src)
    self.assertEqual(flags, OWN_BUILD['gn'] + ['--no-lto'])
    self.assertEqual(build['options'], [])

  def test_no_install_without_the_build_or_what_tools_gn_needs(self):
    # No table at all.
    with self.realm():
      build, why = windows_probe.own_install_build(self.engine_src)
    self.assertIsNone(build)
    self.assertIn('builds.json', why)
    bazels = OWN_BUILD['gn'][:-1] + ['--no-rbe', '--bazel', '--bazel-rbe']
    cases = (
        ([], 'the table has 0 builds named ci\\host_debug_unopt'),
        ([OWN_BUILD_INSTALLED, OWN_BUILD_INSTALLED], 'the table has 2 builds named'),
        # The builder file has given the build to Bazel: the builder lays
        # the install itself.
        ([{**OWN_BUILD_INSTALLED, 'gn': bazels}], 'is a Bazel build already'),
        # What tools/gn --bazel refuses: a build without an install -- the
        # table before the converter gave this build one -- or without a
        # configuration.
        ([{**OWN_BUILD_INSTALLED, 'install': None}], 'has no install target'),
        ([{**OWN_BUILD_INSTALLED, 'config': None,
           'unsupported': ['--fancy']}], 'has no Bazel configuration: --fancy'),
    )
    for builds, reason in cases:
      with self.subTest(reason):
        lay_table(self.engine_src, builds)
        with self.realm():
          build, why = windows_probe.own_install_build(self.engine_src)
        self.assertIsNone(build)
        self.assertIn(reason, why)
        self.stage()
        self.assertIn('own install: not tried: ', self.report())
        self.assertNotIn('EXCEPTION', self.report())
    self.assertEqual(self.starts(), [])

  def test_ninja_runs_over_the_directory_and_names_no_target(self):
    self.assertEqual(
        windows_probe.own_install_command('ninja.exe', 'a directory'),
        ['ninja.exe', '-C', 'a directory']
    )

  def test_no_install_without_ninja(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    self.stage(ninja=None)
    self.assertIn('own install: not tried: no ninja in the checkout or on PATH\n', self.report())
    self.assertEqual(self.starts(), [])

  def test_the_install_is_laid_apart_and_held_against_gns(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    # GN's directory: two of the install's paths, one of them with the
    # install's size, and a file the install does not lay.
    self.lay_gn({
        'flutter_windows.dll': 'g' * 10, 'dart-sdk/bin/dart.exe': 'g' * 21, 'args.gn': 'x'
    })
    before, _ = windows_probe.tree_files(self.of_gn)
    probe = self.stage('flutter:try')
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'own install: %s, the install of ci\\host_debug_unopt, into a directory of the '
        "probe's\n" % self.INSTALL, report
    )
    self.assertIn(
        'own install: found as tools/gn --bazel finds it, by the flags --target-dir '
        'ci/host_debug_unopt --runtime-mode debug --unoptimized --rbe --no-lto\n', report
    )
    self.assertIn('own install: with %s\n' % self.LTO_OFF, report)
    self.assertIn('own install: the directory has build.ninja, bazel.json\n', report)
    self.assertIn('-- own_install: exit 0', report)
    self.assertIn('own install: exit 0\n', report)
    self.assertIn("own install: the install's own count: 4 file(s)\n", report)
    # ninja's own log is no file of the install.
    self.assertIn('own install: 4 file(s) laid, 0.0 MB in all; 0 link(s)\n', report)
    whole = len(self.of_gn) + 1 + len('dart-sdk/bin/dart.exe')
    self.assertIn(
        'own install: the longest path below the directory has 21 characters, %d in the '
        "builder's own out/ci/host_debug_unopt\n" % whole, report
    )
    self.assertIn('   the longest: dart-sdk/bin/dart.exe\n', report)
    self.assertIn(
        "own install: 2 of the 4 path(s) are in GN's out/ci/host_debug_unopt too, 1 of them "
        "with GN's size; 2 are not there\n", report
    )
    self.assertIn("   not in GN's: dart-sdk/version\n   not in GN's: gen/only_bazel.txt\n", report)
    self.assertEqual(
        self.kept('own_install_not_in_gn.txt'), 'dart-sdk/version\ngen/only_bazel.txt\n'
    )
    self.assertEqual(
        self.kept('own_install_laid.txt').splitlines(), [
            '          20 dart-sdk/bin/dart.exe', '           1 dart-sdk/version',
            '          10 flutter_windows.dll', '           1 gen/only_bazel.txt'
        ]
    )
    # The directory was the probe's own, written as tools/gn --bazel writes
    # one: the build's configuration and install, the match's option, the
    # workers for a build whose file says --rbe, and ninja's one edge.
    starts = self.starts()
    self.assertEqual(len(starts), 1)
    directory = starts[0]['directory']
    self.assertEqual(directory, os.path.join(probe.scratch, 'own', 'out', 'ci', 'host_debug_unopt'))
    description = starts[0]['description']
    self.assertEqual(description['install'], self.INSTALL)
    self.assertEqual(description['config'], 'windows_host_debug_unopt')
    self.assertEqual(description['options'], [self.LTO_OFF])
    self.assertEqual(description['out_dir'], directory)
    self.assertIn('--config=rbe_win', description['build_options'])
    self.assertIn('build bazel_install.stamp: bazel_install\n', starts[0]['ninja'])
    self.assertIn('default bazel_install.stamp\n', starts[0]['ninja'])
    # It is removed again, and GN's directory is as it was.
    self.assertIn('own install: the directory is removed again\n', report)
    self.assertFalse(os.path.lexists(os.path.join(probe.scratch, 'own')))
    self.assertEqual(windows_probe.tree_files(self.of_gn)[0], before)
    # A build that ended has shut its own server down; the stage asks all
    # the same, as it must after one that was cut off.
    self.end_server.assert_called_once()
    self.assertEqual(self.end_server.call_args[0][0]['out_dir'], directory)

  def test_an_install_that_fails_is_lines_of_the_report(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_INSTALL_STATUS', None)
    os.environ['WINDOWS_PROBE_TEST_INSTALL_STATUS'] = '1'
    probe = self.stage()
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- own_install: exit 1', report)
    self.assertIn('own install: exit 1\n', report)
    # What it laid before it failed is counted all the same; GN's directory
    # is not there, here.
    self.assertIn('own install: 4 file(s) laid', report)
    self.assertIn(
        "own install: GN's out/ci/host_debug_unopt is not there: the paths are held against "
        'nothing\n', report
    )
    self.assertIn('own install: the directory is removed again\n', report)
    self.assertFalse(os.path.lexists(os.path.join(probe.scratch, 'own')))
    self.assertEqual([name.strip() for name, _, _ in probe.results], ['own_install', 'install'])

  def test_a_path_too_long_for_the_builder_s_directory_is_said(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    whole = len(self.of_gn) + 1 + len('dart-sdk/bin/dart.exe')
    with unittest.mock.patch.object(windows_probe, 'OWN_INSTALL_LONGEST_PATH', whole - 1):
      self.stage()
    self.assertIn(
        "%d in the builder's own out/ci/host_debug_unopt: MORE THAN %d\n" % (whole, whole - 1),
        self.report()
    )
    # A path of exactly that length is one Windows takes.
    with unittest.mock.patch.object(windows_probe, 'OWN_INSTALL_LONGEST_PATH', whole):
      self.stage()
    self.assertIn("%d in the builder's own out/ci/host_debug_unopt\n" % whole, self.report())
    self.assertNotIn('MORE THAN', self.report())

  def test_more_paths_than_the_report_names(self):
    lay_table(self.engine_src, [OWN_BUILD_INSTALLED])
    self.lay_gn({'args.gn': 'x'})
    with unittest.mock.patch.object(windows_probe, 'OWN_INSTALL_SHOWN', 3):
      self.stage()
    report = self.report()
    self.assertIn('4 are not there\n', report)
    self.assertEqual(report.count("   not in GN's: "), 3)
    self.assertIn('   ... and 1 more\n', report)
    self.assertEqual(len(self.kept('own_install_not_in_gn.txt').splitlines()), 4)

  def test_the_files_of_a_tree_and_its_links(self):
    root = os.path.join(self.directory, 'tree')
    os.makedirs(os.path.join(root, 'a', 'b'))
    os.makedirs(os.path.join(root, 'empty'))
    for path, text in (('top.txt', '12345'), (os.path.join('a', 'b', 'deep.txt'), '1')):
      with open(os.path.join(root, path), 'w', encoding='utf-8') as stream:
        stream.write(text)
    self.assertEqual(windows_probe.tree_files(root), ({'a/b/deep.txt': 1, 'top.txt': 5}, []))
    self.assertEqual(windows_probe.tree_files(os.path.join(root, 'none')), ({}, []))
    try:
      os.symlink(os.path.join(root, 'a'), os.path.join(root, 'to_a'), target_is_directory=True)
    except (OSError, NotImplementedError):
      self.skipTest('this machine makes no symbolic link')
    # A link is named, and what is behind it is not listed a second time.
    self.assertEqual(windows_probe.tree_files(root), ({'a/b/deep.txt': 1, 'top.txt': 5}, ['to_a']))

  def test_paths_held_against_a_directory(self):
    self.lay_gn({'same.txt': 'abc', 'other_size.txt': 'abcd', 'd/in.txt': 'x'})
    laid = {'same.txt': 3, 'other_size.txt': 3, 'd/in.txt': 1, 'd/not.txt': 1, 'not.txt': 0}
    self.assertEqual(
        windows_probe.held_against_directory(laid, self.of_gn),
        (['d/in.txt', 'other_size.txt', 'same.txt'], ['d/in.txt', 'same.txt'
                                                     ], ['d/not.txt', 'not.txt'])
    )

  def test_an_install_s_count_is_its_last(self):
    output = os.path.join(self.directory, 'output.txt')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write('3 files into a\nnot 9 files into b\n12 files into c\n')
    self.assertEqual(windows_probe.installed_count(output), 12)
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write('nothing of the kind\n')
    self.assertIsNone(windows_probe.installed_count(output))
    self.assertIsNone(windows_probe.installed_count(os.path.join(self.directory, 'none.txt')))

  def test_the_directory_s_own_files_are_bazel_ci_s_and_ninja_s(self):
    import bazel_ci  # pylint: disable=import-outside-toplevel
    self.assertEqual(
        windows_probe.OWN_INSTALL_OWN_FILES,
        (bazel_ci.NINJA_FILE, bazel_ci.BAZEL_JSON, bazel_ci.STAMP, '.ninja_log', '.ninja_deps')
    )

  def test_the_checked_in_build_has_its_install_while_it_is_gns(self):
    # The table of the checkout these tests are a part of: the build is
    # GN's still and has the install of everything, so the stage lays it;
    # in a presubmit with the optimization off, as the build's own flags
    # do not say.
    engine_src = os.path.normpath(os.path.join(os.path.dirname(SCRIPT), '..', '..', '..'))
    if not os.path.isfile(os.path.join(engine_src, 'flutter', 'build', 'bazel', 'builds.json')):
      self.skipTest('no builds.json beside the module')
    with self.realm('flutter:try'):
      build, flags = windows_probe.own_install_build(engine_src)
    self.assertIsNotNone(build, flags)
    self.assertEqual(build['install'], self.INSTALL)
    self.assertEqual(build['config'], 'windows_host_debug_unopt')
    self.assertEqual(build['build_directory'], 'ci/host_debug_unopt')
    self.assertEqual(build['ninja_targets'], [])
    self.assertEqual(build['options'], [self.LTO_OFF])
    self.assertEqual(flags[-2:], ['--rbe', '--no-lto'])


class TestLogsTestCase(StepsTestCase):
  """Tests of what is read from the logs of the tests under an output root."""

  def setUp(self):
    super().setUp()
    self.root = os.path.join(self.directory, 'output')

  def lay_log(self, configuration, label, text):
    """The log of a label's test under the output root, as Bazel keeps it."""
    package, _, name = label.lstrip('/').partition(':')
    directory = os.path.join(
        self.root, 'base', 'execroot', '_main', 'bazel-out', configuration, 'testlogs',
        *package.split('/'), name
    )
    os.makedirs(directory)
    with open(os.path.join(directory, 'test.log'), 'w', encoding='utf-8', newline='') as stream:
      stream.write(text)


class LauncherNotesTest(TestLogsTestCase):
  """What the suites' launcher said, read from the logs of the tests under an output root."""

  SAID = 'gtest_parallel_run.py: C:\\a\\long\\path is 277 characters long; run from a link.'

  def test_the_launcher_s_lines_of_the_tests_logs(self):
    other = self.SAID.replace('277', '283')
    self.lay_log('x64_windows-dbg', '//engine/a:linked', 'a line\n%s\n[1/2] A.B\n' % self.SAID)
    self.lay_log('x64_windows-fastbuild', '//engine/a:linked', other + '\n')
    # A suite that ran where it was, whose own output has the words.
    self.lay_log('x64_windows-dbg', '//engine/b/c:stayed', '[1/2] A.B\n  ' + self.SAID + '\n')
    # A test nobody asks about.
    self.lay_log('x64_windows-dbg', '//engine/a:linked_too', self.SAID + '\n')
    labels = ('//engine/b/c:stayed', '//engine/a:linked', '//engine/d:not_run', '//build:tests')
    self.assertEqual(
        windows_probe.launcher_notes(self.root, labels), [
            ('//engine/a:linked', 'x64_windows-dbg', self.SAID),
            ('//engine/a:linked', 'x64_windows-fastbuild', other),
        ]
    )

  def test_only_the_beginning_of_a_log_is_read(self):
    self.lay_log('x64_windows-dbg', '//engine/a:late', 'a line of the suite\n' * 2000 + self.SAID)
    self.assertEqual(windows_probe.launcher_notes(self.root, ('//engine/a:late',)), [])

  def test_no_notes_where_there_is_no_log(self):
    self.assertEqual(windows_probe.launcher_notes(self.root, ('//engine/a:linked',)), [])

  def test_the_stage_reports_them_after_the_trial(self):
    engine = dict(BUILDER_TESTS[2], parameters=['test', '--rbe', '//engine/a:suite'])
    lay_builder(self.engine_src, [engine, BUILDER_TESTS[3]])
    self.lay_log('x64_windows-dbg', '//engine/a:suite', self.SAID + '\n')
    self.lay_log('x64_windows-dbg', '//engine/c:new', self.SAID.replace('277', '283') + '\n')
    self.lay_log('x64_windows-dbg', '//engine/e:other', self.SAID + '\n')
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=self.root), \
         unittest.mock.patch.object(windows_probe, 'end_servers') as end_servers:
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    # Of the steps' labels and of the trial's, and of no other test.
    of_step = 'launcher: //engine/a:suite (x64_windows-dbg): ' + self.SAID
    of_trial = 'launcher: //engine/c:new (x64_windows-dbg): ' + self.SAID.replace('277', '283')
    self.assertIn(of_step, report)
    self.assertIn(of_trial, report)
    self.assertEqual(report.count('\nlauncher: '), 2)
    self.assertLess(report.index('trial: //engine/c:new: '), report.index(of_step))
    # No step was ended at its limit: no server is looked for.
    end_servers.assert_not_called()

  def test_the_stage_reports_none_without_an_output_root(self):
    lay_builder(self.engine_src, BUILDER_TESTS)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'launcher_notes') as notes, \
         unittest.mock.patch.object(windows_probe, 'suite_counts') as counts:
      probe.stage('steps', windows_probe.steps, probe)
    self.assertNotIn('EXCEPTION', self.report())
    notes.assert_not_called()
    counts.assert_not_called()


def parallel_log(ended, total):
  """A suite's log under gtest-parallel, with the line ends a Windows machine's has."""
  lines = ['Executing tests from //engine/a:suite', '-' * 20, '[0/%d] Running tests...' % total]
  lines += ['[%d/%d] Suite.Test%d (%d ms)' % (n, total, n, n) for n in range(1, ended + 1)]
  return '\r\r\n'.join(lines) + '\r\r\n'


class SuiteCountsTest(TestLogsTestCase):
  """How many tests a log says ran, read from the logs of the tests under an output root."""

  def test_the_launcher_s_last_number_is_a_suite_s_count(self):
    self.lay_log('x64_windows-dbg', '//engine/a:suite', parallel_log(92, 92))
    # A run that did not come to its end.
    self.lay_log('x64_windows-fastbuild', '//engine/a:suite', parallel_log(3, 4))
    self.assertEqual(
        windows_probe.suite_counts(self.root, ('//engine/a:suite',)), [
            ('//engine/a:suite', 'x64_windows-dbg', '92 of 92 tests ended (gtest-parallel)'),
            ('//engine/a:suite', 'x64_windows-fastbuild', '3 of 4 tests ended (gtest-parallel)'),
        ]
    )

  def test_google_test_s_own_count_where_no_launcher_counts(self):
    text = (
        '[==========] Running 14 tests from 3 test suites.\n[ RUN      ] A.B\n'
        '[       OK ] A.B (0 ms)\n[==========] 14 tests from 3 test suites ran. (12 ms total)\n'
        '[  PASSED  ] 14 tests.\n'
    )
    self.lay_log('x64_windows-dbg', '//engine/a:alone', text)
    self.lay_log(
        'x64_windows-dbg', '//engine/a:one',
        '[==========] 1 test from 1 test suite ran. (0 ms total)\n'
    )
    self.assertEqual(
        windows_probe.suite_counts(self.root, ('//engine/a:alone', '//engine/a:one')), [
            ('//engine/a:alone', 'x64_windows-dbg', '14 test(s) ran (Google Test)'),
            ('//engine/a:one', 'x64_windows-dbg', '1 test(s) ran (Google Test)'),
        ]
    )

  def test_the_launcher_s_count_before_a_failed_test_s_own(self):
    # Under the launcher a test that fails prints Google Test's count of itself.
    own = '[==========] 1 test from 1 test suite ran. (5 ms total)'
    text = parallel_log(8, 8) + 'FAILED TESTS (1/8):\r\r\n' + own + '\r\r\n'
    self.lay_log('x64_windows-dbg', '//engine/a:suite', text)
    self.assertEqual(
        windows_probe.suite_counts(self.root, ('//engine/a:suite',)),
        [('//engine/a:suite', 'x64_windows-dbg', '8 of 8 tests ended (gtest-parallel)')]
    )

  def test_a_number_inside_a_line_is_no_count(self):
    # A program that is its own test: only a line that begins so is the launcher's.
    self.lay_log(
        'x64_windows-dbg', '//engine/a:program', 'ready\n  [3/4] of the way\nstep [1/2] done\n'
    )
    self.assertEqual(
        windows_probe.suite_counts(self.root, ('//engine/a:program',)),
        [('//engine/a:program', 'x64_windows-dbg', windows_probe.NO_COUNT)]
    )

  def test_no_count_where_there_is_no_log(self):
    self.lay_log('x64_windows-dbg', '//engine/a:other', parallel_log(2, 2))
    self.assertEqual(
        windows_probe.suite_counts(self.root, ('//engine/a:suite', '//build:tests')), []
    )

  def test_the_stage_reports_them_after_the_launcher_s_lines(self):
    engine = dict(
        BUILDER_TESTS[2], parameters=['test', '--rbe', '//engine/a:suite', '//engine/b:tool']
    )
    lay_builder(self.engine_src, [engine, BUILDER_TESTS[3]])
    said = LauncherNotesTest.SAID
    self.lay_log('x64_windows-dbg', '//engine/a:suite', said + '\n' + parallel_log(6, 6))
    self.lay_log('x64_windows-dbg', '//engine/c:new', 'a program that is its own test\n')
    self.lay_log('x64_windows-dbg', '//engine/e:other', parallel_log(2, 2))
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'TRIAL_LABELS', ('//engine/c:new',)), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=self.root), \
         unittest.mock.patch.object(windows_probe, 'end_servers'):
      probe.stage('steps', windows_probe.steps, probe)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    of_step = 'ran: //engine/a:suite (x64_windows-dbg): 6 of 6 tests ended (gtest-parallel)'
    of_trial = 'ran: //engine/c:new (x64_windows-dbg): ' + windows_probe.NO_COUNT
    self.assertIn(of_step, report)
    self.assertIn(of_trial, report)
    # Of the steps' tests and of the trial's, and of no other; a label that was built has none.
    self.assertEqual(report.count('\nran: '), 2)
    self.assertLess(report.index('launcher: //engine/a:suite '), report.index(of_step))


# llvm-readobj's listing of a DLL's resources (`--coff-resources`), in the
# form the clang package's program prints it of SwiftShader's driver, with
# a few bytes for each of the two resources: a dialog's, which hold the bar
# the listing sets its text column off with, and the version's, whose
# description names the bits where the test puts them.
READOBJ_LISTING = """
File: C:\\b\\out\\vk_swiftshader.dll
Format: COFF-x86-64
Arch: x86_64
AddressSize: 64bit
Resources [
  Total Number of Resources: 2
  Base Table Address: 0xF33A00

  Number of String Entries: 0
  Number of ID Entries: 2
  Type: DIALOG (ID 5) [
    Table Offset: 0x20
    Number of String Entries: 0
    Number of ID Entries: 1
    Name: (ID 101) [
      Table Offset: 0x50
      Number of String Entries: 0
      Number of ID Entries: 1
      Language: (ID 1033) [
        Entry Offset: 0x80
        Time/Date Stamp: 1970-01-01 00:00:00 (0x0)
        Major Version: 0
        Minor Version: 0
        Characteristics: 0
        Data [
          DataRVA: 0xF4D3E0
          DataSize: 24
          Codepage: 0
          Reserved: 0
          Data (
            0000: 43006100 6E006300 65006C00 00000000  |C.a.n.c.e.l.....|
            0010: 7C007C00 4F004B00                    ||.|.O.K.|
          )
        ]
      ]
    ]
  ]
  Type: VERSIONINFO (ID 16) [
    Table Offset: 0x38
    Number of String Entries: 0
    Number of ID Entries: 1
    Name: (ID 1) [
      Table Offset: 0x68
      Number of String Entries: 0
      Number of ID Entries: 1
      Language: (ID 1033) [
        Entry Offset: 0x90
        Time/Date Stamp: 1970-01-01 00:00:00 (0x0)
        Major Version: 0
        Minor Version: 0
        Characteristics: 0
        Data [
          DataRVA: 0xF4D0A0
          DataSize: 36
          Codepage: 0
          Reserved: 0
          Data (
            0000: 53007700 69006600 74005300 68006100  |S.w.i.f.t.S.h.a.|
            0010: 64006500 72002000 HEXBITS 2D006200  |d.e.r. .TXTB-.b.|
            0020: 69007400                             |i.t.|
          )
        ]
      ]
    ]
  ]
]
"""

# The listing of a DLL whose description says `32-bit`, and of one that says
# `64-bit`.
LISTING_32 = READOBJ_LISTING.replace('HEXBITS', '33003200').replace('TXTB', '3.2.')
LISTING_64 = READOBJ_LISTING.replace('HEXBITS', '36003400').replace('TXTB', '6.4.')

DIALOG = ('DIALOG (ID 5)', '(ID 101)', '(ID 1033)', 'Cancel\0\0||OK'.encode('utf-16-le'))


def version(bits):
  """The version resource of the listings above, by the bits its description names."""
  text = 'SwiftShader %d-bit' % bits
  return ('VERSIONINFO (ID 16)', '(ID 1)', '(ID 1033)', text.encode('utf-16-le'))


def lay_file(path, size=3):
  """A file of `size` bytes at `path`; the path."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with open(path, 'wb') as stream:
    stream.write(b'x' * size)
  return path


class ResourcesTest(ProbeTestCase):
  """A DLL's resources as GN built it and as Bazel's steps did, read and set side by side."""

  DLL = 'vk_swiftshader.dll'
  PLACE = ('engine', 'src', 'flutter', 'shell', 'gpu')

  def setUp(self):
    super().setUp()
    self.root = os.path.join(self.directory, 'output')
    self.gn_dll = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt', self.DLL)
    self.readobj = os.path.join(
        self.engine_src, 'flutter', 'buildtools', windows_probe.PREBUILT_HOST, 'clang', 'bin',
        'llvm-readobj' + windows_probe.EXE
    )
    # The stage is tried with one DLL; the script's own list is held as it
    # is (test_the_dlls_whose_resources_are_read), and two DLLs are tried
    # where a test lists two.
    self.listed = windows_probe.RESOURCE_DLLS
    one = unittest.mock.patch.object(windows_probe, 'RESOURCE_DLLS', (self.place(self.DLL),))
    one.start()
    self.addCleanup(one.stop)

  def place(self, dll):
    """A DLL as the script lists it: its name, and its place beside the suite."""
    return (dll, '/'.join(self.PLACE + (dll,)))

  def built(self, configuration, name=None, base='base'):
    """The path of a file beside the suite, under a configuration of Bazel's output."""
    return os.path.join(
        self.root, base, 'execroot', '_main', 'bazel-out', configuration, 'bin', *self.PLACE,
        name or self.DLL
    )

  def stage(self, listings, verdicts=None):
    """Runs the stage with `listings` for llvm-readobj's output, by the file listed; the starts."""
    probe = self.probe()
    starts = []

    def run(name, command, limit, **options):
      starts.append((name, command, limit, options))
      output = os.path.join(self.logs, windows_probe.PREFIX + name + '.txt')
      with open(output, 'w', encoding='utf-8') as stream:
        stream.write(listings.get(command[-1], ''))
      return (verdicts or {}).get(command[-1], 'exit 0'), output

    with unittest.mock.patch.object(probe, 'run', side_effect=run), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=self.root):
      probe.stage('resources', windows_probe.dll_resources, probe, 'ci/host_debug_unopt')
    return starts

  def test_the_copies_of_a_dll(self):
    debug = lay_file(self.built('x64_windows-dbg'))
    fast = lay_file(self.built('x64_windows-fastbuild'))
    # Files that are not the DLL's copies beside the suite: another name
    # there, and the DLL's name one directory up.
    lay_file(self.built('x64_windows-dbg', 'vk_swiftshader_icd.json'))
    lay_file(os.path.join(os.path.dirname(os.path.dirname(debug)), self.DLL))
    # GN's is named whether it is there or not; either slash in the variant.
    for variant in ('ci/host_debug_unopt', 'ci\\host_debug_unopt'):
      self.assertEqual(
          windows_probe.resource_files(self.engine_src, variant, self.root), [
              (self.DLL, 'gn', self.gn_dll),
              (self.DLL, 'x64_windows-dbg', debug),
              (self.DLL, 'x64_windows-fastbuild', fast),
          ]
      )
    # Without an output root, or with nothing built: GN's alone.
    for root in (None, '', os.path.join(self.directory, 'no_output')):
      self.assertEqual(
          windows_probe.resource_files(self.engine_src, 'ci/host_debug_unopt', root),
          [(self.DLL, 'gn', self.gn_dll)]
      )

  def test_the_dlls_whose_resources_are_read(self):
    # The port's DLLs with a resource script, each beside the suite of the
    # Vulkan surface: SwiftShader's driver and the Khronos loader.
    self.assertEqual(self.listed, (self.place(self.DLL), self.place('vulkan-1.dll')))

  def test_each_dll_is_held_against_gn_s_copy_of_it(self):
    loader = 'vulkan-1.dll'
    lay_file(self.gn_dll)
    gn_loader = lay_file(os.path.join(os.path.dirname(self.gn_dll), loader))
    driver = lay_file(self.built('x64_windows-dbg'))
    built_loader = lay_file(self.built('x64_windows-dbg', loader))
    both = (self.place(self.DLL), self.place(loader))
    with unittest.mock.patch.object(windows_probe, 'RESOURCE_DLLS', both):
      starts = self.stage({
          self.gn_dll: LISTING_32,
          driver: LISTING_32,
          gn_loader: LISTING_64,
          built_loader: LISTING_32,
      })
    self.assertEqual([start[0] for start in starts], [
        'resources_vk_swiftshader.dll_gn',
        'resources_vk_swiftshader.dll_x64_windows-dbg',
        'resources_vulkan-1.dll_gn',
        'resources_vulkan-1.dll_x64_windows-dbg',
    ])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    # The driver's copy is GN's driver's; the loader's is not GN's loader's,
    # though it is the same as GN's driver's.
    self.assertIn(
        "resources: vk_swiftshader.dll (x64_windows-dbg): the 2 resource(s) of GN's, "
        'byte for byte\n', report
    )
    self.assertIn("resources: vulkan-1.dll (x64_windows-dbg) against GN's: VERSIONINFO ", report)
    self.assertNotIn('resources: vulkan-1.dll (x64_windows-dbg): the 2 resource(s)', report)

  def test_the_resources_of_a_listing(self):
    self.assertEqual(windows_probe.resource_entries(LISTING_32), [DIALOG, version(32)])
    self.assertEqual(windows_probe.resource_entries(LISTING_64), [DIALOG, version(64)])
    # The listing of a Windows machine: its line ends.
    self.assertEqual(
        windows_probe.resource_entries(LISTING_32.replace('\n', '\r\n')),
        [DIALOG, version(32)]
    )
    # A line among a resource's bytes that is none of them is passed over.
    marked = LISTING_32.replace('  0010: 7C007C00', '  a note: not bytes\n  0010: 7C007C00')
    self.assertNotEqual(marked, LISTING_32)
    self.assertEqual(windows_probe.resource_entries(marked), [DIALOG, version(32)])

  def test_a_listing_without_resources(self):
    said = "llvm-readobj: error: 'C:\\b\\out\\vk_swiftshader.dll': No such file or directory\n"
    for text in ('', said, 'Format: COFF-x86-64\nResources [\n  Total Number of Resources: 0\n]\n'):
      self.assertEqual(windows_probe.resource_entries(text), [])
    # A listing that ends inside a resource's bytes has not that resource.
    cut = LISTING_32[:LISTING_32.index('0020: 69007400')]
    self.assertEqual(windows_probe.resource_entries(cut), [DIALOG])

  def test_the_texts_of_a_resource(self):
    self.assertEqual(windows_probe.resource_texts(DIALOG[3]), ['Cancel', '||OK'])
    self.assertEqual(windows_probe.resource_texts(version(32)[3]), ['SwiftShader 32-bit'])
    # A byte left over, bytes that are no text, and none at all.
    self.assertEqual(windows_probe.resource_texts(version(64)[3] + b'A'), ['SwiftShader 64-bit'])
    self.assertEqual(
        windows_probe.resource_texts(bytes(range(1, 9)) + 'abc'.encode('utf-16-le')), []
    )
    self.assertEqual(windows_probe.resource_texts(b''), [])

  def test_how_bazel_s_resources_differ_from_gn_s(self):
    same = [DIALOG, version(32)]
    self.assertEqual(windows_probe.resource_differences(same, list(reversed(same))), [])
    self.assertEqual(windows_probe.resource_differences([], []), [])
    # Other bytes: the sizes, and the texts only one of them has.
    self.assertEqual(
        windows_probe.resource_differences([DIALOG, version(64)], [DIALOG, version(32)]), [
            "VERSIONINFO (ID 16) / (ID 1) / (ID 1033): 36 bytes in GN's, 36 in Bazel's; "
            "texts of GN's alone: SwiftShader 64-bit; of Bazel's alone: SwiftShader 32-bit"
        ]
    )
    # Other bytes and the same texts.
    padded = DIALOG[:3] + (DIALOG[3] + b'\0\0',)
    self.assertEqual(
        windows_probe.resource_differences([DIALOG], [padded]), [
            "DIALOG (ID 5) / (ID 101) / (ID 1033): 24 bytes in GN's, 26 in Bazel's; "
            "texts of GN's alone: none; of Bazel's alone: none"
        ]
    )
    # A resource only one of them has, by its type, name and language.
    other = ('DIALOG (ID 5)', '(ID 102)', '(ID 1033)', DIALOG[3])
    self.assertEqual(
        windows_probe.resource_differences([DIALOG, version(32)], [DIALOG, other]), [
            "DIALOG (ID 5) / (ID 102) / (ID 1033): Bazel's alone",
            "VERSIONINFO (ID 16) / (ID 1) / (ID 1033): GN's alone",
        ]
    )

  def test_the_stage_sets_bazel_s_beside_gn_s(self):
    lay_file(self.gn_dll, size=7)
    built = lay_file(self.built('x64_windows-dbg'), size=5)
    starts = self.stage({self.gn_dll: LISTING_64, built: LISTING_32})
    # llvm-readobj of the checkout's clang package, of GN's file first; the
    # listings are files of the logs directory, and none of them is shown.
    self.assertEqual(
        starts, [
            (
                'resources_vk_swiftshader.dll_gn', [self.readobj, '--coff-resources', self.gn_dll],
                windows_probe.RESOURCES_LIMIT_SECS, {'show': 0}
            ),
            (
                'resources_vk_swiftshader.dll_x64_windows-dbg', [
                    self.readobj, '--coff-resources', built
                ], windows_probe.RESOURCES_LIMIT_SECS, {'show': 0}
            ),
        ]
    )
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'resources: vk_swiftshader.dll (gn): 2 resource(s); the file has 7 bytes\n', report
    )
    self.assertIn(
        'resources: vk_swiftshader.dll (x64_windows-dbg): 2 resource(s); the file has 5 bytes\n',
        report
    )
    # Of each resource: its size, a digest of its bytes, its texts.
    for whose, bits in (('gn', 64), ('x64_windows-dbg', 32)):
      self.assertRegex(
          report, r'resources: vk_swiftshader\.dll \(%s\): DIALOG \(ID 5\) / \(ID 101\) / '
          r'\(ID 1033\): 24 bytes, sha256 [0-9a-f]{16}: Cancel \| \|\|OK\n' % whose
      )
      self.assertRegex(
          report, r'resources: vk_swiftshader\.dll \(%s\): VERSIONINFO \(ID 16\) / \(ID 1\) / '
          r'\(ID 1033\): 36 bytes, sha256 [0-9a-f]{16}: SwiftShader %d-bit\n' % (whose, bits)
      )
    # The dialog's digest is one, the versions' are two.
    digests = [
        line.partition('sha256 ')[2][:16] for line in report.splitlines() if 'sha256' in line
    ]
    self.assertEqual(len(digests), 4)
    self.assertEqual(digests[0], digests[2])
    self.assertNotEqual(digests[1], digests[3])
    # Bazel's against GN's: the one resource that differs, and how.
    self.assertIn(
        "resources: vk_swiftshader.dll (x64_windows-dbg) against GN's: VERSIONINFO (ID 16) / "
        "(ID 1) / (ID 1033): 36 bytes in GN's, 36 in Bazel's; texts of GN's alone: "
        "SwiftShader 64-bit; of Bazel's alone: SwiftShader 32-bit\n", report
    )
    self.assertEqual(report.count("against GN's"), 1)
    self.assertNotIn('byte for byte', report)

  def test_the_same_resources_are_said_so(self):
    lay_file(self.gn_dll)
    debug = lay_file(self.built('x64_windows-dbg'))
    fast = lay_file(self.built('x64_windows-fastbuild'))
    self.stage({self.gn_dll: LISTING_32, debug: LISTING_32, fast: LISTING_64})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        "resources: vk_swiftshader.dll (x64_windows-dbg): the 2 resource(s) of GN's, "
        'byte for byte\n', report
    )
    # Each copy Bazel built is held against GN's.
    self.assertIn("resources: vk_swiftshader.dll (x64_windows-fastbuild) against GN's: ", report)
    self.assertEqual(report.count('byte for byte'), 1)

  def test_a_dll_that_is_not_there(self):
    # Neither build's: nothing is started, and the stage says what it missed.
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('resources: vk_swiftshader.dll (gn): %s is not there\n' % self.gn_dll, report)
    self.assertEqual(report.count('\nresources: '), 1)
    # Bazel's alone: read, and said to have nothing to be held against.
    built = lay_file(self.built('x64_windows-dbg'))
    starts = self.stage({built: LISTING_32})
    self.assertEqual([start[0] for start in starts],
                     ['resources_vk_swiftshader.dll_x64_windows-dbg'])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        "resources: vk_swiftshader.dll (x64_windows-dbg): GN's was not read: nothing to hold it "
        'against\n', report
    )

  def test_a_listing_that_fails(self):
    lay_file(self.gn_dll)
    built = lay_file(self.built('x64_windows-dbg'))
    said = "llvm-readobj: error: '%s': The file was not recognized as a valid object file\n"
    self.stage({self.gn_dll: said % self.gn_dll, built: LISTING_32}, {self.gn_dll: 'exit 1'})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'resources: vk_swiftshader.dll (gn): 0 resource(s); the file has 3 bytes\n', report
    )
    self.assertIn('resources: vk_swiftshader.dll (x64_windows-dbg): 2 resource(s); ', report)
    # A listing that failed is not what Bazel's is held against.
    self.assertIn("GN's was not read: nothing to hold it against\n", report)
    self.assertNotIn("against GN's", report)
    self.assertNotIn('byte for byte', report)

  def test_the_stage_without_the_program(self):
    # The real command, in a checkout without the clang package.
    lay_file(self.gn_dll)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=None):
      probe.stage('resources', windows_probe.dll_resources, probe, 'ci/host_debug_unopt')
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- resources_vk_swiftshader.dll_gn: not started', report)
    self.assertIn(
        'resources: vk_swiftshader.dll (gn): 0 resource(s); the file has 3 bytes\n', report
    )


def link_listing(exports, imports, delayed=(), pdb=None):
  """llvm-readobj's listing of a binary with these exports, imports, delayed imports and PDB."""
  lines = ['', 'File: a.dll', 'Format: COFF-x86-64', 'Arch: x86_64', 'AddressSize: 64bit']
  for name in imports:
    lines += [
        'Import {',
        '  Name: ' + name,
        '  ImportLookupTableRVA: 0x16ACFB8',
        '  ImportAddressTableRVA: 0x16AD700',
        '  Symbol: CloseHandle (140)',
        '}',
    ]
  for name in delayed:
    lines += [
        'DelayImport {',
        '  Name: ' + name,
        '  Attributes: 0x1',
        '  ModuleHandle: 0x178DF70',
        '  Import {',
        '    Symbol: SymInitialize (0)',
        '    Address: 0x18152D636',
        '  }',
        '}',
    ]
  for ordinal, name in enumerate(exports):
    lines += ['Export {', '  Ordinal: %d' % (ordinal + 1), '  Name: ' + name, '  RVA: 0x1280', '}']
  lines += ['DebugDirectory [']
  if pdb:
    lines += [
        '  DebugEntry {',
        '    Characteristics: 0x0',
        '    Type: CodeView (0x2)',
        '    PDBInfo {',
        '      PDBSignature: 0x53445352',
        '      PDBGUID: {4D98E022-F173-5142-4C4C-44205044422E}',
        '      PDBAge: 1',
        '      PDBFileName: ' + pdb,
        '    }',
        '  }',
    ]
  return '\n'.join(lines + [']', ''])


def sections_listing(sizes):
  """llvm-readobj's listing of a binary's sections, (name, bytes in the file) each."""
  lines = ['', 'File: a.dll', 'Format: COFF-x86-64', 'Arch: x86_64', 'Sections [']
  for number, (name, size) in enumerate(sizes):
    lines += [
        '  Section {',
        '    Number: %d' % (number + 1),
        '    Name: %s (2E 74 65 78 74 00 00 00)' % name,
        '    VirtualSize: 0x%X' % max(size - 3, 0),
        '    VirtualAddress: 0x1000',
        '    RawDataSize: 0x%X' % size,
        '    PointerToRawData: 0x400',
        '    Characteristics [ (0x60000020)',
        '      IMAGE_SCN_CNT_CODE (0x20)',
        '    ]',
        '  }',
    ]
  return '\n'.join(lines + [']', ''])


def lay_archive(path, entries):
  """An archive at `path` with `entries`, (name, bytes) pairs in that order; the path."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with zipfile.ZipFile(path, 'w') as archive:
    for name, data in entries:
      archive.writestr(name, data)
  return path


class ArtifactsTestCase(ProbeTestCase):
  """What a Windows build ships, as GN built it and as Bazel's steps did: the stage, on one file."""

  DLL = 'flutter_windows.dll'
  PLACE = 'engine/src/flutter/shell/platform/windows/flutter_windows.dll'
  ARCHIVE = 'zip_archives/windows-x64/font-subset.zip'
  PACKAGE = 'engine/src/flutter/tools/font_subset'
  API = ['FlutterDesktopEngineCreate', 'FlutterDesktopEngineRun']
  SYSTEM = ['KERNEL32.dll', 'USER32.dll']

  def setUp(self):
    super().setUp()
    self.root = os.path.join(self.directory, 'output')
    self.out = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt')
    self.gn_dll = os.path.join(self.out, self.DLL)
    self.gn_archive = os.path.join(self.out, *self.ARCHIVE.split('/'))
    # The stage is tried with one DLL and one archive; the script's own
    # lists are held as they are (test_the_files_set_beside_gn_s).
    self.binaries = windows_probe.ARTIFACT_BINARIES
    self.archives = windows_probe.ARTIFACT_ARCHIVES
    for name, one in (('ARTIFACT_BINARIES', ((self.DLL, self.PLACE),)),
                      ('ARTIFACT_ARCHIVES', ((self.ARCHIVE, self.PACKAGE),))):
      patch = unittest.mock.patch.object(windows_probe, name, one)
      patch.start()
      self.addCleanup(patch.stop)

  def built(self, configuration, place=None, base='base'):
    """A file's path under a configuration of Bazel's output: the DLL's, or the one at `place`."""
    return os.path.join(
        self.root, base, 'execroot', '_main', 'bazel-out', configuration, 'bin',
        *(place or self.PLACE).split('/')
    )

  def built_archive(self, configuration):
    """The archive's path under a configuration of Bazel's output."""
    return self.built(configuration, self.PACKAGE + '/' + self.ARCHIVE)

  def stage(self, listings, verdicts=None):
    """Runs the stage with `listings` for llvm-readobj's output; the starts.

    A listing is found by the file listed, or by the pair of the listing's
    first option and the file.
    """
    probe = self.probe()
    starts = []

    def run(name, command, limit, **options):
      starts.append((name, command, limit, options))
      output = os.path.join(self.logs, windows_probe.PREFIX + name + '.txt')
      asked = (command[1], command[-1])
      with open(output, 'w', encoding='utf-8') as stream:
        stream.write(listings.get(asked, listings.get(command[-1], '')))
      return (verdicts or {}).get(command[-1], 'exit 0'), output

    with unittest.mock.patch.object(probe, 'run', side_effect=run), \
         unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=self.root):
      probe.stage('artifacts', windows_probe.artifacts, probe, 'ci/host_debug_unopt')
    return starts

  def lay_commands(self, *archives):
    """GN's toolchain.ninja in its build directory: a command for each (archive, pairs)."""
    os.makedirs(self.out, exist_ok=True)
    with open(os.path.join(self.out, 'toolchain.ninja'), 'w', encoding='utf-8') as stream:
      for archive, pairs in archives:
        stream.write('rule zip_of_%d_entries\n' % len(pairs))
        stream.write(
            '  command = ../../../python3 ../../../flutter/build/zip.py -o %s%s\n' %
            (archive, ''.join(' -i %s %s' % pair for pair in pairs))
        )
        stream.write('  description = ACTION //flutter:an_archive\n')


class ArtifactsTest(ArtifactsTestCase):
  """The binaries a Windows build ships, GN's and Bazel's, set side by side."""

  def test_the_files_set_beside_gn_s(self):
    # The DLLs of the Windows archives that GN's default target links and
    # the archives' programs with the tester's second one, each at its
    # target's place; the seven
    # archives of the build that uploads a debug engine, each with its
    # rule's package.
    flutter = 'engine/src/flutter/'
    self.assertEqual(
        self.binaries, (
            (self.DLL, self.PLACE),
            ('flutter_engine.dll', flutter + 'shell/platform/embedder/flutter_engine.dll'),
            ('libtessellator.dll', flutter + 'impeller/tessellator/libtessellator.dll'),
            ('path_ops.dll', flutter + 'tools/path_ops/path_ops.dll'),
            ('impeller.dll', flutter + 'impeller/toolkit/interop/impeller.dll'),
            ('flutter_tester.exe', flutter + 'shell/testing/flutter_tester.exe'),
            ('flutter_tester_opengles.exe', flutter + 'shell/testing/flutter_tester_opengles.exe'),
            ('impellerc.exe', flutter + 'impeller/compiler/impellerc.exe'),
            ('font-subset.exe', flutter + 'tools/font_subset/font-subset.exe'),
        )
    )
    windows = 'zip_archives/windows-x64/'
    self.assertEqual(
        self.archives, (
            ('zip_archives/windows-x64-debug/windows-x64-flutter.zip', flutter + 'build/archives'),
            (windows + 'windows-x64-embedder.zip', flutter + 'shell/platform/embedder'),
            (windows + 'artifacts.zip', flutter + 'build/archives'),
            ('zip_archives/dart-sdk-windows-x64.zip', flutter + 'build/archives'),
            (
                windows + 'flutter-cpp-client-wrapper.zip',
                flutter + 'shell/platform/windows/client_wrapper'
            ),
            (windows + 'impeller_sdk.zip', flutter + 'impeller/toolkit/interop'),
            (self.ARCHIVE, self.PACKAGE),
        )
    )

  def test_the_copies_of_a_file_in_a_directory_of_gn_s_build(self):
    # A file below GN's build directory, not at its root: GN's copy is at
    # that path, and Bazel's at its place under each configuration.
    place = self.PACKAGE + '/' + self.ARCHIVE
    debug = lay_file(self.built_archive('x64_windows-dbg'))
    lay_file(self.built('x64_windows-dbg', self.PACKAGE + '/zip_archives/font-subset.zip'))
    for variant in ('ci/host_debug_unopt', 'ci\\host_debug_unopt'):
      self.assertEqual(
          windows_probe.built_copies(self.engine_src, variant, self.root, [(self.ARCHIVE, place)]),
          [(self.ARCHIVE, 'gn', self.gn_archive), (self.ARCHIVE, 'x64_windows-dbg', debug)]
      )
    self.assertEqual(
        windows_probe.built_copies(self.engine_src, 'ci/host_debug_unopt', None, [(self.DLL, 'a')]),
        [(self.DLL, 'gn', self.gn_dll)]
    )

  def test_what_a_listing_says_of_a_binary(self):
    # The exports sorted; the DLLs imported from in lower case, those on
    # first use among them; the PDB's path as it is. A symbol's own block
    # inside a delayed import is no DLL, and the braces of the PDB's
    # identifier open no block.
    listing = link_listing(['Tessellate', '??4Vertices@impeller@@QEAAAEAU01@AEBU01@@Z', 'Close'],
                           ['ole32.dll', 'KERNEL32.dll'], ['dbghelp.dll', 'SHELL32.dll'],
                           'C:\\b\\out\\libtessellator.dll.pdb')
    self.assertEqual(
        windows_probe.link_facts(listing), (
            ['??4Vertices@impeller@@QEAAAEAU01@AEBU01@@Z', 'Close', 'Tessellate'],
            ['dbghelp.dll', 'kernel32.dll', 'ole32.dll', 'shell32.dll'],
            'C:\\b\\out\\libtessellator.dll.pdb',
        )
    )
    # A name twice is one name.
    self.assertEqual(
        windows_probe.link_facts(link_listing(['A', 'A'], ['a.dll', 'A.DLL'])),
        (['A'], ['a.dll'], None)
    )

  def test_a_listing_that_says_nothing(self):
    # A binary without exports, imports or a PDB, and what the tool says of
    # a file it cannot read.
    self.assertEqual(windows_probe.link_facts(link_listing([], [])), ([], [], None))
    said = "llvm-readobj: error: 'a.dll': The file was not recognized as a valid object file\n"
    self.assertEqual(windows_probe.link_facts(said), ([], [], None))
    self.assertEqual(windows_probe.link_facts(''), ([], [], None))

  def test_a_pdb_s_name_for_the_report(self):
    # The file's name; whether a directory was before it, not which one.
    self.assertEqual(windows_probe.pdb_words(None), 'none named')
    self.assertEqual(windows_probe.pdb_words(''), 'none named')
    self.assertEqual(
        windows_probe.pdb_words('flutter_windows.dll.pdb'), 'flutter_windows.dll.pdb (no directory)'
    )
    for path in ('C:\\b\\s\\out\\flutter_windows.dll.pdb', 'bazel-out/bin/flutter_windows.dll.pdb'):
      self.assertEqual(windows_probe.pdb_words(path), 'flutter_windows.dll.pdb (after a directory)')

  def test_the_names_only_one_of_the_two_has(self):
    self.assertEqual(windows_probe.name_differences('export(s)', ['a', 'b'], ['b', 'a']), [])
    self.assertEqual(
        windows_probe.name_differences('export(s)', ['a', 'b', 'd'], ['b', 'c']),
        ["2 export(s) of GN's alone: a, d", "1 export(s) of Bazel's alone: c"]
    )
    # A long list is cut, and says by how many.
    many = ['n%02d' % number for number in range(windows_probe.ARTIFACT_NAMES + 3)]
    self.assertEqual(
        windows_probe.name_differences('entries', [], many), [
            "%d entries of Bazel's alone: %s, and 3 more" %
            (len(many), ', '.join(many[:windows_probe.ARTIFACT_NAMES]))
        ]
    )
    exactly = many[:windows_probe.ARTIFACT_NAMES]
    self.assertEqual(
        windows_probe.name_differences('entries', exactly, []),
        ["%d entries of GN's alone: %s" % (len(exactly), ', '.join(exactly))]
    )

  def test_each_dll_is_held_against_gn_s_copy_of_it(self):
    lay_file(self.gn_dll, 5)
    debug = lay_file(self.built('x64_windows-dbg'), 7)
    fast = lay_file(self.built('x64_windows-fastbuild'), 9)
    starts = self.stage({
        self.gn_dll:
            link_listing(
                self.API, self.SYSTEM, ['dbghelp.dll'], 'C:\\b\\out\\' + self.DLL + '.pdb'
            ),
        debug:
            link_listing(self.API, self.SYSTEM, ['dbghelp.dll'], self.DLL + '.pdb'),
        fast:
            link_listing(
                self.API[:1] + ['Extra'], self.SYSTEM[:1] + ['d3d11.dll'], [], 'flutter_windows.pdb'
            ),
    })
    self.assertEqual([start[0] for start in starts], [
        'artifacts_flutter_windows.dll_gn',
        'sections_flutter_windows.dll_gn',
        'artifacts_flutter_windows.dll_x64_windows-dbg',
        'sections_flutter_windows.dll_x64_windows-dbg',
        'artifacts_flutter_windows.dll_x64_windows-fastbuild',
        'sections_flutter_windows.dll_x64_windows-fastbuild',
    ])
    # The listings asked for: exports, imports and the debug directory of
    # the file; then its sections.
    self.assertEqual(
        starts[0][1][1:],
        ['--coff-exports', '--coff-imports', '--coff-debug-directory', self.gn_dll]
    )
    self.assertEqual(starts[1][1][1:], ['--sections', self.gn_dll])
    self.assertEqual(starts[1][1][0], starts[0][1][0])
    self.assertEqual({start[2] for start in starts}, {windows_probe.RESOURCES_LIMIT_SECS})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    # GN's holds its PDB's path on the machine; the report has the name.
    self.assertIn(
        'artifacts: flutter_windows.dll (gn): 5 bytes; 2 export(s); imports from 3 DLL(s): '
        'dbghelp.dll, kernel32.dll, user32.dll; its PDB: flutter_windows.dll.pdb '
        '(after a directory)\n', report
    )
    self.assertNotIn('C:\\b\\out', report)
    self.assertIn(
        'artifacts: flutter_windows.dll (x64_windows-dbg): 7 bytes; 2 export(s); imports from '
        '3 DLL(s): dbghelp.dll, kernel32.dll, user32.dll; its PDB: flutter_windows.dll.pdb '
        '(no directory)\n', report
    )
    self.assertIn(
        "artifacts: flutter_windows.dll (x64_windows-dbg): GN's 2 export(s) and 3 imported "
        'DLL(s), name for name\n', report
    )
    # The other copy differs in both, each way.
    for line in (
        "1 export(s) of GN's alone: FlutterDesktopEngineRun",
        "1 export(s) of Bazel's alone: Extra",
        "2 imported DLL(s) of GN's alone: dbghelp.dll, user32.dll",
        "1 imported DLL(s) of Bazel's alone: d3d11.dll",
    ):
      self.assertIn(
          "artifacts: flutter_windows.dll (x64_windows-fastbuild) against GN's: %s\n" % line, report
      )
    self.assertEqual(report.count('name for name'), 1)

  def test_the_sections_of_a_listing(self):
    # Each section's name and its bytes in the file, in the file's order;
    # the number is read as C writes it. A listing of something else, and
    # what the tool says of a file it cannot read, have none.
    sizes = [('.text', 0x12F2200), ('.rdata', 0x200600), ('.reloc', 0)]
    self.assertEqual(windows_probe.section_sizes(sections_listing(sizes)), sizes)
    self.assertEqual(
        windows_probe.section_sizes('Name: .text (2E)\nRawDataSize: 512\n'), [('.text', 512)]
    )
    self.assertEqual(windows_probe.section_sizes(link_listing(self.API, self.SYSTEM)), [])
    self.assertEqual(windows_probe.section_sizes('Name: .text (2E)\nRawDataSize: many\n'), [])
    self.assertEqual(windows_probe.section_sizes('RawDataSize: 0x200\n'), [])
    self.assertEqual(windows_probe.section_sizes(''), [])

  def test_the_pdb_beside_a_binary(self):
    # GN's link names it after the binary's whole name, Bazel's after the
    # name without its extension.
    binary = lay_file(os.path.join(self.directory, 'a', self.DLL))
    self.assertIsNone(windows_probe.pdb_file_size(binary))
    lay_file(os.path.join(self.directory, 'a', 'flutter_windows.pdb'), 11)
    self.assertEqual(windows_probe.pdb_file_size(binary), 11)
    lay_file(binary + '.pdb', 13)
    self.assertEqual(windows_probe.pdb_file_size(binary), 13)

  def test_each_binary_s_sections_and_its_pdb_s_size(self):
    lay_file(self.gn_dll, 5)
    lay_file(self.gn_dll + '.pdb', 17)
    debug = lay_file(self.built('x64_windows-dbg'), 7)
    self.stage({
        ('--sections', self.gn_dll): sections_listing([('.text', 0x400), ('.rdata', 0x200)]),
        ('--sections', debug): sections_listing([('.text', 0x200)]),
    })
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: flutter_windows.dll (gn): sections, bytes in the file: .text 1024, '
        '.rdata 512; the PDB beside it: 17 bytes\n', report
    )
    self.assertIn(
        'artifacts: flutter_windows.dll (x64_windows-dbg): sections, bytes in the file: '
        '.text 512; the PDB beside it: none\n', report
    )

  def test_a_dll_that_is_not_there(self):
    # Neither build's: nothing is started, and the stage says what it missed.
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('artifacts: flutter_windows.dll (gn): %s is not there\n' % self.gn_dll, report)
    # Bazel's alone: read, and said to have nothing to be held against.
    built = lay_file(self.built('x64_windows-dbg'))
    starts = self.stage({built: link_listing(self.API, self.SYSTEM)})
    self.assertEqual([start[0] for start in starts], [
        'artifacts_flutter_windows.dll_x64_windows-dbg',
        'sections_flutter_windows.dll_x64_windows-dbg',
    ])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        "artifacts: flutter_windows.dll (x64_windows-dbg): GN's was not read: nothing to hold "
        'it against\n', report
    )
    self.assertIn('its PDB: none named\n', report)

  def test_a_listing_that_fails(self):
    lay_file(self.gn_dll)
    built = lay_file(self.built('x64_windows-dbg'))
    said = "llvm-readobj: error: '%s': The file was not recognized as a valid object file\n"
    self.stage({self.gn_dll: said % self.gn_dll, built: link_listing(self.API, self.SYSTEM)},
               {self.gn_dll: 'exit 1'})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: flutter_windows.dll (gn): 3 bytes; 0 export(s); imports from 0 DLL(s): none; '
        'its PDB: none named\n', report
    )
    # A listing that failed is not what Bazel's is held against.
    self.assertIn("GN's was not read: nothing to hold it against\n", report)
    self.assertNotIn("against GN's", report)
    self.assertNotIn('name for name', report)

  def test_the_stage_without_the_program(self):
    # The real command, in a checkout without the clang package.
    lay_file(self.gn_dll)
    probe = self.probe()
    with unittest.mock.patch.object(windows_probe, 'steps_output_root', return_value=None):
      probe.stage('artifacts', windows_probe.artifacts, probe, 'ci/host_debug_unopt')
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- artifacts_flutter_windows.dll_gn: not started', report)
    self.assertIn(
        'artifacts: flutter_windows.dll (gn): 3 bytes; 0 export(s); imports from 0 DLL(s): none; '
        'its PDB: none named\n', report
    )


class ArtifactArchivesTest(ArtifactsTestCase):
  """The archives of a Windows build: each one's entries held against GN's."""

  def test_an_archive_s_entries(self):
    archive = lay_archive(
        os.path.join(self.directory, 'a.zip'), [('LICENSE.font_subset.md', b'license'),
                                                ('font-subset.exe', b'x' * 40)]
    )
    self.assertEqual(
        windows_probe.archive_entries(archive), [('LICENSE.font_subset.md', 7),
                                                 ('font-subset.exe', 40)]
    )
    # A file that is no archive, and no file.
    self.assertIsNone(windows_probe.archive_entries(lay_file(os.path.join(self.directory, 'b'))))
    self.assertIsNone(windows_probe.archive_entries(os.path.join(self.directory, 'none.zip')))

  def test_the_names_gn_s_command_gives_an_archive_s_entries(self):
    # A pair for each entry, in the command's order: a file's name, built
    # or not; a directory of the checkout stands for its files, each by its
    # path below the name.
    for below in (('bin', 'dart.exe'), ('lib', 'core', 'core.dart'), ('version',)):
      lay_file(os.path.join(self.engine_src, 'flutter', 'prebuilts', 'dart-sdk', *below))
    lay_file(os.path.join(self.out, 'gen', 'LICENSE.sdk.md'))
    self.lay_commands(('zip_archives/other.zip', [('a.dll', 'lib/a.dll')]), (
        self.ARCHIVE, [('gen/LICENSE.sdk.md', 'LICENSE.sdk.md'),
                       ('../../../flutter/prebuilts/dart-sdk', 'dart-sdk'),
                       ('font-subset.exe', 'bin/font-subset.exe')]
    ))
    names = windows_probe.archive_command_entries(self.out, self.ARCHIVE)
    self.assertEqual(names[0], 'LICENSE.sdk.md')
    self.assertEqual(names[-1], 'bin/font-subset.exe')
    self.assertEqual(
        sorted(names[1:-1]),
        ['dart-sdk/bin/dart.exe', 'dart-sdk/lib/core/core.dart', 'dart-sdk/version']
    )
    self.assertEqual(
        windows_probe.archive_command_entries(self.out, 'zip_archives/other.zip'), ['lib/a.dll']
    )
    # An archive the file has no command for -- one whose name another's
    # begins with, too -- and a build directory without the file.
    for archive in ('zip_archives/none.zip', 'zip_archives/other', 'other.zip'):
      self.assertIsNone(windows_probe.archive_command_entries(self.out, archive))
    nowhere = os.path.join(self.directory, 'nowhere')
    self.assertIsNone(windows_probe.archive_command_entries(nowhere, self.ARCHIVE))

  def test_each_archive_is_held_against_gn_s_copy_of_it(self):
    entries = [('LICENSE.font_subset.md', b'license'), ('font-subset.exe', b'x' * 40)]
    gn_s = lay_archive(self.gn_archive, entries)
    debug = lay_archive(
        self.built_archive('x64_windows-dbg'), entries[:1] + [(entries[1][0], b'y')]
    )
    lay_archive(self.built_archive('x64_windows-fastbuild'), entries[:1] + [('font-subset', b'z')])
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: font-subset.zip (gn): %d bytes; 2 entries: LICENSE.font_subset.md (7 bytes), '
        'font-subset.exe (40 bytes)\n' % os.path.getsize(gn_s), report
    )
    # The same names are the same entries here: a size may differ.
    self.assertIn(
        'artifacts: font-subset.zip (x64_windows-dbg): %d bytes; 2 entries: '
        'LICENSE.font_subset.md (7 bytes), font-subset.exe (1 bytes)\n' % os.path.getsize(debug),
        report
    )
    self.assertIn(
        "artifacts: font-subset.zip (x64_windows-dbg): GN's 2 entries, name for name\n", report
    )
    for line in ("1 entries of GN's alone: font-subset.exe",
                 "1 entries of Bazel's alone: font-subset"):
      self.assertIn(
          "artifacts: font-subset.zip (x64_windows-fastbuild) against GN's: %s\n" % line, report
      )

  def test_an_archive_that_is_not_there(self):
    # GN's default target does not write every archive: Bazel's is listed,
    # and said to have nothing to be held against. A file that is no
    # archive is said so.
    built = lay_archive(self.built_archive('x64_windows-dbg'), [('font-subset.exe', b'x')])
    broken = lay_file(self.built_archive('x64_windows-fastbuild'))
    self.stage({})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: font-subset.zip (gn): %s is not there, or is no archive\n' % self.gn_archive,
        report
    )
    self.assertIn(
        'artifacts: font-subset.zip (x64_windows-dbg): %d bytes; 1 entries: font-subset.exe '
        '(1 bytes)\n' % os.path.getsize(built), report
    )
    self.assertIn(
        "artifacts: font-subset.zip (x64_windows-dbg): GN's was not read: nothing to hold it "
        'against\n', report
    )
    self.assertIn(
        'artifacts: font-subset.zip (x64_windows-fastbuild): %s is not there, or is no archive\n' %
        broken, report
    )

  def test_an_archive_gn_has_not_built_is_held_against_its_command(self):
    # GN's default target does not write the archive, and its build
    # directory has the command for it: the names the command gives the
    # entries are what Bazel's archive is held against.
    self.lay_commands((
        self.ARCHIVE, [('gen/LICENSE.font_subset.md', 'LICENSE.font_subset.md'),
                       ('font-subset.exe', 'font-subset.exe')]
    ))
    entries = [('LICENSE.font_subset.md', b'license'), ('font-subset.exe', b'x' * 40)]
    lay_archive(self.built_archive('x64_windows-dbg'), entries)
    lay_archive(self.built_archive('x64_windows-fastbuild'), entries[:1])
    broken = lay_file(self.built_archive('x64_windows-opt'))
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: font-subset.zip (gn): not built; its command names 2 entries: '
        'LICENSE.font_subset.md, font-subset.exe\n', report
    )
    self.assertNotIn('font-subset.zip (gn): %s is not there' % self.gn_archive, report)
    self.assertIn(
        "artifacts: font-subset.zip (x64_windows-dbg): GN's 2 entries, name for name\n", report
    )
    self.assertIn(
        "artifacts: font-subset.zip (x64_windows-fastbuild) against GN's: 1 entries of GN's "
        'alone: font-subset.exe\n', report
    )
    # The command stands for GN's archive alone: a file of Bazel's that is
    # no archive is said so, and is held against nothing.
    self.assertIn(
        'artifacts: font-subset.zip (x64_windows-opt): %s is not there, or is no archive\n' %
        broken, report
    )
    self.assertEqual(report.count('its command names'), 1)
    self.assertNotIn('font-subset.zip (x64_windows-opt): GN', report)
    self.assertNotIn("font-subset.zip (x64_windows-opt) against GN's", report)

  def test_gn_s_archive_is_read_before_its_command(self):
    # Where GN's build made the archive, the archive is what counts: the
    # command's names are not asked for.
    self.lay_commands((self.ARCHIVE, [('a', 'not-in-the-archive')]))
    entries = [('font-subset.exe', b'x')]
    lay_archive(self.gn_archive, entries)
    lay_archive(self.built_archive('x64_windows-dbg'), entries)
    self.stage({})
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertNotIn('its command names', report)
    self.assertIn(
        "artifacts: font-subset.zip (x64_windows-dbg): GN's 1 entries, name for name\n", report
    )


class ConverterStageTest(ProbeTestCase):
  """The converter's checks of itself, as the last stage starts them."""

  def setUp(self):
    super().setUp()
    self.flutter = os.path.join(self.engine_src, 'flutter')
    self.converter = os.path.join(self.flutter, 'tools', 'gn_to_bazel')
    self.gn_path = os.path.join(self.flutter, 'third_party', 'gn', 'gn' + windows_probe.EXE)

  def lay_tests(self, *names):
    """Files in the directory of the converter's tests; the directory."""
    directory = os.path.join(self.converter, 'test')
    os.makedirs(directory)
    for name in names:
      with open(os.path.join(directory, name), 'w', encoding='utf-8'):
        pass
    return directory

  def test_the_converter_s_commands(self):
    tests = self.lay_tests('b_test.dart', 'a_test.dart', 'a_helper.dart', 'c_test.dart.orig')
    with unittest.mock.patch.object(windows_probe, 'PREBUILT_HOST', 'compiler-host'), \
         unittest.mock.patch.object(windows_probe, 'DART_HOST', 'dart-host'):
      commands = windows_probe.converter_commands(self.engine_src)
    # The check, then each file of tests, in the order of their names.
    self.assertEqual([name for name, _, _, _ in commands], ['check', 'a_test', 'b_test'])
    # Under the Dart SDK of the host's directory, which is not the
    # compiler's on every host.
    dart = os.path.join(
        self.flutter, 'prebuilts', 'dart-host', 'dart-sdk', 'bin', 'dart' + windows_probe.EXE
    )
    packages = '--packages=' + os.path.join(self.flutter, '.dart_tool', 'package_config.json')
    # The check: the converter's program, told to compare and not to write,
    # without a buildifier, over this checkout, with this checkout's GN.
    self.assertEqual(
        commands[0][1], [
            dart, packages,
            os.path.join(self.converter, 'bin', 'gn_to_bazel.dart'), '--check', '--buildifier=none',
            '--root=' + self.engine_src, '--gn=' + self.gn_path
        ]
    )
    # A file of tests is a program.
    self.assertEqual(commands[1][1], [dart, packages, os.path.join(tests, 'a_test.dart')])
    self.assertEqual(commands[2][1], [dart, packages, os.path.join(tests, 'b_test.dart')])
    for _, _, limit, show in commands:
      self.assertGreater(limit, 0)
      self.assertGreater(show, 0)

  def test_a_checkout_without_the_converter_s_tests_has_the_check(self):
    commands = windows_probe.converter_commands(self.engine_src)
    self.assertEqual([name for name, _, _, _ in commands], ['check'])

  def test_the_host_s_names_among_the_prebuilt_tools(self):
    self.assertEqual(windows_probe.prebuilt_hosts('win32'), ('windows-x64', 'windows-x64'))
    self.assertEqual(windows_probe.prebuilt_hosts('linux'), ('linux-x64', 'linux-x64'))
    # A Mac's Dart SDK is in a directory of another name than its compiler.
    self.assertEqual(windows_probe.prebuilt_hosts('darwin'), ('mac-arm64', 'macos-arm64'))
    self.assertEqual((windows_probe.PREBUILT_HOST, windows_probe.DART_HOST),
                     windows_probe.prebuilt_hosts(sys.platform))
    self.assertEqual(windows_probe.PREBUILT_HOST == 'windows-x64', windows_probe.IS_WINDOWS)

  def test_each_starts_in_the_converter_s_directory_with_gn_named(self):
    self.lay_tests('a_test.dart')
    probe = self.probe()
    with unittest.mock.patch.object(probe, 'run', return_value=('exit 0', '')) as run:
      windows_probe.converter(probe)
    commands = windows_probe.converter_commands(self.engine_src)
    started = [('converter_' + name, command, limit) for name, command, limit, _ in commands]
    self.assertEqual([call[0] for call in run.call_args_list], started)
    self.assertEqual([name for name, _, _ in started], ['converter_check', 'converter_a_test'])
    for call, (_, _, _, show) in zip(run.call_args_list, commands):
      self.assertEqual(sorted(call[1]), ['cwd', 'env', 'show'])
      self.assertEqual(call[1]['cwd'], self.converter)
      self.assertEqual(call[1]['show'], show)
      # The recipe's environment, and where the tests find GN. (Compared
      # here and not by the assertion: it would print the values.)
      environment = dict(call[1]['env'])
      self.assertEqual(environment.pop('GN', None), self.gn_path)
      recipe_s = {name: value for name, value in os.environ.items() if name != 'GN'}
      self.assertTrue(environment == recipe_s, 'not the environment of this process besides')

  def test_a_checkout_without_dart_is_lines_of_the_report(self):
    self.lay_tests('a_test.dart')
    probe = self.probe()
    probe.stage('converter', windows_probe.converter, probe)
    report = self.report()
    self.assertIn('-- converter_check: not started', report)
    self.assertIn('-- converter_a_test: not started', report)
    self.assertNotIn('EXCEPTION', report)


def lay_archive_with_modes(path, entries):
  """An archive at `path` with `entries`, (name, bytes, mode) in that order; the path."""
  os.makedirs(os.path.dirname(path), exist_ok=True)
  with zipfile.ZipFile(path, 'w') as archive:
    for name, data, mode in entries:
      info = zipfile.ZipInfo(name)
      info.external_attr = (0o100000 | mode) << 16
      archive.writestr(info, data)
  return path


class ArchiveOrderAndModesTest(ArtifactsTestCase):
  """An archive's entries beside GN's: their order, and the modes they are stored with."""

  LICENSE = 'LICENSE.font_subset.md'
  PROGRAM = 'font-subset.exe'

  def test_where_two_orders_part(self):
    self.assertIsNone(windows_probe.order_difference(['a', 'b', 'c'], ['a', 'b', 'c']))
    self.assertEqual(
        windows_probe.order_difference(['a', 'b', 'c'], ['a', 'c', 'b']), (2, 'c', 'b')
    )
    # A name only one of the lists has does not count.
    self.assertIsNone(windows_probe.order_difference(['a', 'x', 'b'], ['a', 'b', 'y']))
    self.assertIsNone(windows_probe.order_difference([], ['a']))
    self.assertEqual(windows_probe.order_words(['a', 'b'], ['a', 'b']), "in GN's order")
    self.assertEqual(
        windows_probe.order_words(['a', 'b'], ['b', 'a']),
        'in another order from entry 1 on: b where GN has a'
    )

  def test_the_modes_an_archive_stores(self):
    archive = lay_archive_with_modes(
        os.path.join(self.directory, 'a.zip'), [(self.LICENSE, b'license', 0o666),
                                                (self.PROGRAM, b'MZ', 0o777),
                                                ('a.dll', b'MZ', 0o666)]
    )
    modes = windows_probe.archive_modes(archive)
    self.assertEqual(modes, {self.LICENSE: 0o666, self.PROGRAM: 0o777, 'a.dll': 0o666})
    self.assertEqual(windows_probe.mode_counts(modes), '666 (2), 777 (1)')
    self.assertEqual(windows_probe.mode_counts({}), 'no entries')
    self.assertIsNone(windows_probe.archive_modes(os.path.join(self.directory, 'none.zip')))
    self.assertIsNone(windows_probe.archive_modes(lay_file(os.path.join(self.directory, 'b'))))

  def test_another_order_and_other_modes_are_said(self):
    lay_archive_with_modes(
        self.gn_archive, [(self.LICENSE, b'license', 0o666), (self.PROGRAM, b'x' * 40, 0o777)]
    )
    lay_archive_with_modes(
        self.built_archive('x64_windows-dbg'), [(self.PROGRAM, b'y', 0o755),
                                                (self.LICENSE, b'license', 0o644)]
    )
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    for line in (
        'artifacts: font-subset.zip (gn): modes: 666 (1), 777 (1)',
        'artifacts: font-subset.zip (x64_windows-dbg): modes: 644 (1), 755 (1)',
        "artifacts: font-subset.zip (x64_windows-dbg): GN's 2 entries, name for name",
        'artifacts: font-subset.zip (x64_windows-dbg): in another order from entry 1 on: '
        'font-subset.exe where GN has LICENSE.font_subset.md',
        'artifacts: font-subset.zip (x64_windows-dbg): 2 entries have another mode (GN, Bazel): '
        'LICENSE.font_subset.md (666, 644), font-subset.exe (777, 755)',
    ):
      self.assertIn(line + '\n', report)
    # The lists in full are files of the logs directory, a name a line.
    kept = {
        'gn': [self.LICENSE, self.PROGRAM],
        'x64_windows-dbg': [self.PROGRAM, self.LICENSE],
    }
    for whose, names in kept.items():
      name = windows_probe.PREFIX + 'entries_font-subset.zip_%s.txt' % whose
      with open(os.path.join(self.logs, name), encoding='utf-8') as stream:
        self.assertEqual(stream.read().splitlines(), names)

  def test_gn_s_order_and_modes_are_said(self):
    entries = [(self.LICENSE, b'license', 0o666), (self.PROGRAM, b'x' * 40, 0o777)]
    lay_archive_with_modes(self.gn_archive, entries)
    lay_archive_with_modes(self.built_archive('x64_windows-dbg'), entries)
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertIn("artifacts: font-subset.zip (x64_windows-dbg): in GN's order\n", report)
    self.assertIn("artifacts: font-subset.zip (x64_windows-dbg): the modes are GN's\n", report)
    self.assertNotIn('another', report)

  def test_gn_s_command_has_an_order_and_no_modes(self):
    # GN has not built the archive: the names of its command have an order
    # to hold Bazel's against, and no modes.
    self.lay_commands(
        (self.ARCHIVE, [('gen/' + self.LICENSE, self.LICENSE), (self.PROGRAM, self.PROGRAM)])
    )
    lay_archive_with_modes(
        self.built_archive('x64_windows-dbg'), [(self.PROGRAM, b'y', 0o755),
                                                (self.LICENSE, b'license', 0o644)]
    )
    self.assertEqual(self.stage({}), [])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn(
        'artifacts: font-subset.zip (x64_windows-dbg): in another order from entry 1 on: '
        'font-subset.exe where GN has LICENSE.font_subset.md\n', report
    )
    self.assertIn('artifacts: font-subset.zip (x64_windows-dbg): modes: 644 (1), 755 (1)\n', report)
    self.assertNotIn('another mode', report)
    self.assertNotIn("the modes are GN's", report)

  def test_a_list_is_kept_under_the_reports_prefix(self):
    probe = self.probe()
    probe.keep('entries_a.zip_gn.txt', 'a\nb\n')
    with open(os.path.join(self.logs, windows_probe.PREFIX + 'entries_a.zip_gn.txt'), 'rb') as kept:
      self.assertEqual(kept.read(), b'a\nb\n')
    # A file that cannot be written is a line of the report.
    probe.keep(os.path.join('no', 'such', 'directory.txt'), 'a')
    self.assertIn('is not kept: ', self.report())


class TestsOnTrialTest(ProbeTestCase):
  """Unit tests run by the machine's Python before their targets are the rules' tests there."""

  def stage(self, files, verdicts):
    """Runs the stage over `files`, its commands recorded; they end as `verdicts` say, by name."""
    probe = self.probe()
    starts = []

    def run(name, command, limit, **options):
      starts.append((name, command, limit, options))
      return verdicts.get(name, 'exit 0'), os.path.join(self.logs, name)

    with unittest.mock.patch.object(probe, 'run', side_effect=run), \
         unittest.mock.patch.object(windows_probe, 'TRIAL_TESTS', files):
      probe.stage('tests', windows_probe.tests_on_trial, probe)
    return starts

  def test_each_file_is_run_from_its_own_directory(self):
    root = os.path.normpath(os.path.join(self.engine_src, '..', '..'))
    passing = lay_file(os.path.join(root, 'build_defs', 'dist', 'a_test.py'))
    failing = lay_file(os.path.join(root, 'engine', 'b_test.py'))
    files = ('build_defs/dist/a_test.py', 'engine/b_test.py', 'build_defs/none_test.py')
    starts = self.stage(files, {'test_b_test': 'exit 1'})
    self.assertEqual([(start[0], start[1], start[2], start[3]['cwd']) for start in starts], [
        (
            'test_a_test', [sys.executable, '-B', passing
                           ], windows_probe.TRIAL_TEST_LIMIT_SECS, os.path.dirname(passing)
        ),
        (
            'test_b_test', [sys.executable, '-B', failing
                           ], windows_probe.TRIAL_TEST_LIMIT_SECS, os.path.dirname(failing)
        ),
    ])
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('test on trial: build_defs/dist/a_test.py: passed\n', report)
    self.assertIn('test on trial: engine/b_test.py: DID NOT PASS (exit 1)\n', report)
    self.assertIn('test on trial: build_defs/none_test.py: not there\n', report)

  def test_an_empty_list_is_said(self):
    self.assertEqual(self.stage((), {}), [])
    self.assertIn('no unit tests are on trial\n', self.report())

  def test_the_files_on_trial_are_files_of_the_checkout(self):
    # build/bazel/ -> build/ -> flutter/ -> engine/src -> engine -> the root.
    root = os.path.abspath(__file__)
    for _ in range(6):
      root = os.path.dirname(root)
    if not os.path.isdir(os.path.join(root, 'build_defs', 'dist')):
      self.skipTest('no checkout around the module')
    for file in windows_probe.TRIAL_TESTS:
      self.assertTrue(os.path.isfile(os.path.join(root, *file.split('/'))), file)


class ScriptTest(ProbeTestCase):
  """The script as the recipe runs it: it ends, and with status 0."""

  def script(self, arguments, limit=120):
    """Runs the script; its exit status and its output."""
    environment = dict(os.environ)
    environment['FLUTTER_LOGS_DIR'] = self.logs
    # The steps' output root, which the last stages look into: not this
    # machine's.
    environment['BAZEL_CI_HOME'] = os.path.join(self.directory, 'bazel_ci_home')
    result = subprocess.run([sys.executable, SCRIPT] + arguments,
                            stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL,
                            env=environment,
                            timeout=limit,
                            check=False)
    return result.returncode, result.stdout.decode('utf-8', errors='replace')

  def test_every_stage_left_out(self):
    status, output = self.script([
        '--engine-src', self.engine_src, '--skip',
        'machine,tools,gn,bazel,steps,install,resources,artifacts,converter,tests'
    ])
    self.assertEqual(status, 0, output)
    self.assertIn('#### summary', output)
    self.assertIn('#### summary', self.report())
    self.assertEqual(output.count(': left out (--skip)'), 10)
    self.assertNotIn('\n-- ', output)

  def test_the_stages_in_their_order(self):
    names = [
        'machine', 'tools', 'gn', 'bazel', 'steps', 'install', 'resources', 'converter', 'tests'
    ]
    status, output = self.script(['--engine-src', self.engine_src, '--skip', ','.join(names)])
    self.assertEqual(status, 0, output)
    # The install is of what the steps' stage built, and the resources'
    # stage reads what that stage built; the converter's is the longest of
    # the three after them; the unit tests on trial, which nothing waits
    # for, are the last.
    left_out = [
        line[len('#### '):].partition(':')[0]
        for line in output.splitlines()
        if line.startswith('#### ') and line.endswith(': left out (--skip)')
    ]
    self.assertEqual(left_out, names)

  def test_a_step_that_fails_leaves_the_status_at_0(self):
    self.addCleanup(os.environ.pop, 'WINDOWS_PROBE_TEST_RECORD', None)
    os.environ['WINDOWS_PROBE_TEST_RECORD'] = os.path.join(self.directory, 'steps.txt')
    failing = dict(BUILDER_TESTS[2], parameters=['test', '--exit-with=1'])
    lay_builder(self.engine_src, [failing])
    status, output = self.script([
        '--engine-src', self.engine_src, '--skip', 'machine,tools,gn,bazel,converter'
    ])
    self.assertEqual(status, 0, output)
    self.assertIn('#### steps', output)
    self.assertIn('-- step_1: exit 1', output)
    self.assertIn('#### summary', output)

  def test_the_stages_of_a_checkout_that_has_nothing(self):
    status, output = self.script(['--engine-src', self.engine_src, '--skip', 'bazel'])
    self.assertEqual(status, 0, output)
    self.assertIn('is not there: nothing to read', output)
    self.assertNotIn('EXCEPTION', output)
    # The stages after the builder's steps are reached all the same: the
    # install, which has no table to find its build in, and the resources.
    self.assertIn('#### install', output)
    self.assertIn('own install: not tried: ', output)
    self.assertIn('#### resources', output)
    # GN's DLL is looked for in the script's own build directory. (Read in
    # the report: on standard output a path's characters outside ASCII are
    # written another way.)
    gn_s = os.path.join(self.engine_src, 'out', 'ci', 'host_debug_unopt', 'vk_swiftshader.dll')
    self.assertIn('resources: vk_swiftshader.dll (gn): %s is not there\n' % gn_s, self.report())
    loader = os.path.join(os.path.dirname(gn_s), 'vulkan-1.dll')
    self.assertIn('resources: vulkan-1.dll (gn): %s is not there\n' % loader, self.report())
    # So are the files a Windows build ships, the last of them an archive.
    self.assertIn('#### artifacts', output)
    shell = os.path.join(os.path.dirname(gn_s), 'flutter_windows.dll')
    self.assertIn('artifacts: flutter_windows.dll (gn): %s is not there\n' % shell, self.report())
    archive = os.path.join(os.path.dirname(gn_s), 'zip_archives', 'windows-x64', 'font-subset.zip')
    self.assertIn(
        'artifacts: font-subset.zip (gn): %s is not there, or is no archive\n' % archive,
        self.report()
    )
    self.assertIn('#### converter', output)
    self.assertIn('-- converter_check: not started', output)
    # And the unit tests on trial, whose files such a checkout has not.
    self.assertIn('#### tests', output)
    for file in windows_probe.TRIAL_TESTS:
      self.assertIn('test on trial: %s: not there\n' % file, self.report())

  def test_an_argument_it_does_not_know(self):
    status, _ = self.script(['--no-such-argument'])
    self.assertEqual(status, 0)

  def test_the_watchdog_ends_a_script_that_hangs(self):
    hang = (
        'import sys, tempfile, time; sys.path.insert(0, %r); import windows_probe; '
        'tempfile.tempdir = %r; '
        'probe = windows_probe.Probe(%r, %r, 600); probe.watchdog(2); time.sleep(300)'
    ) % (os.path.dirname(SCRIPT), self.directory, self.engine_src, self.logs)
    started = time.time()
    result = subprocess.run([sys.executable, '-c', hang],
                            stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL,
                            timeout=120,
                            check=False)
    self.assertEqual(result.returncode, 0, result.stdout)
    self.assertLess(time.time() - started, 60)
    self.assertIn('WATCHDOG', self.report())


if __name__ == '__main__':
  unittest.main()
