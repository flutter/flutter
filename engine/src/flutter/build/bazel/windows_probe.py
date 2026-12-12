#!/usr/bin/env python3
#
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A probe of a Windows CI machine for the engine's Bazel build.

The Bazel build has no Windows port yet, and its authors have no Windows
machine: what such a port must know of the machines that would run it, and
of GN's Windows build, a CI machine has to tell. This script runs as a test
step of a Windows build (ci/builders/standalone/windows_unopt.json), after
the GN build, in the same checkout, and reports

  * the machine: its size, its tools, what a process may do there (symbolic
    links, long paths), the names of its environment variables;
  * the Visual Studio package the recipe put in the builder cache
    (build/win_toolchain.json) and the checkout's own tools;
  * GN's build beside it: its arguments, its toolchain file, every command
    of the build (`ninja -t commands`), every target as GN describes it
    (`gn desc`), the compile commands;
  * Bazel's first steps there: whether bazelisk gets the Bazel release
    .bazelversion names, what a workspace of three small targets does (a
    batch genrule, a shell genrule, a C++ binary with Bazel's own toolchain
    and with clang-cl against that Visual Studio package, a remote action on
    the Windows workers), and how far the repository itself gets (its
    modules, a query, an analysis).

Every stage and every command has a time limit, a watchdog ends the script
when the stages have not, and the exit status is always 0: a probe that
finds something missing has done its work, and must not turn a check red.

The report goes to standard output and, with the files too large for it,
into FLUTTER_LOGS_DIR, which the recipe uploads as public logs. So nothing
secret may go there: environment variables are listed by name, with the
values of a fixed few (ENVIRONMENT_VALUES); the reclient configuration, a
file of an internal package, is read for the workers' platform and not
printed.

  windows_probe.py --variant ci/host_debug_unopt
"""

import argparse
import json
import os
import platform
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import zipfile

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
IS_WINDOWS = sys.platform.startswith('win')
EXE = '.exe' if IS_WINDOWS else ''

# The names of the files the probe leaves in the logs directory begin with
# this.
PREFIX = 'windows_probe_'

# Seconds for all the stages together; the watchdog ends the script that much
# later than this at the latest.
BUDGET_SECS = 30 * 60
WATCHDOG_GRACE_SECS = 3 * 60

# The environment variables whose values are reported. Every other variable
# is reported by name only: the report is public.
ENVIRONMENT_VALUES = (
    'ANDROID_HOME',
    'BAZEL_LLVM',
    'BAZEL_SH',
    'BAZEL_VC',
    'COMSPEC',
    'DEPOT_TOOLS',
    'DEPOT_TOOLS_WIN_TOOLCHAIN',
    'DEPOT_TOOLS_WIN_TOOLCHAIN_ROOT',
    'ENGINE_CHECKOUT_PATH',
    'ENGINE_PATH',
    'FLUTTER_LOGS_DIR',
    'GYP_MSVS_OVERRIDE_PATH',
    'GYP_MSVS_VERSION',
    'LUCI_BRANCH',
    'LUCI_CI',
    'LUCI_PR',
    'LUCI_WORKDIR',
    'MSYS2_PATH_TYPE',
    'NUMBER_OF_PROCESSORS',
    'OS',
    'PATH',
    'PATHEXT',
    'PROCESSOR_ARCHITECTURE',
    'PROCESSOR_IDENTIFIER',
    'ProgramFiles',
    'ProgramFiles(x86)',
    'SystemRoot',
    'TEMP',
    'TMP',
    'TMPDIR',
)

# The programs looked for on PATH.
PROGRAMS = (
    'bash', 'sh', 'git', 'python', 'python3', 'vpython3', 'cmd', 'powershell', 'pwsh', 'cl',
    'clang-cl', 'link', 'ninja', 'gn', 'bazel', 'bazelisk', 'java', 'tar', 'curl', '7z', 'cygpath',
    'gsutil', 'cipd', 'reproxy', 'rewrapper'
)

# Where a bash is, on a Windows machine that has one off PATH.
BASH_CANDIDATES = (
    r'C:\Program Files\Git\bin\bash.exe',
    r'C:\Program Files\Git\usr\bin\bash.exe',
    r'C:\msys64\usr\bin\bash.exe',
    r'C:\tools\msys64\usr\bin\bash.exe',
    r'C:\cygwin64\bin\bash.exe',
)

# The scratch workspace of the Bazel stage: its files by name.
SCRATCH_MODULE = """module(name = "windows_probe")

bazel_dep(name = "platforms", version = "1.0.0")
bazel_dep(name = "rules_cc", version = "0.1.5")

cc_configure = use_extension("@rules_cc//cc:extensions.bzl", "cc_configure_extension")
use_repo(cc_configure, "local_config_cc")
"""

SCRATCH_BUILD = """load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_test")

