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
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import windows_probe  # pylint: disable=wrong-import-position

SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'windows_probe.py')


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

  def test_this_process_is_no_bazel_server(self):
    self.assertFalse(windows_probe.is_bazel_server(os.getpid()))

  def test_end_servers_without_an_output_root(self):
    windows_probe.end_servers(self.probe(), os.path.join(self.directory, 'none'))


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


class ScriptTest(ProbeTestCase):
  """The script as the recipe runs it: it ends, and with status 0."""

  def script(self, arguments, limit=120):
    """Runs the script; its exit status and its output."""
    environment = dict(os.environ)
    environment['FLUTTER_LOGS_DIR'] = self.logs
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
        '--engine-src', self.engine_src, '--skip', 'machine,tools,gn,bazel'
    ])
    self.assertEqual(status, 0, output)
    self.assertIn('#### summary', output)
    self.assertIn('#### summary', self.report())

  def test_the_stages_of_a_checkout_that_has_nothing(self):
    status, output = self.script(['--engine-src', self.engine_src, '--skip', 'bazel'])
    self.assertEqual(status, 0, output)
    self.assertIn('is not there: nothing to read', output)
    self.assertNotIn('EXCEPTION', output)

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
