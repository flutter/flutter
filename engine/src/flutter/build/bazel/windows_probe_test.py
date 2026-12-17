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

# Suites of a round that has some for the probe (windows_probe.SUITES), which
# the tests of the stage's three commands put in the list's place.
SUITES_OF_A_ROUND = ['//engine/src/flutter/a:a_unittests', '//engine/src/flutter/b:b_binary']

# What a wrapped build's ninja says on a Windows machine when it goes on
# after its failures: two compiles that lack one header, a link, a script.
NINJA_SAID = '\n'.join([
    '[1/9] ACTION //flutter/third_party/dart/runtime/vm:gen_version(//build/toolchain/win:x64)',
    '[2/9] CXX obj/vm/libdart_vm_jit.os_win.obj',
    'FAILED: obj/vm/libdart_vm_jit.os_win.obj ',
    'ninja -t msvc -e environment.x64 -- ..\\..\\clang-cl.exe /c ../../vm/os_win.cc -Werror',
    "../../vm/os_win.cc(12,10): fatal error: 'windows.h' file not found",
    '   12 | #include <windows.h>',
    '1 error generated.',
    '[3/9] CXX obj/vm/libdart_vm_jit.thread_win.obj',
    'FAILED: obj/vm/libdart_vm_jit.thread_win.obj ',
    'ninja -t msvc -e environment.x64 -- ..\\..\\clang-cl.exe /c ../../vm/thread_win.cc',
    "../../vm/thread_win.cc(9,10): fatal error: 'windows.h' file not found",
    '1 error generated.',
    '[4/9] CXX obj/vm/libdart_vm_jit.ok.obj',
    '[5/9] LINK gen_snapshot.exe gen_snapshot.exe.pdb',
    'FAILED: gen_snapshot.exe gen_snapshot.exe.pdb ',
    'lld-link.exe /OUT:gen_snapshot.exe @gen_snapshot.exe.rsp',
    'lld-link: error: undefined symbol: Dart_Initialize',
    '[6/9] ACTION //flutter/third_party/dart/utils:platform(//build/toolchain/win:x64)',
    'FAILED: gen/platform.dill ',
    'python3.exe ../../build/gn_run_binary.py compile_platform',
    'Traceback (most recent call last):',
    "FileNotFoundError: [WinError 2] The system cannot find the file specified: 'dart.exe'",
    'ninja: build stopped: cannot make progress due to previous errors.',
    '',
])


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


