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
import bazel_ci  # pylint: disable=wrong-import-position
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


class CompilerPlaceTest(ProbeTestCase):
  """Where a wrapped build's compiler is, a file of its own or a link, and what it is asked."""

  def place(self, linked=False):
    """A build's directories with a compiler in the root; the proxy's, the compiler, its real path.

    With `linked` the compiler and one of its headers are links into another
    directory, as a wrapped build's root has them. The compiler is a script
    that says a word and its own words.
    """
    # By the directory's real path: a temporary directory is a link itself
    # on some hosts, and the compiler's real path is told from its path.
    base = os.path.realpath(self.directory)
    scratch = os.path.join(base, 'gn', '0123abcd')
    proxy = os.path.join(scratch, 'reproxy')
    clang = os.path.join(scratch, 'root', 'flutter', 'buildtools', 'host', 'clang')
    real = os.path.join(base, 'checkout', 'clang') if linked else clang
    for directory in (proxy, os.path.join(clang, 'bin'), os.path.join(real, 'bin')):
      os.makedirs(directory, exist_ok=True)
    for directory in {clang, real}:
      os.makedirs(os.path.join(directory, 'lib', 'clang', '24', 'include'))
    files = (
        os.path.join('bin', 'clang-cl'), os.path.join('lib', 'clang', '24', 'include', 'stddef.h')
    )
    with open(os.path.join(real, files[0]), 'w', encoding='utf-8') as stream:
      stream.write('#!/bin/sh\necho "its own directory $*"\n')
    os.chmod(os.path.join(real, files[0]), 0o755)
    with open(os.path.join(real, files[1]), 'w', encoding='utf-8') as stream:
      stream.write('// a header\n')
    if linked:
      for name in files:
        try:
          os.symlink(os.path.join(real, name), os.path.join(clang, name))
        except OSError:
          self.skipTest('no symbolic links for this user on this host')
    return proxy, os.path.join(clang, files[0]), os.path.realpath(os.path.join(real, files[0]))

  def test_the_compilers_place_when_it_is_a_file_of_its_own(self):
    proxy, compiler, _ = self.place()
    windows_probe.compiler_place(self.probe(), proxy)
    report = self.report()
    self.assertIn('the compiler in the root, %s, is a file of its own' % compiler, report)
    self.assertIn('   intrin0.h in the root: not there', report)
    self.assertIn('   stddef.h in the root: a file', report)
    self.assertIn('   stddef.h in the real place: a file', report)
    # It is asked three times for its directory.
    for index in range(3):
      self.assertIn('-- wrap_rbe_compiler_%d: ' % index, report)

  def test_the_compilers_place_through_a_link(self):
    proxy, compiler, real = self.place(linked=True)
    windows_probe.compiler_place(self.probe(), proxy)
    report = self.report()
    self.assertIn(
        'the compiler in the root, %s, is a symbolic link; its real path is %s' % (compiler, real),
        report
    )
    self.assertIn('   stddef.h in the root: a symbolic link', report)
    self.assertIn('   stddef.h in the real place: a file', report)
    self.assertIn('   intrin0.h in the real place: not there', report)

  @unittest.skipIf(windows_probe.IS_WINDOWS, 'the stand-in for the compiler is a shell script')
  def test_the_compiler_is_asked_with_the_option_and_without(self):
    proxy, _, _ = self.place()
    windows_probe.compiler_place(self.probe(), proxy)
    said = []
    for index in range(3):
      path = os.path.join(self.logs, windows_probe.PREFIX + 'wrap_rbe_compiler_%d.txt' % index)
      with open(path, encoding='utf-8') as stream:
        said.append(stream.read().strip())
    self.assertEqual(
        said, [
            'its own directory -print-resource-dir',
            'its own directory /clang:-print-resource-dir',
            'its own directory -no-canonical-prefixes /clang:-print-resource-dir',
        ]
    )

  def test_no_compiler_under_the_root(self):
    proxy = os.path.join(self.directory, 'gn', '0123abcd', 'reproxy')
    os.makedirs(proxy)
    windows_probe.compiler_place(self.probe(), proxy)
    self.assertIn(
        'no clang-cl under ' +
        os.path.join(self.directory, 'gn', '0123abcd', 'root', 'flutter', 'buildtools'),
        self.report()
    )