genrule(
    name = "bat",
    outs = ["bat.txt"],
    cmd = "echo posix > $@",
    cmd_bat = "echo batch> $@",
)

genrule(
    name = "sh",
    outs = ["sh.txt"],
    cmd = "uname -a > $@",
)

genrule(
    name = "remote",
    outs = ["remote.txt"],
    cmd = "uname -a > $@",
    cmd_bat = "ver > $@",
)

cc_binary(
    name = "hello",
    srcs = ["hello.cc"],
)

cc_test(
    name = "hello_test",
    srcs = ["hello.cc"],
)

platform(
    name = "x64_windows-clang-cl",
    constraint_values = [
        "@platforms//cpu:x86_64",
        "@platforms//os:windows",
        "@bazel_tools//tools/cpp:clang-cl",
    ],
)
"""

SCRATCH_SOURCE = """#include <cstdio>
#include <string>

int main() {
  std::string greeting = "hello from a binary Bazel built";
#if defined(_MSC_VER)
  std::printf("%s (_MSC_VER %d", greeting.c_str(), _MSC_VER);
#if defined(__clang__)
  std::printf(", clang %d.%d", __clang_major__, __clang_minor__);
#endif
  std::printf(")\\n");
#else
  std::printf("%s\\n", greeting.c_str());
#endif
  return 0;
}
"""

# The Bazel flags that keep a command's output readable in a log.
PLAIN = ['--color=no', '--curses=no']

# Flutter's RBE instance, as the root .bazelrc's build:rbe names it.
REMOTE = [
    '--remote_executor=grpcs://remotebuildexecution.googleapis.com',
    '--remote_instance_name=projects/flutter-rbe-prod/instances/default',
    '--google_default_credentials',
    '--remote_timeout=120',
    '--spawn_strategy=remote',
    '--genrule_strategy=remote',
]


def bounded(text, limit=300):
  """`text` as one line of at most `limit` characters."""
  text = text.rstrip('\r\n')
  return text if len(text) <= limit else text[:limit] + ' ...'


def runnable(command):
  """`command` as CreateProcess can start it: a batch file found on PATH runs through cmd."""
  if not IS_WINDOWS or os.path.dirname(command[0]):
    return command
  found = shutil.which(command[0])
  if found and found.lower().endswith(('.bat', '.cmd')):
    return ['cmd', '/c', found] + list(command[1:])
  return command


def end_process(process):
  """Ends a process and what it started."""
  try:
    if IS_WINDOWS:
      subprocess.call(['taskkill', '/F', '/T', '/PID',
                       str(process.pid)],
                      stdout=subprocess.DEVNULL,
                      stderr=subprocess.DEVNULL,
                      stdin=subprocess.DEVNULL,
                      timeout=60)
    else:
      os.killpg(process.pid, signal.SIGKILL)
  except (OSError, subprocess.SubprocessError):
    pass
  try:
    process.wait(timeout=30)
  except (OSError, subprocess.SubprocessError):
    pass


class Probe:  # pylint: disable=too-many-instance-attributes
  """The report, the clock and the processes of one run."""

  def __init__(self, engine_src, logs_dir, budget):
    self.engine_src = engine_src
    self.repo_root = os.path.normpath(os.path.join(engine_src, '..', '..'))
    self.logs_dir = logs_dir
    self.scratch = tempfile.mkdtemp(prefix='wp')
    self.deadline = time.time() + budget
    self.children = []
    self.results = []
    self.finished = False
    self.lock = threading.Lock()
    self.report = open(
        os.path.join(logs_dir, PREFIX + 'report.txt'), 'w', encoding='utf-8', errors='replace'
    )

  def say(self, text=''):
    """A line of the report."""
    # The watchdog speaks from its own thread, and must not wait for this
    # one for ever.
    locked = self.lock.acquire(timeout=10)
    try:
      try:
        # Standard output's encoding is the machine's: ASCII goes through any.
        print(text.encode('ascii', 'backslashreplace').decode('ascii'), flush=True)
      except (OSError, UnicodeError):
        pass
      try:
        self.report.write(text + '\n')
        self.report.flush()
      except (OSError, ValueError):
        pass
    finally:
      if locked:
        self.lock.release()

  def remaining(self):
    """The seconds left of the budget."""
    return self.deadline - time.time()

  # pylint: disable=too-many-arguments
  def run(self, name, command, limit, cwd=None, env=None, show=30, big=False, shown=None):
    """Runs a command with its output in a file; says how it ended, and the output's end.

    The output goes to a file, never to a pipe: a pipe stays open as long as
    any process the command started holds it, and reading it would wait for
    a Bazel server. A command over its limit is ended with what it started.
    `big` output goes to the scratch directory (the caller archives it), the
    rest to the logs directory. `shown` replaces the command in the report
    (a command with arguments that are not to be printed). Returns the
    verdict -- 'exit N', 'TIMEOUT ...', 'not started: ...' -- and the
    output's path.
    """
    directory = self.scratch if big else self.logs_dir
    path = os.path.join(directory, PREFIX + name + '.txt')
    if self.remaining() <= 0:
      self.say('-- %s: not run, the time is up' % name)
      self.results.append(('  ' + name, 'not run: the time is up', 0))
      return 'not run', path
    limit = max(5, min(limit, self.remaining()))
    command = runnable(command)
    started = time.time()
    try:
      with open(path, 'wb') as output:
        options = {}
        if IS_WINDOWS:
          options['creationflags'] = subprocess.CREATE_NEW_PROCESS_GROUP
        else:
          options['start_new_session'] = True
        process = subprocess.Popen(
            command,
            stdout=output,
            stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL,
            cwd=cwd,
            env=env,
            **options
        )
        self.children.append(process)
        try:
          verdict = 'exit %d' % process.wait(timeout=limit)
        except subprocess.TimeoutExpired:
          end_process(process)
          verdict = 'TIMEOUT after %d s' % limit
    except (OSError, ValueError, subprocess.SubprocessError) as error:
      verdict = 'not started: %s' % bounded(str(error))
    seconds = time.time() - started
    self.say(
        '-- %s: %s in %.1f s: %s' %
        (name, verdict, seconds, bounded(' '.join(shown or command), 600))
    )
    self.results.append(('  ' + name, verdict, seconds))
    if show:
      self.tail(path, show)
    return verdict, path

  def tail(self, path, count):
    """The last `count` lines of a file, in the report."""
    try:
      with open(path, 'rb') as stream:
        size = os.path.getsize(path)
        stream.seek(max(0, size - 200000))
        lines = stream.read().decode('utf-8', errors='replace').splitlines()
    except OSError as error:
      self.say('   (no output: %s)' % error)
      return
    lines = [line for line in lines if line.strip()]
    if len(lines) > count:
      self.say('   ... (%d bytes; the last %d lines)' % (size, count))
    for line in lines[-count:]:
      self.say('   | ' + bounded(line))

  def archive(self, name, paths):
    """Zips files into the logs directory as `name`; says the sizes."""
    target = os.path.join(self.logs_dir, PREFIX + name + '.zip')
    paths = [path for path in paths if os.path.isfile(path)]
    if not paths:
      self.say('   %s: not written: none of its files is there' % os.path.basename(target))
      return
    total = 0
    try:
      with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as archive:
        for path in paths:
          total += os.path.getsize(path)
          archive.write(path, os.path.basename(path))
      self.say(
          '   %s: %d file(s), %.1f MB, %.1f MB zipped' %
          (os.path.basename(target), len(paths), total / 1e6, os.path.getsize(target) / 1e6)
      )
    except (OSError, zipfile.BadZipFile, ValueError) as error:
      self.say('   %s: not written: %s' % (os.path.basename(target), bounded(str(error))))

  def stage(self, name, function, *arguments):
    """Runs a stage; an exception or an exhausted budget is a line of the report."""
    self.say('')
    self.say('#### %s' % name)
    if self.remaining() <= 0:
      self.say('skipped: the time is up')
      self.results.append((name, 'skipped', 0))
      return
    started = time.time()
    try:
      function(*arguments)
      verdict = 'done'
    except Exception as error:  # pylint: disable=broad-except
      verdict = 'EXCEPTION %s: %s' % (type(error).__name__, bounded(str(error)))
      self.say(verdict)
    self.results.append((name, verdict, time.time() - started))

  def finish(self):
    """The summary, once."""
    if self.finished:
      return
    self.finished = True
    self.say('')
    self.say('#### summary')
    for name, verdict, seconds in self.results:
      self.say('%-44s %7.1f s  %s' % (name, seconds, verdict))
    try:
      names = sorted(os.listdir(self.logs_dir))
      self.say(
          'files in the logs directory: ' + ', '.join(n for n in names if n.startswith(PREFIX))
      )
    except OSError:
      pass

  def watchdog(self, seconds):
    """Ends the script, with status 0, when the stages have not ended it by then."""

    def expire():
      try:
        self.say('WATCHDOG: the script is still running after %d s; ending it' % seconds)
        for process in self.children:
          if process.poll() is None:
            end_process(process)
        self.finish()
      finally:
        os._exit(0)  # pylint: disable=protected-access

    def expire_at_once():
      os._exit(0)  # pylint: disable=protected-access

    # The second timer is for a first one that did not come back.
    for delay, function in ((seconds, expire), (seconds + 120, expire_at_once)):
      timer = threading.Timer(delay, function)
      timer.daemon = True
      timer.start()


def memory_gb():
  """The machine's memory in GB, or None."""
  try:
    if IS_WINDOWS:
      import ctypes  # pylint: disable=import-outside-toplevel

      class Status(ctypes.Structure):  # pylint: disable=too-few-public-methods
        """MEMORYSTATUSEX."""
        _fields_ = [
            ('dwLength', ctypes.c_ulong),
            ('dwMemoryLoad', ctypes.c_ulong),
            ('ullTotalPhys', ctypes.c_ulonglong),
            ('ullAvailPhys', ctypes.c_ulonglong),
            ('ullTotalPageFile', ctypes.c_ulonglong),
            ('ullAvailPageFile', ctypes.c_ulonglong),
            ('ullTotalVirtual', ctypes.c_ulonglong),
            ('ullAvailVirtual', ctypes.c_ulonglong),
            ('sullAvailExtendedVirtual', ctypes.c_ulonglong),
        ]

      status = Status(dwLength=ctypes.sizeof(Status))
      ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status))
      return status.ullTotalPhys / 2.0**30
    return os.sysconf('SC_PAGE_SIZE') * os.sysconf('SC_PHYS_PAGES') / 2.0**30
  except (OSError, ValueError, AttributeError):
    return None