class CiStepTest(ProbeTestCase):
  """The stage's last commands, bazel_ci.py's own: what the probe says of them."""

  def test_the_path_a_printed_command_names_for_the_actions(self):
    output = os.path.join(self.directory, 'output.txt')
    plain = 'C:\\vs\\sys64;C:\\git\\bin;C:\\Windows'
    spaced = 'C:\\vs\\sys64;C:\\Program Files\\Git\\bin;C:\\Windows'
    cases = (
        ('bazelisk test --config=ci --action_env=PATH=%s --host_action_env=PATH=%s //a:b', plain),
        # Windows' quotes around a word with a space.
        ('bazelisk test "--action_env=PATH=%s" "--host_action_env=PATH=%s" //a:b', spaced),
    )
    for command, named in cases:
      with open(output, 'w', encoding='utf-8') as stream:
        stream.write('before\nbazel_ci.py: ' + command % (named, named) + '\nafter\n')
      self.assertEqual(windows_probe.named_action_path(output), named)
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write('bazel_ci.py: bazelisk test --config=ci //a:b\n')
    self.assertIsNone(windows_probe.named_action_path(output))
    self.assertIsNone(windows_probe.named_action_path(os.path.join(self.directory, 'none.txt')))

  def test_the_ci_step_holds_the_named_path_against_the_one_read(self):
    # A stand-in for bazel_ci.py that prints a command as the real one does.
    target = os.path.join(self.engine_src, 'flutter', 'build', 'bazel')
    os.makedirs(target)
    named = 'C:\\vs\\sys64;C:\\git\\bin;C:\\Windows'
    command = 'bazelisk test --action_env=PATH=%s --host_action_env=PATH=%s //a:b' % (named, named)
    with open(os.path.join(target, 'bazel_ci.py'), 'w', encoding='utf-8') as stream:
      stream.write('print(%r)\n' % ('bazel_ci.py: ' + command))
    probe = self.probe()
    home = os.path.join(self.directory, 'home')
    cases = (
        (named, 'it is the one read in the scratch workspace, with the runtime before it'),
        (named.upper(), 'it is the one read in the scratch workspace but for the case'),
        ('C:\\Windows', 'it is NOT the one read in the scratch workspace: C:\\Windows'),
        (None, 'no PATH was read in the scratch workspace to hold it against'),
    )
    for read, said in cases:
      self.assertNotIn(said, self.report())
      windows_probe.ci_step(probe, home, os.path.join(home, 'o'), read)
      self.assertIn(said, self.report())
    self.assertIn('the PATH bazel_ci.py named for the actions: ' + named, self.report())

  @unittest.mock.patch.object(windows_probe, 'SUITES', SUITES_OF_A_ROUND)
  def test_on_a_bot_the_disk_cache_is_the_one_of_the_builders_steps(self):
    # The cache's place, found as bazel_ci.py finds the task's temporary
    # directory.
    task = os.path.join(self.directory, 'task')
    os.makedirs(task)
    context = os.path.join(task, 'luci_context.json')
    cache = os.path.join(task, 'bazel_ci', 'disk_cache')
    self.assertIsNone(windows_probe.step_disk_cache({'TMPDIR': task}))
    self.assertEqual(
        windows_probe.step_disk_cache({'LUCI_CONTEXT': context, 'TMPDIR': task}), cache
    )
    self.assertEqual(windows_probe.step_disk_cache({'LUCI_CONTEXT': context}), cache)
    # A stand-in for bazel_ci.py that keeps the words it was given, a call a
    # line, in a file. (The report shows a bounded piece of each line of a
    # command's output, and these words name the test's temporary directory
    # twice, however long its path is.) On a bot each command of the stage
    # names that cache after the stage's other options, off a bot none does.
    target = os.path.join(self.engine_src, 'flutter', 'build', 'bazel')
    os.makedirs(target)
    kept = os.path.join(self.directory, 'words.txt')
    with open(os.path.join(target, 'bazel_ci.py'), 'w', encoding='utf-8') as stream:
      stream.write(
          'import json\nimport sys\n'
          'with open(%r, "a", encoding="utf-8") as stream:\n'
          '  stream.write(json.dumps(sys.argv[1:]) + "\\n")\n'
          'print("%%d words" %% (len(sys.argv) - 1))\n' % kept
      )
    probe = self.probe()
    home = os.path.join(self.directory, 'home')

    def calls():
      with open(kept, encoding='utf-8') as stream:
        return [json.loads(line) for line in stream]

    with unittest.mock.patch.dict(os.environ, {'LUCI_CONTEXT': context, 'TMPDIR': task}):
      windows_probe.ci_step(probe, home, os.path.join(home, 'o'), None)
    on_a_bot = calls()
    self.assertEqual(len(on_a_bot), 3, self.report())
    for words in on_a_bot:
      before = words.index('--experimental_convenience_symlinks=ignore')
      self.assertEqual(words[before + 1], '--disk_cache=%s' % cache)
      self.assertTrue(words[before + 2].startswith('-'), words)
    with unittest.mock.patch.dict(os.environ):
      os.environ.pop('LUCI_CONTEXT', None)
      windows_probe.ci_step(probe, home, os.path.join(home, 'o'), None)
    off_a_bot = calls()[3:]
    self.assertEqual(len(off_a_bot), 3, self.report())
    for words in off_a_bot:
      self.assertEqual([word for word in words if word.startswith('--disk_cache=')], [])

  def stand_in_ci(self, kept, failing=None):
    """A stand-in for bazel_ci.py that keeps its words, a call a line, and fails for a label."""
    target = os.path.join(self.engine_src, 'flutter', 'build', 'bazel')
    os.makedirs(target)
    with open(os.path.join(target, 'bazel_ci.py'), 'w', encoding='utf-8') as stream:
      stream.write(
          'import json\nimport sys\n'
          'with open(%r, "a", encoding="utf-8") as stream:\n'
          '  stream.write(json.dumps(sys.argv[1:]) + "\\n")\n'
          'sys.exit(1 if %r in sys.argv else 0)\n' % (kept, failing)
      )

  @unittest.mock.patch.object(windows_probe, 'SUITES', [])
  def test_without_suites_the_vm_follows_the_builds_own_tests(self):
    kept = os.path.join(self.directory, 'words.txt')
    self.stand_in_ci(kept)
    probe = self.probe()
    home = os.path.join(self.directory, 'home')
    windows_probe.ci_step(probe, home, os.path.join(home, 'o'), None)
    with open(kept, encoding='utf-8') as stream:
      calls = [json.loads(line) for line in stream]
    self.assertEqual([words[-1] for words in calls],
                     [windows_probe.CI_TESTS, windows_probe.VM_TEST])
    report = self.report()
    self.assertNotIn('ci_step_suites', report)
    # Before the VM's build, the prebuilt SDK's programs by this host's
    # names (the checkout of the test has none); after one that passed, no
    # ninja of the probe's.
    self.assertIn(os.path.join(self.engine_src, windows_probe.BOOTSTRAP_SDK_BIN) + ':', report)
    self.assertLess(report.index(windows_probe.BOOTSTRAP_SDK_BIN), report.index('-- ci_step_vm:'))
    self.assertNotIn('ninja once more', report)

  def test_after_a_vm_build_that_failed_its_ninja_goes_on(self):
    kept = os.path.join(self.directory, 'words.txt')
    self.stand_in_ci(kept, failing=windows_probe.VM_TEST)
    probe = self.probe()
    home = os.path.join(self.directory, 'home')
    # What the failed build left, where a Windows host's has it; the first
    # stopped in GN, the second has a build.ninja.
    base = os.path.join(home, windows_probe.CI_OUTPUT_ROOT, 'h', 'gn')
    in_gn = os.path.join(base, '0123abcd')
    in_ninja = os.path.join(base, '4567cdef')
    for scratch in (in_gn, in_ninja):
      os.makedirs(os.path.join(scratch, 'root', 'out', 'bazel'))
    with open(os.path.join(in_ninja, 'root', 'out', 'bazel', 'build.ninja'), 'w', encoding='utf-8'):
      pass
    went_on = []

    def goes_on(_, scratch, environment, index=0):
      went_on.append((scratch, index, environment.get('BAZEL_CI_HOME')))
      return None if scratch == in_gn else 'exit 1'

    with unittest.mock.patch.object(windows_probe, 'ninja_goes_on', side_effect=goes_on):
      windows_probe.ci_step(probe, home, os.path.join(home, 'o'), None)
    report = self.report()
    self.assertIn('-- ci_step_vm: exit 1', report)
    self.assertEqual(went_on, [(in_gn, 0, home), (in_ninja, 1, home)])
    said = "the wrapped build's ninja once more in %s, not stopping at a failure:"
    self.assertLess(report.index(said % in_gn), report.index(said % in_ninja))
    self.assertNotIn('EXCEPTION', report)