class WrapRbeTest(ProbeTestCase):
  """A wrapped build with reclient's proxy: when it is tried, its words, what is kept of it."""

  IMAGE = 'docker://registry.example/windows@sha256:' + '0123456789abcdef' * 4

  def checkout(self, said='', workers=True, proxy=None):
    """A checkout for the command; the file in which its stand-in for bazel_ci.py keeps its words.

    The stand-in keeps the words it was given and the home it was named, a
    call a line, and says `said`. With `proxy`, files by name, it leaves
    them where a wrapped build's proxy leaves its own under that home, and
    the build's directory beside. With `workers`, the reclient
    configuration that names them.
    """
    kept = os.path.join(self.directory, 'words.txt')
    flutter = os.path.join(self.engine_src, 'flutter')
    for directory in (('build', 'bazel'), ('build', 'rbe')):
      os.makedirs(os.path.join(flutter, *directory))
    with open(os.path.join(flutter, 'build', 'bazel', 'bazel_ci.py'), 'w',
              encoding='utf-8') as stream:
      stream.write(
          'import json\nimport os\nimport sys\n'
          'with open(%r, "a", encoding="utf-8") as stream:\n'
          '  call = {"home": os.environ.get("BAZEL_CI_HOME"), "words": sys.argv[1:]}\n'
          '  stream.write(json.dumps(call) + "\\n")\n'
          'home = os.environ.get("BAZEL_CI_HOME", "")\n'
          'build = os.path.join(home, "output", "h", "gn", "0123abcd")\n'
          'for name, text in %r.items():\n'
          '  os.makedirs(os.path.join(build, "reproxy", "tmp"), exist_ok=True)\n'
          '  os.makedirs(os.path.join(build, "root", "out", "bazel"), exist_ok=True)\n'
          '  with open(os.path.join(build, "reproxy", name), "w", encoding="utf-8") as stream:\n'
          '    stream.write(text)\n'
          'print(%r)\n' % (kept, proxy or {}, said)
      )
    if workers:
      with open(os.path.join(flutter, 'build', 'rbe', 'rewrapper-windows-x64.cfg'), 'w',
                encoding='utf-8') as stream:
        stream.write('platform=container-image=%s,OSFamily=Windows\n' % self.IMAGE)
    return kept

  def tried(self, kept, probe=None):
    """Runs the command as on a Windows host; the stage's home, and the stand-in's calls.

    The trial's own home is made in the test's directory.
    """
    home = os.path.join(self.directory, 'home')
    windows_probe.wrap_rbe(
        probe or self.probe(), os.path.join(home, 'o'), windows=True, parent=self.directory
    )
    try:
      with open(kept, encoding='utf-8') as stream:
        return home, [json.loads(line) for line in stream]
    except OSError:
      return home, []

  def trial(self, number=0):
    """The trial's home in the test's directory, by its `number`th name."""
    return os.path.join(self.directory, windows_probe.WRAP_RBE_HOMES[number])

  def kept_files(self):
    """The text of every file in the logs directory, and the report's."""
    texts = [self.report()]
    for name in os.listdir(self.logs):
      with open(os.path.join(self.logs, name), encoding='utf-8', errors='replace') as stream:
        texts.append(stream.read())
    return texts

  def test_it_is_not_tried_where_wrapped_builds_have_a_proxy(self):
    kept = self.checkout()
    windows_probe.wrap_rbe(self.probe(), self.directory, windows=False, parent=self.directory)
    self.assertFalse(os.path.exists(kept))
    self.assertIn('wrapped builds have one already', self.report())
    # And no home is made for it.
    self.assertFalse(os.path.exists(self.trial()))

  def test_it_is_not_tried_in_a_checkout_that_names_no_workers(self):
    kept = self.checkout(workers=False)
    _, calls = self.tried(kept)
    self.assertEqual(calls, [])
    self.assertIn('the checkout names no workers', self.report())

  def test_the_vms_test_with_rbe_and_the_wraps_flag_in_its_home(self):
    built = 'gn_build //flutter/build/bazel/dart_wrap: 19321 links 20.0s, reproxy 1.1s'
    kept = self.checkout(said='INFO: From GN build of //x:\n' + built + '\nplatform ' + self.IMAGE)
    home, calls = self.tried(kept)
    self.assertEqual(len(calls), 1, self.report())
    # In a home of its own beside the probe's, named as long as the
    # builder's; not the stage's.
    self.assertEqual(calls[0]['home'], self.trial())
    self.assertTrue(os.path.isdir(self.trial()))
    self.assertEqual(
        calls[0]['words'], [
            'test', '--rbe', '--lockfile_mode=off',
            '--repository_cache=' + os.path.join(home, 'o', 'cache', 'repos', 'v1'),
            windows_probe.WRAP_RBE_FLAG, '--experimental_convenience_symlinks=ignore', '-c', 'dbg',
            '--keep_going', windows_probe.WRAP_RBE_TEST
        ]
    )
    report = self.report()
    self.assertIn('-- wrap_rbe: exit 0', report)
    # What the build said of itself is said once more, by its own lines.
    self.assertIn('what the wrapped build said of itself: 1 line(s)', report)
    self.assertIn('   | ' + built, report)
    self.assertIn(
        "the trial's home is %s: %d characters, the length of bazel_ci.py's on a bot (%s)" %
        (self.trial(), len(self.trial()), os.path.join(self.directory, 'bazel_ci')), report
    )
    # No proxy ran under the stand-in.
    self.assertIn('no proxy left a directory under ' + os.path.join(self.trial(), 'output'), report)
    # The platform's value, which the stand-in printed, is nowhere.
    for text in self.kept_files():
      self.assertNotIn(self.IMAGE, text)
      self.assertNotIn('0123456789abcdef', text)

  def test_the_trials_home_is_as_long_as_bazel_cis_on_a_bot(self):
    # What bazel_ci.py itself makes of a bot's task: the trial's paths are
    # the builder's step's only while the two homes are in one directory
    # under names of one length, and the output roots of one name in them.
    task = {
        'LUCI_CONTEXT': os.path.join(self.directory, 'luci_context.json'),
        'TMPDIR': self.directory,
    }
    with unittest.mock.patch.dict(os.environ, task):
      os.environ.pop('BAZEL_CI_HOME', None)
      real = bazel_ci.bazel_home(self.engine_src)
      root = bazel_ci.startup_options(self.engine_src)[0]
    self.assertEqual(real, os.path.join(self.directory, windows_probe.CI_HOME_NAME))
    self.assertEqual(root, '--output_user_root=' + os.path.join(real, windows_probe.CI_OUTPUT_ROOT))
    self.assertEqual(len(windows_probe.WRAP_RBE_HOMES), 10)
    for name in windows_probe.WRAP_RBE_HOMES:
      self.assertEqual(len(name), len(windows_probe.CI_HOME_NAME))
      self.assertNotEqual(name, windows_probe.CI_HOME_NAME)

  def test_the_trials_home_is_beside_the_probes_scratch_directory(self):
    kept = self.checkout()
    with unittest.mock.patch.object(tempfile, 'tempdir', self.directory):
      probe = self.probe()
    self.assertEqual(os.path.dirname(probe.scratch), self.directory)
    windows_probe.wrap_rbe(probe, os.path.join(self.directory, 'o'), windows=True)
    self.assertEqual(probe.homes, [self.trial()])
    with open(kept, encoding='utf-8') as stream:
      self.assertEqual([json.loads(line)['home'] for line in stream], probe.homes)

  def test_the_trials_home_takes_the_first_free_name(self):
    for number in range(2):
      os.mkdir(self.trial(number))
    kept = self.checkout()
    probe = self.probe()
    _, calls = self.tried(kept, probe)
    self.assertEqual([call['home'] for call in calls], [self.trial(2)])
    self.assertEqual(probe.homes, [self.trial(2)])

  def test_it_is_not_tried_when_no_name_is_free_for_its_home(self):
    for number in range(len(windows_probe.WRAP_RBE_HOMES)):
      os.mkdir(self.trial(number))
    kept = self.checkout()
    probe = self.probe()
    _, calls = self.tried(kept, probe)
    self.assertEqual(calls, [])
    self.assertEqual(probe.homes, [])
    self.assertIn('no name is free for its home in ' + self.directory, self.report())

  def test_leaving_removes_the_trials_home_and_the_scratch(self):
    kept = self.checkout()
    probe = self.probe()
    home, _ = self.tried(kept, probe)
    self.assertEqual(probe.homes, [self.trial()])
    # What Bazel leaves: a read-only file.
    left = os.path.join(self.trial(), windows_probe.CI_OUTPUT_ROOT, 'h', 'external')
    os.makedirs(left)
    with open(os.path.join(left, 'file'), 'w', encoding='utf-8') as stream:
      stream.write('x')
    os.chmod(os.path.join(left, 'file'), 0o400)
    # Another's directory of such a name is not the probe's to remove.
    os.mkdir(self.trial(1))
    windows_probe.leave(probe, home)
    self.assertFalse(os.path.lexists(self.trial()))
    self.assertFalse(os.path.lexists(probe.scratch))
    self.assertTrue(os.path.isdir(self.trial(1)))

  def test_the_kinds_of_a_logs_lines_and_the_headers_not_found(self):
    sdk = '..\\..\\..\\cache\\vs_files\\fedcba9876\\Windows Kits\\10\\Include\\10.0.1.0\\ucrt\\'
    missed = (
        'W20261217 17:44:06.213183 18676 cpp_parser.cc:533] HandleInclude failed #include '
        '<corecrt_stdio_config.h> from %scorecrt_wstdio.h [dir:%s include_dir_index:5]\n' %
        (sdk, sdk)
    )
    fatal = (
        'E20261217 17:44:06.216543 18676 cpp_include_processor.cc:689] cpp parser fatal error in '
        'C:\\b\\root\\flutter\\third_party\\icu\\source\\common\\uvector%d.cpp\n'
    )
    started = 'I1217 17:42:49.270675   21980 version.go:53] Version: 0.185.0.db415f21\n'
    name = 'scandeps_server.HOST.user.log.WARNING.20261217-174249.30772'
    log = started + missed * 3 + fatal % 32 + fatal % 64 + 'a line of no such form\n'
    kept = self.checkout(proxy={name: log})
    self.tried(kept)
    # The record's own file: the report cuts a long line, and the build
    # directory's is as long as the temporary directory makes it.
    record = os.path.join(self.logs, windows_probe.PREFIX + 'wrap_rbe_proxy.txt')
    with open(record, encoding='utf-8') as stream:
      report = stream.read()
    build = os.path.join(
        self.trial(), windows_probe.CI_OUTPUT_ROOT, 'h', 'gn', '0123abcd', 'root', 'out', 'bazel'
    )
    self.assertIn('the build directory: %s (%d characters)' % (build, len(build)), report)
    self.assertIn('== the kinds of lines in %s: 3' % name, report)
    self.assertIn(
        '       3  cpp_parser.cc:533] HandleInclude failed #include <corecrt_stdio_config.h> '
        'from <path> <path>', report
    )
    self.assertIn(
        '       2  cpp_include_processor.cc:689] cpp parser fatal error in <path>', report
    )
    self.assertIn('       1  version.go:53] Version: N.N.N.dbNfN', report)
    self.assertIn('== headers the scanner did not find in %s: 1' % name, report)
    # The header beside the file that names it, from the build directory.
    length = len(build) + 1 + len(sdk) + len('corecrt_stdio_config.h')
    self.assertIn(
        '       3  %d characters: corecrt_stdio_config.h from %scorecrt_wstdio.h' % (length, sdk),
        report
    )
    self.assertIn('== the end of ' + name, report)
    self.assertIn('a line of no such form', report)

  def test_the_workers_errors_by_kind_and_the_files_sent(self):
    clang = 'x\\t\\root\\flutter\\buildtools\\windows-x64\\clang\\'
    own = [clang + 'lib\\clang\\24\\include\\' + name for name in ('stddef.h', 'stdint.h')]
    package = 'cache\\vs_files\\fedcba9876\\VC\\Tools\\MSVC\\14.34\\include\\limits'

    def record(source, status, inputs):
      """A compile's record as reclient writes it whole: a field a line, three line ends."""
      failed = status == 'NON_ZERO_EXIT'
      completion = 'STATUS_LOCAL_FALLBACK' if failed else 'STATUS_REMOTE_EXECUTION'
      lines = ['command: {', '  exec_root: "C:\\\\b"', '  input: {']
      lines += ['    inputs: "%s"' % name.replace('\\', '\\\\') for name in inputs]
      lines += ['  }', '  args: "%s"' % (clang + 'bin\\clang-cl.exe').replace('\\', '\\\\')]
      lines += ['  args: "/c"', '  args: "%s"' % source, '}', 'remote_metadata: {', '  result: {']
      lines += ['    status: %s' % status, '  }', '}', 'completion_status: %s' % completion]
      return '\n'.join(lines) + '\n\n\n'

    compiler = clang + 'bin\\clang-cl.exe'
    records = (
        record('../../a.c', 'SUCCESS', [compiler, own[0], 'x\\t\\root\\a.c']) +
        record('../../b.cc', 'NON_ZERO_EXIT', [compiler] + own + [package, 'x\\t\\root\\b.cc']) +
        record('../../c.cc', 'NON_ZERO_EXIT', [compiler] + own + [package, 'x\\t\\root\\c.cc'])
    )
    refused = (
        'W1217 20:05:01.1   46532 server.go:722] ffecb3a1-2a3b-4ec5-aa67-7d8e9f00112%d: Remote '
        'execution failed with &{ExitCode:1 Status:NonZeroExitResultStatus Err:<nil>}\n'
        ' stdout: In file included from ..\\..\\vs\\include\\xmemory:13:\n'
        "..\\..\\vs\\include\\limits(14,10): fatal error: 'intrin0.h' file not found\n"
        '   14 | #include <intrin0.h>\n1 error generated.\n'
    )
    log = ''.join(
        refused % number for number in range(3)
    ) + 'a.cc(3,1): error: unknown type name 9\n'
    name = 'reproxy.exe.HOST.chrome_bot.log.WARNING.20261217-195858.46532'
    kept = self.checkout(proxy={name: log, 'reproxy_2026-12-17_19_58_58.rrpl': records})
    self.tried(kept)
    record = os.path.join(self.logs, windows_probe.PREFIX + 'wrap_rbe_proxy.txt')
    with open(record, encoding='utf-8') as stream:
      report = stream.read()
    # The three failures are one kind of line, whatever their ids.
    self.assertIn('== the kinds of lines in %s: 1' % name, report)
    self.assertIn(
        '       3  server.go:722] ID: Remote execution failed with &{ExitCode:N '
        'Status:NonZeroExitResultStatus', report
    )
    self.assertIn("== headers a worker's compile did not find in %s: 1" % name, report)
    self.assertIn('       3  intrin0.h from limits', report)
    self.assertIn('== other errors of a compile in %s: 1' % name, report)
    self.assertIn('       1  unknown type name N', report)
    self.assertIn(
        'statuses NON_ZERO_EXIT 2, STATUS_LOCAL_FALLBACK 2, SUCCESS 1, STATUS_REMOTE_EXECUTION 1',
        report
    )
    # The files of the first compile of each kind, not of the later ones.
    self.assertIn('== the files sent for a compile that failed on a worker: 5', report)
    self.assertIn('   its first words: %s /c' % compiler, report)
    self.assertIn('   its source: ../../b.cc', report)
    self.assertNotIn('../../c.cc', report)
    self.assertIn("   of the compiler's own headers: 2, in 1 place(s)", report)
    self.assertIn('       2  ' + clang[:-1], report)
    self.assertIn('   by name: stddef.h stdint.h', report)
    self.assertIn('   intrin0.h among the files sent: no', report)
    self.assertIn('   programs among them: ' + compiler, report)
    self.assertIn('== the files sent for a compile that was compiled on a worker: 3', report)
    self.assertIn('   its source: ../../a.c', report)

  def test_the_record_without_a_build_directory_and_a_long_source(self):
    left = os.path.join(self.directory, 'gn', 'reproxy')
    os.makedirs(left)
    deep = 'src/' + 'directory/' * 12 + 'c.cc'
    with open(os.path.join(left, 'scandeps_server.log.WARNING.1'), 'w', encoding='utf-8') as stream:
      for source in ('src/c.cc', deep):
        stream.write(
            'W20261217 17:44:06.2 1 cpp_parser.cc:533] HandleInclude failed #include "a/b.h" '
            'from %s [dir:src include_dir_index:0]\n' % source
        )
    result = subprocess.run([sys.executable, '-c', windows_probe.PROXY_RECORD, left],
                            stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            stdin=subprocess.DEVNULL,
                            timeout=120,
                            check=False)
    output = result.stdout.decode('utf-8', errors='replace')
    self.assertEqual(result.returncode, 0, output)
    self.assertIn("the build directory: not told apart (0 under the root's out)", output)
    self.assertIn('       1  9 characters after the build directory: a/b.h from src/c.cc', output)
    # A long source is named by its end.
    self.assertIn(
        '       1  %d characters after the build directory: a/b.h from ...%s' %
        (len(deep) - len('c.cc') + len('a/b.h'), deep[-117:]), output
    )

  def test_what_a_proxy_left_is_said_without_the_platform(self):
    left = os.path.join(
        self.trial(), windows_probe.CI_OUTPUT_ROOT, 'h', 'gn', '0123abcd', 'reproxy'
    )
    files = {
        'rbe_metrics.txt':
            'stats {\n  name: "CompletionStatus"\n  counts_by_value {\n'
            '    name: "STATUS_REMOTE_EXECUTION"\n    count: 1820\n  }\n}\n',
        'reproxy_2026.rrpl':
            'command { platform { key: "container-image" value: "%s" } } '
            'status: STATUS_LOCAL_FALLBACK msg: "input outside the exec root"\n'
            'status: STATUS_REMOTE_EXECUTION\nstatus: STATUS_REMOTE_EXECUTION\n' % self.IMAGE,
        'reproxy_outerr.log': 'started\nlistening on a pipe\n',
    }
    kept = self.checkout(proxy=files)
    self.tried(kept)
    report = self.report()
    self.assertIn('a proxy left ' + left, report)
    self.assertIn('-- wrap_rbe_proxy: exit 0', report)
    self.assertIn('== rbe_metrics.txt', report)
    self.assertIn('count: 1820', report)
    self.assertIn('statuses STATUS_REMOTE_EXECUTION 2, STATUS_LOCAL_FALLBACK 1', report)
    self.assertIn('   msg: input outside the exec root', report)
    self.assertIn('== the end of reproxy_outerr.log', report)
    self.assertIn('listening on a pipe', report)
    # And the compiler's place is asked for: the stand-in left none.
    self.assertIn(
        'no clang-cl under ' + os.path.join(os.path.dirname(left), 'root', 'flutter', 'buildtools'),
        report
    )
    for text in self.kept_files():
      self.assertNotIn(self.IMAGE, text)
      self.assertNotIn('0123456789abcdef', text)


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