def long_paths_enabled():
  """The registry's LongPathsEnabled, as text."""
  if not IS_WINDOWS:
    return 'not Windows'
  try:
    import winreg  # pylint: disable=import-outside-toplevel,import-error
    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE,
                        r'SYSTEM\CurrentControlSet\Control\FileSystem') as key:
      return str(winreg.QueryValueEx(key, 'LongPathsEnabled')[0])
  except (OSError, ImportError) as error:
    return 'unknown: %s' % bounded(str(error))


def link_trials(probe):
  """Whether this process can make a symbolic link, a directory link, a hard link, a junction."""
  directory = tempfile.mkdtemp(prefix='ln', dir=probe.scratch)
  target = os.path.join(directory, 'file.txt')
  with open(target, 'w', encoding='utf-8') as stream:
    stream.write('x')
  target_directory = os.path.join(directory, 'directory')
  os.mkdir(target_directory)

  def file_link():
    os.symlink(target, os.path.join(directory, 'link'))

  def directory_link():
    os.symlink(target_directory, os.path.join(directory, 'dirlink'), target_is_directory=True)

  def hard_link():
    os.link(target, os.path.join(directory, 'hard'))

  def junction():
    subprocess.check_call([
        'cmd', '/c', 'mklink', '/J',
        os.path.join(directory, 'junction'), target_directory
    ],
                          stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL,
                          stdin=subprocess.DEVNULL,
                          timeout=30)

  trials = [('symbolic link to a file', file_link),
            ('symbolic link to a directory', directory_link), ('hard link', hard_link)]
  if IS_WINDOWS:
    trials.append(('junction', junction))
  for what, function in trials:
    try:
      function()
      probe.say('%-30s yes' % (what + ':'))
    except (OSError, NotImplementedError, subprocess.SubprocessError) as error:
      probe.say('%-30s NO: %s' % (what + ':', bounded(str(error))))