class RbeStepTest(ProbeTestCase):
  """The stage's commands with `--rbe`: when they run, their words, what is kept of their output."""

  IMAGE = 'docker://registry.example/windows@sha256:' + '0123456789abcdef' * 4
  OPTIONS = ['--experimental_convenience_symlinks=ignore', '-c', 'dbg']
  LABELS = [windows_probe.ENGINE_TEST, '//engine/src/flutter/a:a_unittests', windows_probe.VM_TEST]

  def checkout(self, said='', failing=None, workers=True, step=True):
    """A checkout for the commands; the file in which its stand-in for bazel_ci.py keeps its words.

    The stand-in keeps the words it was given and the home it was named, a
    call a line, says `said` and fails for the label `failing`. With
    `workers`, the reclient configuration that names them; with `step`, a
    builder file whose second step of bazel_ci.py is the engine's.
    """
    kept = os.path.join(self.directory, 'words.txt')
    flutter = os.path.join(self.engine_src, 'flutter')
    for directory in (('build', 'bazel'), ('build', 'rbe'), ('ci', 'builders', 'standalone')):
      os.makedirs(os.path.join(flutter, *directory))
    with open(os.path.join(flutter, 'build', 'bazel', 'bazel_ci.py'), 'w',
              encoding='utf-8') as stream:
      stream.write(
          'import json\nimport os\nimport sys\n'
          'with open(%r, "a", encoding="utf-8") as stream:\n'
          '  call = {"home": os.environ.get("BAZEL_CI_HOME"), "words": sys.argv[1:]}\n'
          '  stream.write(json.dumps(call) + "\\n")\n'
          'print(%r)\n'
          'sys.exit(1 if %r in sys.argv else 0)\n' % (kept, said, failing)
      )
    if workers:
      with open(os.path.join(flutter, 'build', 'rbe', 'rewrapper-windows-x64.cfg'), 'w',
                encoding='utf-8') as stream:
        stream.write('platform=container-image=%s,OSFamily=Windows\n' % self.IMAGE)
    if step:
      script = 'flutter/build/bazel/bazel_ci.py'
      tests = [
          {'script': 'flutter/testing/run_tests.py', 'parameters': ['--type', 'engine']},
          {'script': script, 'parameters': ['test', '//build_defs:tests']},
          {'script': script, 'parameters': ['test'] + self.OPTIONS + self.LABELS},
      ]
      with open(os.path.join(self.engine_src, windows_probe.BUILDER_FILE), 'w',
                encoding='utf-8') as stream:
        json.dump({'name': 'a builder', 'tests': tests}, stream)
    return kept

  def tried(self, kept, budget=600):
    """Runs the commands as on a Windows host; the home, and the stand-in's calls."""
    home = os.path.join(self.directory, 'home')
    probe = self.probe(budget)
    windows_probe.rbe_step(probe, home, os.path.join(home, 'o'), windows=True)
    try:
      with open(kept, encoding='utf-8') as stream:
        return home, [json.loads(line) for line in stream]
    except OSError:
      return home, []

  def test_the_builders_step_is_the_one_with_the_engines_suite(self):
    self.assertEqual(windows_probe.engine_step(self.engine_src), [])
    self.checkout()
    self.assertEqual(windows_probe.engine_step(self.engine_src), self.OPTIONS + self.LABELS)
    # A file that is no builder file, or one without such a step.
    without = {
        'tests': [
            7, {'script': 'bazel_ci.py'},
            {'script': 'bazel_ci.py', 'parameters': ['test', '//a:b']}
        ]
    }
    for text in ('', '[]', '{"tests": 7}', json.dumps(without)):
      with open(os.path.join(self.engine_src, windows_probe.BUILDER_FILE), 'w',
                encoding='utf-8') as stream:
        stream.write(text)
      self.assertEqual(windows_probe.engine_step(self.engine_src), [], text)

  def test_one_suite_then_the_steps_targets_then_its_own_command(self):
    home, calls = self.tried(self.checkout())
    self.assertEqual(len(calls), 3, self.report())
    for call in calls:
      words = call['words']
      self.assertEqual(call['home'], home)
      self.assertEqual(words[:3], ['test', '--rbe', '--lockfile_mode=off'])
      self.assertEqual(
          words[3], '--repository_cache=' + os.path.join(home, 'o', 'cache', 'repos', 'v1')
      )
      self.assertEqual(words[4:7], self.OPTIONS)
    # The two that measure: after the step's own options, no disk cache and
    # no local fallback.
    measured = ['--disk_cache=', '--noremote_local_fallback', '--keep_going']
    suite, step, real = [call['words'][7:] for call in calls]
    self.assertEqual(suite, measured + [windows_probe.ENGINE_TEST])
    # The step's labels but for the Dart VM's test.
    self.assertEqual(step, measured + self.LABELS[:2])
    # The step's own command: every label, the config's own fallback, and
    # off a bot bazel_ci.py's own disk cache.
    self.assertEqual(real, ['--keep_going'] + self.LABELS)
    report = self.report()
    self.assertIn("the workers' platform has the properties: container-image OSFamily", report)
    self.assertLess(report.index('-- rbe_suite: exit 0'), report.index('-- rbe_step: exit 0'))
    self.assertLess(report.index('-- rbe_step: exit 0'), report.index('-- rbe_real: exit 0'))
    self.assertNotIn('EXCEPTION', report)

  def test_on_a_bot_its_own_command_names_the_steps_disk_cache(self):
    task = os.path.join(self.directory, 'task')
    os.makedirs(task)
    bot = {'LUCI_CONTEXT': os.path.join(task, 'luci_context.json'), 'TMPDIR': task}
    kept = self.checkout()
    with unittest.mock.patch.dict(os.environ, bot):
      _, calls = self.tried(kept)
    self.assertEqual(len(calls), 3, self.report())

    def cache(call):
      return [word for word in call['words'] if word.startswith('--disk_cache=')]

    shared = '--disk_cache=' + os.path.join(task, 'bazel_ci', 'disk_cache')
    self.assertEqual([cache(call) for call in calls],
                     [['--disk_cache='], ['--disk_cache='], [shared]])
    self.assertNotIn('--noremote_local_fallback', calls[2]['words'])

  def test_a_suite_that_does_not_pass_ends_it(self):
    _, calls = self.tried(self.checkout(failing=windows_probe.ENGINE_TEST))
    self.assertEqual(len(calls), 1)
    report = self.report()
    self.assertIn('-- rbe_suite: exit 1', report)
    self.assertIn('   0 line(s) of the output name an error\n', report)
    self.assertIn('rbe_suite did not pass that way: what would follow it is not tried', report)
    self.assertNotIn('-- rbe_step:', report)

  def test_targets_that_do_not_pass_end_it_before_the_third(self):
    _, calls = self.tried(self.checkout(failing=self.LABELS[1]))
    self.assertEqual(len(calls), 2)
    report = self.report()
    self.assertIn('-- rbe_suite: exit 0', report)
    self.assertIn('-- rbe_step: exit 1', report)
    self.assertIn('rbe_step did not pass that way: what would follow it is not tried', report)
    self.assertNotIn('-- rbe_real:', report)

  def test_the_first_error_of_an_output_with_what_follows(self):
    output = os.path.join(self.directory, 'output.txt')
    with open(output, 'w', encoding='utf-8') as stream:
      stream.write(
          '(10:00:00) INFO: Analyzed 1 target\n'
          '(10:00:01) ERROR: a/BUILD.bazel:1:1: Compiling a.cc failed: (Exit 1)\n'
          '  clang-cl.exe @a.params\n'
          'fatal error: no such file\n'
          '(10:00:02) ERROR: b/BUILD.bazel:2:2: Compiling b.cc failed: (Exit 1)\n'
          '(10:00:03) INFO: Elapsed time: 3 s\n'
      )
    probe = self.probe()
    windows_probe.first_error(probe, output, count=3)
    windows_probe.first_error(probe, os.path.join(self.directory, 'none.txt'))
    report = self.report()
    self.assertIn(
        '   2 line(s) of the output name an error\n'
        '   the first of them, with what follows it:\n'
        '   | (10:00:01) ERROR: a/BUILD.bazel:1:1: Compiling a.cc failed: (Exit 1)\n'
        '   |   clang-cl.exe @a.params\n'
        '   | fatal error: no such file\n'
        '   (no output: ', report
    )
    self.assertNotIn('b.cc', report)

  def test_the_platforms_values_are_in_no_report_and_no_log(self):
    # A service that quotes the platform it refuses: the property, the
    # image, the image without its scheme, its digest.
    image = self.IMAGE
    parts = (image, image.split('://')[1], image.split('@')[1])
    said = 'ERROR: no worker for container-image=%s (%s; %s; %s)' % ((image,) + parts)
    self.tried(self.checkout(said=said, failing=windows_probe.ENGINE_TEST))
    report = self.report()
    # Once at the output's end, once as its first error.
    quoted = 'ERROR: no worker for (not printed) ((not printed); (not printed); (not printed))'
    self.assertEqual(report.count(quoted), 2, report)
    names = os.listdir(self.logs)
    self.assertIn(windows_probe.PREFIX + 'rbe_suite.txt', names)
    for name in names:
      with open(os.path.join(self.logs, name), encoding='utf-8') as stream:
        text = stream.read()
      for part in parts + (image.split('@')[0],):
        self.assertNotIn(part, text, name)

  def test_it_is_not_tried_on_another_host(self):
    kept = self.checkout()
    home = os.path.join(self.directory, 'home')
    windows_probe.rbe_step(self.probe(), home, os.path.join(home, 'o'), windows=False)
    self.assertFalse(os.path.exists(kept))
    self.assertIn('is not tried: it is another config on this host', self.report())

  def test_when_the_time_is_up_nothing_runs(self):
    _, calls = self.tried(self.checkout(), budget=0)
    self.assertEqual(calls, [])
    report = self.report()
    self.assertIn('-- rbe_suite: not run, the time is up', report)
    self.assertNotIn('did not pass that way', report)
    self.assertNotIn('name an error', report)
    self.assertNotIn('rbe_step', report)

  def test_it_is_not_tried_without_the_builders_step(self):
    _, calls = self.tried(self.checkout(step=False))
    self.assertEqual(calls, [])
    self.assertIn('is not tried: no bazel_ci.py, or no step of ', self.report())

  def test_it_is_not_tried_in_a_checkout_that_names_no_workers(self):
    _, calls = self.tried(self.checkout(workers=False))
    self.assertEqual(calls, [])
    report = self.report()
    self.assertIn("the workers' platform has the properties: \n", report)
    self.assertIn('is not tried: the checkout names no workers', report)