def line_endings(path):
  """How a text file's lines end in the checkout: 'LF', 'CRLF', or what was wrong."""
  try:
    with open(path, 'rb') as stream:
      data = stream.read(65536)
  except OSError as error:
    return 'unreadable: %s' % bounded(str(error))
  return 'CRLF' if b'\r\n' in data else 'LF'


def machine(probe):
  """The machine and what a process may do there."""
  probe.say('platform:    %s (%s)' % (platform.platform(), platform.machine()))
  probe.say('python:      %s at %s' % (sys.version.replace('\n', ' '), sys.executable))
  memory = memory_gb()
  probe.say('processors:  %s; memory: %s GB' % (os.cpu_count(), '%.1f' % memory if memory else '?'))
  for what, path in (('checkout', probe.engine_src), ('temporary files', tempfile.gettempdir())):
    try:
      usage = shutil.disk_usage(path)
      probe.say(
          'disk of the %s: %.0f GB free of %.0f GB' % (what, usage.free / 1e9, usage.total / 1e9)
      )
    except OSError as error:
      probe.say('disk of the %s: %s' % (what, error))
  probe.say('script:      %s' % os.path.abspath(__file__))
  probe.say('engine src:  %s (%d characters)' % (probe.engine_src, len(probe.engine_src)))
  probe.say('directory:   %s' % os.getcwd())
  probe.say('temporary:   %s' % tempfile.gettempdir())
  probe.say('logs:        %s' % probe.logs_dir)
  probe.say('LUCI_CONTEXT set: %s' % ('LUCI_CONTEXT' in os.environ))
  probe.say('long paths (registry): %s' % long_paths_enabled())
  link_trials(probe)
  probe.say('')
  probe.say('programs on PATH:')
  for program in PROGRAMS:
    probe.say('  %-12s %s' % (program, shutil.which(program) or '-'))
  if IS_WINDOWS:
    for candidate in BASH_CANDIDATES:
      probe.say('  %-44s %s' % (candidate, 'exists' if os.path.exists(candidate) else '-'))
  probe.say('')
  probe.say('environment variables (names): ' + ' '.join(sorted(os.environ)))
  for name in ENVIRONMENT_VALUES:
    if name in os.environ:
      probe.say('  %s=%s' % (name, os.environ[name]))
  probe.say('')
  for setting in ('core.symlinks', 'core.longpaths', 'core.autocrlf', 'core.filemode'):
    probe.run(
        'git_' + setting.replace('.', '_'), ['git', 'config', '--get', setting],
        30,
        cwd=probe.repo_root,
        show=2
    )
  for path in ('.bazelrc', 'MODULE.bazel', os.path.join('build_defs', 'web', 'felt_test_run.sh')):
    probe.say('line endings of %s: %s' % (path, line_endings(os.path.join(probe.repo_root, path))))


def listing(probe, path, depth, limit=120):
  """A directory's entries down to `depth`, at most `limit` lines."""
  lines = []

  def walk(directory, level):
    try:
      names = sorted(os.listdir(directory))
    except OSError as error:
      lines.append('%s%s' % ('  ' * level, bounded(str(error))))
      return
    for name in names:
      if len(lines) >= limit:
        return
      full = os.path.join(directory, name)
      is_directory = os.path.isdir(full)
      lines.append('%s%s%s' % ('  ' * level, name, os.sep if is_directory else ''))
      if is_directory and level + 1 < depth:
        walk(full, level + 1)

  probe.say('%s:' % path)
  walk(path, 1)
  for line in lines:
    probe.say(line)
  if len(lines) >= limit:
    probe.say('  ... (cut at %d entries)' % limit)


def tools(probe):
  """The checkout's tools and the Visual Studio package of the builder cache."""
  flutter = os.path.join(probe.engine_src, 'flutter')
  host = 'windows-x64' if IS_WINDOWS else ('mac-arm64' if sys.platform == 'darwin' else 'linux-x64')
  clang = os.path.join(flutter, 'buildtools', host, 'clang', 'bin')
  versions = (
      ('git', ['git', '--version']),
      ('bash', ['bash', '--version']),
      ('bash_uname', ['bash', '-c', 'uname -a; echo "bash is $BASH"; command -v cygpath sed awk']),
      ('ninja', [os.path.join(flutter, 'third_party', 'ninja', 'ninja' + EXE), '--version']),
      ('gn', [os.path.join(flutter, 'third_party', 'gn', 'gn' + EXE), '--version']),
      ('clang_cl', [os.path.join(clang, 'clang-cl' + EXE if IS_WINDOWS else 'clang'), '--version']),
      (
          'dart',
          [os.path.join(flutter, 'prebuilts', host, 'dart-sdk', 'bin', 'dart' + EXE), '--version']
      ),
  )
  for name, command in versions:
    probe.run('version_' + name, command, 60, show=4)
  listing(probe, clang, 1, limit=80)
  listing(probe, os.path.join(flutter, 'third_party', 'bazelisk'), 1, limit=20)
  listing(probe, os.path.join(flutter, 'third_party', 'cpython3'), 2, limit=40)
  listing(probe, os.path.join(flutter, 'build', 'rbe'), 1, limit=30)

  description = os.path.join(probe.engine_src, 'build', 'win_toolchain.json')
  try:
    with open(description, encoding='utf-8') as stream:
      toolchain = json.load(stream)
  except (OSError, ValueError) as error:
    probe.say('%s: %s' % (description, bounded(str(error))))
    return
  probe.say('%s:' % description)
  probe.say(json.dumps(toolchain, indent=1, sort_keys=True))
  root = toolchain.get('path')
  if root:
    listing(probe, root, 2)
    listing(probe, os.path.join(root, 'VC', 'Tools', 'MSVC'), 2, limit=40)
  kit = toolchain.get('win_sdk')
  if kit:
    listing(probe, os.path.join(kit, 'Include'), 2, limit=40)
    listing(probe, os.path.join(kit, 'bin'), 2, limit=40)
  toolchain_root = os.environ.get('DEPOT_TOOLS_WIN_TOOLCHAIN_ROOT')
  if toolchain_root:
    listing(probe, toolchain_root, 2, limit=60)


# What an environment file of GN's Windows toolchain holds for the compiler
# and the linker. The file keeps other variables too (setup_toolchain.py);
# those are not reported.
TOOLCHAIN_VARIABLES = ('include', 'lib', 'libpath', 'path', 'pathext', 'systemroot')