class FailedEdgesTest(unittest.TestCase):
  """What the probe reads in the output of a ninja that went on."""

  def test_the_edges_the_kinds_of_error_and_the_first_edge(self):
    edges, kinds, first = windows_probe.failed_edges(NINJA_SAID)
    self.assertEqual(
        edges, [
            'obj/vm/libdart_vm_jit.os_win.obj', 'obj/vm/libdart_vm_jit.thread_win.obj',
            'gen_snapshot.exe gen_snapshot.exe.pdb', 'gen/platform.dill'
        ]
    )
    # One cause, one line: the two compiles lack the same header. Neither
    # the command's -Werror nor clang's count of errors is a message.
    self.assertEqual(
        kinds, [
            ("fatal error: 'windows.h' file not found", 2, 'obj/vm/libdart_vm_jit.os_win.obj'),
            (
                'error: undefined symbol: Dart_Initialize', 1,
                'gen_snapshot.exe gen_snapshot.exe.pdb'
            ),
            (
                'FileNotFoundError: [WinError 2] The system cannot find the file specified: '
                "'dart.exe'", 1, 'gen/platform.dill'
            ),
        ]
    )
    self.assertEqual(first, NINJA_SAID.splitlines()[2:7])

  def test_an_output_without_a_failure(self):
    self.assertEqual(
        windows_probe.failed_edges('[1/2] CXX obj/a.obj\nninja: error: unknown target\n'),
        ([], [], [])
    )
    self.assertEqual(windows_probe.failed_edges(''), ([], [], []))