def environment_file(probe, path):
  """The toolchain's variables of an environment file (NUL-separated NAME=value)."""
  try:
    with open(path, 'rb') as stream:
      entries = stream.read().decode('utf-8', errors='replace').split('\0')
  except OSError as error:
    probe.say('%s: %s' % (path, error))
    return
  probe.say('%s:' % os.path.basename(path))
  for entry in entries:
    name, _, value = entry.partition('=')
    if name.lower() in TOOLCHAIN_VARIABLES:
      probe.say('  %s=' % name)
      for item in value.split(';'):
        probe.say('     %s' % item)


def gn_build(probe, variant):
  """GN's build of the checkout: arguments, toolchain, commands, targets."""
  flutter = os.path.join(probe.engine_src, 'flutter')
  # GN and ninja take the directory with forward slashes on every host.
  out = 'out/' + variant.replace('\\', '/')
  directory = os.path.join(probe.engine_src, *out.split('/'))
  if not os.path.isdir(directory):
    probe.say('%s is not there: nothing to read' % directory)
    return
  names = sorted(os.listdir(directory))
  probe.say('%s: %d entries' % (directory, len(names)))
  for name in names:
    full = os.path.join(directory, name)
    if os.path.isfile(full):
      probe.say('  %-60s %d' % (name, os.path.getsize(full)))
    else:
      probe.say('  %s%s' % (name, os.sep))
  probe.archive(
      'gn_files', [
          os.path.join(directory, name)
          for name in names
          if name == 'args.gn' or name.endswith('.ninja')
      ]
  )
  for name in names:
    if name.startswith('environment.'):
      environment_file(probe, os.path.join(directory, name))
  try:
    with open(os.path.join(directory, 'args.gn'), encoding='utf-8', errors='replace') as stream:
      probe.say('args.gn:')
      for line in stream.read().splitlines():
        probe.say('   | ' + bounded(line))
  except OSError as error:
    probe.say('args.gn: %s' % error)

  gn_exe = os.path.join(flutter, 'third_party', 'gn', 'gn' + EXE)
  ninja_exe = os.path.join(flutter, 'third_party', 'ninja', 'ninja' + EXE)
  if not os.path.isfile(ninja_exe):
    ninja_exe = shutil.which('ninja') or ninja_exe
  big = []
  _, path = probe.run(
      'gn_args', [gn_exe, 'args', out, '--list', '--short'],
      180,
      cwd=probe.engine_src,
      show=0,
      big=True
  )
  big.append(path)
  _, path = probe.run(
      'ninja_commands', [ninja_exe, '-C', out, '-t', 'commands'],
      300,
      cwd=probe.engine_src,
      show=0,
      big=True
  )
  big.append(path)
  probe.archive('gn_commands', big)
  _, path = probe.run(
      'gn_desc', [gn_exe, 'desc', out, '//*', '--format=json', '--all-toolchains'],
      420,
      cwd=probe.engine_src,
      show=0,
      big=True
  )
  probe.archive('gn_desc', [path])
  probe.archive('compile_commands', [os.path.join(directory, 'compile_commands.json')])


def find_bazelisk(engine_src):
  """bazelisk: the checkout's (DEPS, download_bazelisk), else the one on PATH, else None."""
  synced = os.path.join(engine_src, 'flutter', 'third_party', 'bazelisk', 'bazelisk' + EXE)
  if os.path.isfile(synced):
    return synced
  return shutil.which('bazelisk')


def bazel_version(repo_root):
  """The Bazel release the repository names."""
  try:
    with open(os.path.join(repo_root, '.bazelversion'), encoding='utf-8') as stream:
      return stream.read().strip()
  except OSError:
    return ''


def workers_platform(engine_src):
  """The Windows workers' platform of the GN builds' reclient configuration: its properties.

  The file belongs to an internal package: its values go to Bazel's command
  line and are not printed.
  """
  path = os.path.join(engine_src, 'flutter', 'build', 'rbe', 'rewrapper-windows-x64.cfg')
  try:
    with open(path, encoding='utf-8') as stream:
      for line in stream:
        if line.startswith('platform='):
          return [item for item in line[len('platform='):].strip().split(',') if '=' in item]
  except OSError:
    pass
  return []


def bazel(probe, home):
  """Bazel's first steps: the release, a scratch workspace, the repository."""
  bazelisk = find_bazelisk(probe.engine_src)
  if not bazelisk:
    probe.say('no bazelisk in the checkout (download_bazelisk) or on PATH: nothing to run')
    return
  version = bazel_version(probe.repo_root)
  probe.say('bazelisk: %s; .bazelversion: %s' % (bazelisk, version))
  environment = dict(os.environ)
  environment['BAZELISK_HOME'] = os.path.join(home, 'bazelisk')
  verdict, _ = probe.run(
      'bazel_version', [bazelisk, '--version'], 420, cwd=probe.repo_root, env=environment, show=8
  )
  if verdict != 'exit 0':
    probe.say('bazelisk did not get Bazel: the Bazel commands are not tried')
    return
  startup = ['--output_user_root=' + os.path.join(home, 'o'), '--max_idle_secs=60']

  # A workspace of its own: what Bazel does on this machine whatever the
  # repository asks of it.
  scratch = os.path.join(home, 'ws')
  os.makedirs(scratch)
  for name, text in (('MODULE.bazel', SCRATCH_MODULE), ('BUILD.bazel', SCRATCH_BUILD),
                     ('hello.cc', SCRATCH_SOURCE), ('.bazelversion', version + '\n')):
    with open(os.path.join(scratch, name), 'w', encoding='utf-8', newline='\n') as stream:
      stream.write(text)

  def in_scratch(name, arguments, limit=240, env=None, shown=None):
    return probe.run(
        'scratch_' + name, [bazelisk] + startup + arguments,
        limit,
        cwd=scratch,
        env=env or environment,
        show=25,
        shown=shown
    )

  in_scratch('batch_genrule', ['build'] + PLAIN + ['//:bat'], limit=420)
  in_scratch('shell_genrule', ['build'] + PLAIN + ['//:sh'])
  in_scratch('cc_default', ['build'] + PLAIN + ['//:hello'])
  if IS_WINDOWS:
    clang_cl = [
        '--extra_toolchains=@local_config_cc//:cc-toolchain-x64_windows-clang-cl',
        '--extra_execution_platforms=//:x64_windows-clang-cl',
    ]
    with_package = dict(environment)
    try:
      with open(os.path.join(probe.engine_src, 'build', 'win_toolchain.json'),
                encoding='utf-8') as stream:
        toolchain = json.load(stream)
      with_package['BAZEL_VC'] = os.path.join(toolchain['path'], 'VC')
    except (OSError, ValueError, KeyError) as error:
      probe.say('build/win_toolchain.json: %s' % bounded(str(error)))
    with_package['BAZEL_LLVM'] = os.path.join(
        probe.engine_src, 'flutter', 'buildtools', 'windows-x64', 'clang'
    )
    probe.say('BAZEL_VC=%s' % with_package.get('BAZEL_VC'))
    probe.say('BAZEL_LLVM=%s' % with_package['BAZEL_LLVM'])
    in_scratch('cc_package_msvc', ['build'] + PLAIN + ['//:hello'], env=with_package)
    in_scratch('cc_package_clang_cl', ['build'] + PLAIN + clang_cl + ['//:hello'], env=with_package)
    in_scratch(
        'cc_package_clang_cl_test',
        ['test'] + PLAIN + clang_cl + ['--test_output=all', '//:hello_test'],
        env=with_package
    )
  else:
    in_scratch('cc_default_test', ['test'] + PLAIN + ['--test_output=all', '//:hello_test'])
  probe.run('scratch_run_hello', [os.path.join(scratch, 'bazel-bin', 'hello' + EXE)], 60, show=4)

  # One action on the Windows workers of Flutter's RBE instance, as the GN
  # builds' reclient asks for them; the action's key is this run's alone.
  properties = workers_platform(probe.engine_src) if IS_WINDOWS else [
      'container-image=docker://gcr.io/cloud-marketplace/google/debian11@sha256:'
      '69e2789c9f3d28c6a0f13b25062c240ee7772be1f5e6d41bb4680b63eae6b304', 'OSFamily=Linux'
  ]
  probe.say(
      "the workers' platform has the properties: %s" %
      ' '.join(item.split('=')[0] for item in properties)
  )
  if properties:
    remote = ['build'] + PLAIN + REMOTE + ['--action_env=WINDOWS_PROBE_RUN=%d' % int(time.time())]
    in_scratch(
        'remote_genrule',
        remote + ['--remote_default_exec_properties=' + item for item in properties] +
        ['//:remote'],
        shown=[bazelisk] + startup + remote + ["(the platform's properties)", '//:remote']
    )
    probe.run(
        'scratch_remote_output', [
            sys.executable, '-c', 'import sys; print(open(sys.argv[1]).read())',
            os.path.join(scratch, 'bazel-bin', 'remote.txt')
        ],
        30,
        show=4
    )
  in_scratch('shutdown', ['shutdown'], limit=90)

  # The repository itself.
  def in_repository(name, arguments, limit, show=40):
    return probe.run(
        'repository_' + name, [bazelisk] + startup + arguments,
        limit,
        cwd=probe.repo_root,
        env=environment,
        show=show
    )

  in_repository('info', ['info'] + PLAIN + ['release'], 180)
  in_repository('mod_graph', ['mod'] + PLAIN + ['graph', '--depth=1'], 300)
  # Two repositories the build makes itself: the interpreter of its Python
  # actions, a package of the checkout (or a download), and the version, for
  # which a repository rule runs git.
  in_repository('query_cpython3', ['query'] + PLAIN + ['@cpython3//:all'], 300)
  in_repository('query_engine_version', ['query'] + PLAIN + ['@engine_version//:all'], 180)
  in_repository(
      'query_fml', ['query'] + PLAIN + ['--output=label_kind', '//engine/src/flutter/fml:all'], 420
  )
  in_repository(
      'query_packages',
      ['query'] + PLAIN + ['--keep_going', '--output=package', '//engine/src/flutter/...'],
      300,
      show=8
  )
  in_repository(
      'analysis_fml',
      ['build'] + PLAIN + ['--nobuild', '--keep_going', '//engine/src/flutter/fml:fml'], 300
  )
  in_repository('shutdown', ['shutdown'], 90)