class WrappedBuildsTest(ProbeTestCase):
  """What the probe says of the wrapped GN builds an output root holds."""

  def setUp(self):
    super().setUp()
    # Short names: a Windows machine that is not set up for long paths runs
    # these too, under a test's temporary directory.
    self.output_root = os.path.join(self.directory, 'o')

  def scratch(self, *where, files=None):
    """A wrapped build's directory at `where` in an output base; `files` in its build directory."""
    scratch = os.path.join(self.output_root, 'h', *where)
    out = os.path.join(scratch, 'root', 'out', 'bazel')
    os.makedirs(out)
    for file_name, text in (files or {}).items():
      # As written: text mode would end a line with CR LF on Windows, and
      # the probe says sizes.
      with open(os.path.join(out, file_name), 'w', encoding='utf-8', newline='') as stream:
        stream.write(text)
    return scratch

  def beside(self, configuration, name, files=None):
    """One where gn_build.py's rule puts it: beside the action's outputs."""
    return self.scratch(
        'execroot',
        '_main',
        'bazel-out',
        configuration,
        'bin',
        windows_probe.WRAP_PACKAGE,
        name + '.gn',
        files=files
    )

  def stand_in_gn(self):
    """Puts a stand-in for GN in the checkout: it says where it runs and what it was given."""
    directory = os.path.join(self.engine_src, 'flutter', 'third_party', 'gn')
    os.makedirs(directory)
    path = os.path.join(directory, 'gn')
    with open(path, 'w', encoding='utf-8') as stream:
      stream.write(
          '#!/bin/sh\n'
          'test -d out/bazel && echo "started in a root"\n'
          'printf \'%s\\n\' "$*" \'dart_target_arch = "x64"\'\n'
      )
    os.chmod(path, 0o755)

  def test_an_output_root_without_a_wrapped_build(self):
    # A file of the directories' suffix is none of them.
    package = os.path.dirname(self.beside('c1', 'a'))
    shutil.rmtree(os.path.join(package, 'a.gn'))
    with open(os.path.join(package, 'BUILD.gn'), 'w', encoding='utf-8'):
      pass
    probe = self.probe()
    windows_probe.wrapped_builds(probe, self.output_root)
    windows_probe.wrapped_builds(probe, os.path.join(self.directory, 'none'))
    report = self.report()
    self.assertIn('no wrapped GN build left its directory under ' + self.output_root, report)
    self.assertIn(
        'no wrapped GN build left its directory under ' + os.path.join(self.directory, 'none'),
        report
    )
    self.assertNotIn('a wrapped GN build left', report)

  def test_what_a_build_that_stopped_in_gn_left(self):
    # GN's generation failed: its arguments are there, nothing of ninja's;
    # and the checkout of the test has no GN to ask. The directory is where
    # a Windows host's build has it, at the output base.
    scratch = self.scratch('gn', '0123abcd', files={'args.gn': 'target_os = "win"\n'})
    probe = self.probe()
    windows_probe.wrapped_builds(probe, self.output_root)
    report = self.report()
    self.assertIn('a wrapped GN build left %s (%d characters)' % (scratch, len(scratch)), report)
    self.assertIn('   args.gn: 18 bytes', report)
    for name in ('build.ninja', 'toolchain.ninja', 'environment.x64'):
      self.assertIn('   %s: not there' % name, report)
    self.assertIn('   | target_os = "win"', report)
    self.assertIn("   the end of ninja's log:\n   (no output: ", report)
    self.assertNotIn('wrapped_gn_args', report)

  def test_the_environment_file_of_a_build_past_the_toolchain(self):
    # GN's toolchain script wrote its environment file: the toolchain's
    # variables of it are said, and no other.
    environment = 'PATH=C:\\vs\\bin;C:\\Windows\0PATHEXT=.COM;.EXE\0TMP=C:\\secret\\tmp\0\0'
    self.scratch('gn', '0123abcd', files={'environment.x64': environment})
    probe = self.probe()
    windows_probe.wrapped_builds(probe, self.output_root)
    report = self.report()
    self.assertIn('   environment.x64: %d bytes' % len(environment), report)
    self.assertIn(
        'environment.x64:\n'
        '  PATH=\n     C:\\vs\\bin\n     C:\\Windows\n'
        '  PATHEXT=\n     .COM\n     .EXE\n', report
    )
    self.assertNotIn('secret', report)

  def test_the_release_the_wrap_is_given(self):
    # @win_toolchain's package.bzl, where a build's output base has the
    # repository; an output root without one.
    probe = self.probe()
    windows_probe.toolchain_release(probe, self.output_root)
    self.assertIn('no package.bzl of @win_toolchain under ' + self.output_root, self.report())
    repository = os.path.join(self.output_root, 'h', 'external', '+synced_deps+win_toolchain')
    os.makedirs(repository)
    with open(os.path.join(repository, 'package.bzl'), 'w', encoding='utf-8') as stream:
      stream.write('"""The package."""\n\n# The release.\nVS_VERSION = "2022"\n')
    windows_probe.toolchain_release(probe, self.output_root)
    self.assertIn('@win_toolchain\'s package.bzl says: VS_VERSION = "2022"\n', self.report())

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the stand-in for GN is a shell script')
  def test_gn_is_asked_for_the_arguments_its_files_declare(self):
    files = {'args.gn': 'is_debug = true\n', 'build.ninja': 'rule cxx\n', 'environment.x64': 'e'}
    first = self.beside('c1', 'a', files)
    with open(os.path.join(first, 'ninja.log'), 'w', encoding='utf-8') as stream:
      stream.write('[1/2] CXX obj/a.obj\nFAILED: obj/b.obj\n')
    second = self.beside('c2', 'a', files)
    # Beside the outputs and at the output base, in the order of their paths.
    third = self.scratch('gn', '0123abcd', files=files)
    self.stand_in_gn()
    probe = self.probe()
    windows_probe.wrapped_builds(probe, self.output_root)
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('3 wrapped GN builds left a directory: the first two are read', report)
    self.assertIn('a wrapped GN build left %s (' % first, report)
    self.assertIn('a wrapped GN build left %s (' % second, report)
    self.assertNotIn(third, report)
    self.assertIn('   build.ninja: 9 bytes', report)
    self.assertIn('   toolchain.ninja: not there', report)
    self.assertIn('   environment.x64: 1 bytes', report)
    self.assertIn('   | FAILED: obj/b.obj', report)
    # GN is started in the build's root, on its build directory, with the
    # switches gn_build.py gives it.
    for name, scratch in (('wrapped_gn_args', first), ('wrapped_gn_args_1', second)):
      root = os.path.join(scratch, 'root')
      out = os.path.join(root, 'out', 'bazel')
      asked = 'args %s --list --short --root=%s --root-target=%s --script-executable=%s' % (
          out, root, windows_probe.WRAP_ROOT_TARGET, sys.executable
      )
      self.assertIn('-- %s: exit 0' % name, report)
      with open(os.path.join(self.logs, windows_probe.PREFIX + name + '.txt'),
                encoding='utf-8') as stream:
        said = stream.read().splitlines()
      self.assertEqual(said, ['started in a root', asked, 'dart_target_arch = "x64"'])
    self.assertIn('   | dart_target_arch = "x64"', report)

  def stand_in_ninja(self, said, status):
    """Puts a stand-in for ninja in the checkout: its words, then `said`; it ends with `status`."""
    directory = os.path.join(self.directory, 'third_party', 'ninja')
    os.makedirs(directory)
    text = os.path.join(directory, 'said.txt')
    with open(text, 'w', encoding='utf-8') as stream:
      stream.write(said)
    path = os.path.join(directory, 'ninja')
    with open(path, 'w', encoding='utf-8') as stream:
      stream.write('#!/bin/sh\nprintf \'%%s\\n\' "$*"\ncat "%s"\nexit %d\n' % (text, status))
    os.chmod(path, 0o755)

  def test_ninja_has_nothing_to_go_on_with_where_gn_did_not_finish(self):
    scratch = self.scratch('gn', '0123abcd', files={'args.gn': 'target_os = "win"\n'})
    probe = self.probe()
    self.assertIsNone(windows_probe.ninja_goes_on(probe, scratch, dict(os.environ)))
    self.assertIn('no build.ninja there: GN did not finish', self.report())
    # With a build.ninja, and no ninja in the checkout or on PATH.
    scratch = self.scratch('gn', '4567cdef', files={'build.ninja': 'rule cxx\n'})
    with unittest.mock.patch.object(windows_probe, 'find_ninja', return_value=None):
      self.assertIsNone(windows_probe.ninja_goes_on(probe, scratch, dict(os.environ)))
    self.assertIn('no ninja to go on with', self.report())
    self.assertNotIn('-- wrapped_ninja', self.report())

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the stand-in for ninja is a shell script')
  def test_ninja_goes_on_and_every_failure_comes_home(self):
    scratch = self.scratch('gn', '0123abcd', files={'build.ninja': 'rule cxx\n'})
    out = os.path.join(scratch, 'root', 'out', 'bazel')
    self.stand_in_ninja(NINJA_SAID, 1)
    probe = self.probe()
    self.assertEqual(windows_probe.ninja_goes_on(probe, scratch, dict(os.environ)), 'exit 1')
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- wrapped_ninja: exit 1', report)
    self.assertIn('   4 failed edge(s); 3 kind(s) of error', report)
    self.assertIn(
        "        2 x fatal error: 'windows.h' file not found "
        '(first in: obj/vm/libdart_vm_jit.os_win.obj)', report
    )
    self.assertIn(
        '        1 x error: undefined symbol: Dart_Initialize '
        '(first in: gen_snapshot.exe gen_snapshot.exe.pdb)', report
    )
    self.assertIn('   the first failed edge, as ninja said it:', report)
    self.assertIn('   | FAILED: obj/vm/libdart_vm_jit.os_win.obj', report)
    self.assertIn('   |    12 | #include <windows.h>', report)
    # The second edge is in the file, not in the report.
    self.assertNotIn('thread_win.cc(9,10)', report)
    # The whole output goes home as a file; it begins with the words ninja
    # was given: the build directory, no stop at a failure, the wrap's target.
    with zipfile.ZipFile(os.path.join(self.logs,
                                      windows_probe.PREFIX + 'wrapped_ninja.zip')) as kept:
      said = kept.read(windows_probe.PREFIX + 'wrapped_ninja.txt').decode('utf-8')
    self.assertEqual(said.splitlines()[0], '-C %s -k 0 %s' % (out, windows_probe.WRAP_NINJA_TARGET))
    self.assertEqual(said.splitlines()[1:], NINJA_SAID.splitlines())
    self.assertFalse(
        os.path.exists(os.path.join(self.logs, windows_probe.PREFIX + 'wrapped_ninja.txt'))
    )

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the stand-in for ninja is a shell script')
  def test_a_ninja_with_nothing_left_to_fail(self):
    scratch = self.scratch('gn', '0123abcd', files={'build.ninja': 'rule cxx\n'})
    self.stand_in_ninja('ninja: no work to do.\n', 0)
    probe = self.probe()
    self.assertEqual(
        windows_probe.ninja_goes_on(probe, scratch, dict(os.environ), index=1), 'exit 0'
    )
    report = self.report()
    self.assertIn('-- wrapped_ninja_1: exit 0', report)
    self.assertIn('   0 failed edge(s); 0 kind(s) of error', report)
    self.assertIn('   | ninja: no work to do.', report)
    self.assertNotIn('the first failed edge', report)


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
    # The checkout of the test has no bazel_ci.py: its step waits for one.
    self.assertIn('bazel_ci.py is not there: its step is not tried', report)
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

  @unittest.mock.patch.object(windows_probe, 'SUITES', SUITES_OF_A_ROUND)
  def test_the_ci_step_is_bazel_ci_s_own_command(self):
    # The real bazel_ci.py in the stand-in checkout: it finds the stand-in
    # for bazelisk there, which also records what it was started with.
    target = os.path.join(self.engine_src, 'flutter', 'build', 'bazel')
    os.makedirs(target)
    shutil.copy(os.path.join(os.path.dirname(SCRIPT), 'bazel_ci.py'), target)
    self.bazelisk(
        'printf \'%s\\n\' "home=$BAZELISK_HOME ci=$BAZEL_CI_HOME '
        'metadata=${GCE_METADATA_HOST:-none}" >> "$WINDOWS_PROBE_TEST_RECORD"'
    )
    probe = self.probe()
    output_root = os.path.join(self.home, 'o')
    with unittest.mock.patch.dict(os.environ, {'GCE_METADATA_HOST': '127.0.0.1:38553'}):
      for name in ('LUCI_CONTEXT', 'FLUTTER_LOGS_DIR', 'BAZEL_CI_HOME'):
        os.environ.pop(name, None)
      probe.stage('ci', windows_probe.ci_step, probe, self.home, output_root, 'C:\\Windows')
    report = self.report()
    self.assertNotIn('EXCEPTION', report)
    self.assertIn('-- ci_step: exit 0', report)
    self.assertIn('-- ci_step_suites: exit 0', report)
    self.assertIn('-- ci_step_vm: exit 0', report)
    # What is a step of the builder's own is not the probe's any more.
    for name in ('ci_step_engine_test', 'ci_step_impellerc', 'ci_step_font_subset'):
      self.assertNotIn(name, report)
    commands = self.commands()
    # Three times -- the build's own tests, the suites without a Dart VM,
    # the wrapped build of the VM with its test -- bazelisk's download of
    # Bazel is asked for and the tests are run: each time with bazel_ci.py's
    # state under the stage's home, where bazelisk's download is the stage's
    # own, and with the task's environment as it is.
    started = 'home=%s ci=%s metadata=127.0.0.1:38553' % (
        os.path.join(self.home, 'bazelisk'), self.home
    )
    self.assertEqual(len(commands), 12, commands)
    self.assertEqual(commands[0::4], ['--version'] * 3)
    self.assertEqual(commands[1::2], [started] * 6)
    ci_root = os.path.join(self.home, windows_probe.CI_OUTPUT_ROOT)
    # The checkout and the home directory are left as they are, and off a
    # bot the disk cache is the one bazel_ci.py names; the labels are the
    # ones of a Linux bot's step, then the port's targets that have not
    # passed on a Windows machine, the wrapped build last.
    kept_out = (
        ' --lockfile_mode=off --repository_cache=%s --experimental_convenience_symlinks=ignore ' %
        os.path.join(output_root, 'cache', 'repos', 'v1')
    )
    labels_of = (
        '--keep_going //build_defs:tests',
        '-c dbg --keep_going ' + ' '.join(windows_probe.SUITES),
        '-c dbg --keep_going ' + windows_probe.VM_TEST,
    )
    self.assertEqual(windows_probe.SUITES, SUITES_OF_A_ROUND)
    tests = commands[2::4]
    self.assertEqual(len(tests), len(labels_of))
    for command, labels in zip(tests, labels_of):
      self.assertTrue(
          command.startswith('--output_user_root=%s test --config=ci ' % ci_root), command
      )
      self.assertTrue(command.endswith(kept_out + labels), command)
      self.assertEqual(command.count('--disk_cache='), 1, command)
    # This host is no Windows one: bazel_ci.py names no PATH here.
    self.assertIn('bazel_ci.py named no PATH for the actions', report)
    # The stand-in built nothing: there is no wrapped build to speak of.
    self.assertIn('no wrapped GN build left its directory under ' + ci_root, report)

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