def is_bazel_server(process_id):
  """Whether a process id is, now, a Bazel server's (a recorded id may have gone to another)."""
  try:
    if IS_WINDOWS:
      listed = subprocess.check_output([
          'tasklist', '/FI', 'PID eq %d' % process_id, '/FO', 'CSV', '/NH'
      ],
                                       stderr=subprocess.DEVNULL,
                                       stdin=subprocess.DEVNULL,
                                       timeout=60).decode(
                                           'utf-8', errors='replace'
                                       ).lower()
      return 'bazel' in listed or 'java' in listed
    # The server's own words, not its path: any process under a Bazel
    # output root has `bazel` in its command line.
    with open('/proc/%d/cmdline' % process_id, 'rb') as stream:
      return b'A-server.jar' in stream.read()
  except (OSError, subprocess.SubprocessError):
    return False


def end_servers(probe, output_root):
  """Ends the Bazel servers `shutdown` left under an output root, by their recorded ids.

  A server that outlived the script would hold the task's temporary
  directory, which the machine removes with the task.
  """
  try:
    bases = [os.path.join(output_root, name) for name in os.listdir(output_root)]
  except OSError:
    return
  for base in bases:
    # An output base is a directory of the output root, named by its
    # workspace's hash; its server writes its id there.
    try:
      with open(os.path.join(base, 'server', 'server.pid.txt'), encoding='utf-8') as stream:
        server = int(stream.read().strip())
    except (OSError, ValueError):
      continue
    if not is_bazel_server(server):
      continue
    probe.say('a Bazel server is still running (%d): ending it' % server)
    try:
      if IS_WINDOWS:
        subprocess.call(['taskkill', '/F', '/T', '/PID',
                         str(server)],
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        stdin=subprocess.DEVNULL,
                        timeout=60)
      else:
        os.kill(server, signal.SIGKILL)
    except (OSError, subprocess.SubprocessError):
      pass


def writable_then_retry(function, path, _):
  """shutil.rmtree's handler: Bazel's outputs are read-only, which stops a removal on Windows."""
  try:
    os.chmod(path, 0o700)
    function(path)
  except OSError:
    pass


def main(argv):
  """Runs the stages; the exit status is 0 whatever they found."""
  parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
  parser.add_argument(
      '--variant', default='ci/host_debug_unopt', help="GN's build directory under out/."
  )
  parser.add_argument(
      '--budget', type=int, default=BUDGET_SECS, help='Seconds for all the stages together.'
  )
  parser.add_argument('--skip', default='', help='Stages to leave out, by name, with commas.')
  parser.add_argument(
      '--engine-src',
      default=os.path.normpath(os.path.join(SCRIPT_DIR, '..', '..', '..')),
      help="The checkout's engine/src; this script's own by default."
  )
  arguments = parser.parse_args(argv[1:])
  logs_dir = os.environ.get('FLUTTER_LOGS_DIR') or tempfile.mkdtemp(prefix='windows_probe_logs')
  os.makedirs(logs_dir, exist_ok=True)
  probe = Probe(os.path.abspath(arguments.engine_src), logs_dir, arguments.budget)
  probe.watchdog(arguments.budget + WATCHDOG_GRACE_SECS)
  probe.say('windows_probe.py at %s' % time.strftime('%Y-%m-%d %H:%M:%S %z'))
  home = os.path.join(probe.scratch, 'b')
  os.makedirs(home)
  skipped = [name for name in arguments.skip.split(',') if name]
  stages = (
      ('machine', machine, (probe,)),
      ('tools', tools, (probe,)),
      ('gn', gn_build, (probe, arguments.variant)),
      ('bazel', bazel, (probe, home)),
  )
  for name, function, parameters in stages:
    if name in skipped:
      probe.say('')
      probe.say('#### %s: left out (--skip)' % name)
      continue
    probe.stage(name, function, *parameters)
  probe.finish()
  end_servers(probe, os.path.join(home, 'o'))
  shutil.rmtree(probe.scratch, onerror=writable_then_retry)
  return 0


if __name__ == '__main__':
  try:
    main(sys.argv)
  except BaseException as failure:  # pylint: disable=broad-except
    print('windows_probe.py: %s: %s' % (type(failure).__name__, failure), flush=True)
  sys.exit(0)
