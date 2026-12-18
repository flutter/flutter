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
    links, long paths), the names of its environment variables, and the
    variables cmd.exe gives itself where it inherits next to none;
  * the checkout's own tools and the Visual Studio package depot_tools keeps
    in the checkout (third_party/depot_tools/win_toolchain/vs_files);
  * GN's build beside it: its arguments, its toolchain file, every command
    of the build (`ninja -t commands`), every target as GN describes it
    (`gn desc`), the compile commands;
  * Bazel's first steps there: whether bazelisk gets the Bazel release
    .bazelversion names, what a workspace of a few small targets does (a
    batch genrule, a shell genrule, a C++ binary and two tests with the
    toolchain Bazel detects and with one written out for the checkout's
    clang-cl and that Visual Studio package, the tests again under the
    root .bazelrc's strict action environment and with links for runfiles,
    a remote action on the Windows workers), and how far the repository
    itself gets (its modules, its repositories, its packages, and the
    Windows toolchain's own test, built and run); and last GN's build of
    the Dart VM inside its Bazel action with its compiles on the Windows
    workers of Flutter's RBE instance, through reclient's proxy, which a
    wrapped build of a Windows host does not have yet.

What has passed here through bazel_ci.py, the way a step of CI runs its
tests, is the builder's own steps' since and no longer this script's: the
tests of the build's rules and scripts; the engine's first suites and
builds and the wrapped GN build of the Dart VM with its test, and these
with `--rbe`, which puts Bazel's own C++ compiles on the Windows workers of
Flutter's RBE instance. What the port's next targets need to know of the
machine is asked here again before they become a step.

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
import glob
import json
import os
import platform
import shutil
import signal
import stat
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
# later than this at the latest. The stages take a few minutes as they are;
# the room is for the commands that try the port's next targets before they
# become a step of the builder (GN's build of the Dart VM inside a Bazel
# action took seven minutes of the machine's own cores here).
BUDGET_SECS = 45 * 60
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

# The text files of the checkout whose line endings are reported: what Bazel
# and bash read there.
LINE_ENDINGS_OF = (
    '.bazelrc', '.bazelversion', 'MODULE.bazel', 'DEPS', 'build_defs/web/felt_test_run.sh',
    'build_defs/repositories/extensions.bzl'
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

genrule(
    name = "path",
    outs = ["path.txt"],
    cmd = "echo $$PATH > $@",
    cmd_bat = "echo %PATH% > $@",
)

cc_binary(
    name = "hello",
    srcs = ["hello.cc"],
)

cc_test(
    name = "hello_test",
    srcs = ["hello.cc"],
    data = ["data.txt"],
)

sh_test(
    name = "sh_test",
    srcs = ["sh_test.sh"],
    data = ["data.txt"],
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

SCRATCH_SHELL = """#!/bin/bash
echo "bash ${BASH_VERSION} on $(uname -s), in $(pwd)"
for name in RUNFILES_DIR RUNFILES_MANIFEST_FILE TEST_SRCDIR TEST_TMPDIR; do
  echo "${name}=${!name:-(not set)}"
done
if [[ -f data.txt ]]; then
  echo "data.txt is in the working directory: $(cat data.txt)"
else
  echo "no data.txt in the working directory"
fi
"""

SCRATCH_FILES = {
    'MODULE.bazel': SCRATCH_MODULE,
    'BUILD.bazel': SCRATCH_BUILD,
    'hello.cc': SCRATCH_SOURCE,
    'data.txt': 'a file of the runfiles\n',
    'sh_test.sh': SCRATCH_SHELL,
}

# A package of the scratch workspace with a C++ toolchain for Windows written
# out: rules_cc's own configuration rule for Windows, as the repository its
# detection generates instantiates it for clang-cl (BUILD.windows.tpl), with
# the tools and directories named here instead of detected.
TOOLCHAIN_BUILD = """load(
    "@rules_cc//cc/private/toolchain:windows_cc_toolchain_config.bzl",
    "cc_toolchain_config",
)
load("@rules_cc//cc/toolchains:cc_toolchain.bzl", "cc_toolchain")

filegroup(name = "empty")

cc_toolchain_config(
    name = "config",
    abi_libc_version = "local",
    abi_version = "local",
    archiver_flags = ["/MACHINE:X64"],
    compiler = "clang-cl",
    cpu = "x64_windows",
    cxx_builtin_include_directories = %(builtin)s,
    dbg_mode_debug_flag = "/DEBUG",
    default_link_flags = %(link_flags)s,
    fastbuild_mode_debug_flag = "/DEBUG",
    host_system_name = "local",
    msvc_cl_path = %(clang_cl)s,
    msvc_env_include = %(include)s,
    msvc_env_lib = %(lib)s,
    msvc_env_path = %(path)s,
    msvc_env_tmp = %(tmp)s,
    msvc_lib_path = %(llvm_lib)s,
    msvc_link_path = %(lld_link)s,
    msvc_ml_path = %(clang_cl)s,
    supports_parse_showincludes = True,
    target_libc = "msvcrt",
    target_system_name = "local",
    tool_paths = {
        "ar": %(llvm_lib)s,
        "cpp": %(clang_cl)s,
        "gcc": %(clang_cl)s,
        "gcov": "nop.bat",
        "ld": %(lld_link)s,
        "ml": %(clang_cl)s,
        "nm": "nop.bat",
        "objcopy": "nop.bat",
        "objdump": "nop.bat",
        "strip": "nop.bat",
    },
    toolchain_identifier = "probe_clang_cl_x64",
)

cc_toolchain(
    name = "cc_toolchain",
    all_files = ":empty",
    ar_files = ":empty",
    as_files = ":empty",
    compiler_files = ":empty",
    dwp_files = ":empty",
    linker_files = ":empty",
    objcopy_files = ":empty",
    strip_files = ":empty",
    supports_param_files = 1,
    toolchain_config = ":config",
    toolchain_identifier = "probe_clang_cl_x64",
)

toolchain(
    name = "clang_cl",
    exec_compatible_with = [
        "@platforms//cpu:x86_64",
        "@platforms//os:windows",
    ],
    target_compatible_with = [
        "@platforms//cpu:x86_64",
        "@platforms//os:windows",
    ],
    toolchain = ":cc_toolchain",
    toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
)
"""

# The Bazel flags that keep a command's output readable in a log.
PLAIN = ['--color=no', '--curses=no']

# GN's Windows builds link the C runtime statically (/MT, /MTd); so do these,
# the tools Bazel builds for itself included: nothing built here then looks
# for the runtime's DLLs when it runs.
STATIC_RUNTIME = ['--features=static_link_msvcrt', '--host_features=static_link_msvcrt']

# A test's output in the log, and its runfiles as a tree of links (on
# Windows Bazel writes only their manifest unless asked); a test that does
# not build does not keep the other from running.
TESTS = ['--test_output=all', '--enable_runfiles', '--keep_going']

# The root .bazelrc's choice for every action: an environment Bazel makes up,
# not the one Bazel was started in.
STRICT = ['--incompatible_strict_action_env']

# The scratch workspace's tests.
TEST_TARGETS = ['//:hello_test', '//:sh_test']

# The toolchain Bazel's detection makes of clang-cl, where it finds one.
DETECTED_CLANG_CL = [
    '--extra_toolchains=@local_config_cc//:cc-toolchain-x64_windows-clang-cl',
    '--extra_execution_platforms=//:x64_windows-clang-cl',
]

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


# What Windows says with an exit status of the 0xC... kind.
STATUSES = {
    0xC0000005: 'an access violation',
    0xC000007B: 'a DLL of the wrong kind',
    0xC0000135: 'a DLL the program needs was not found',
    0xC0000409: 'a fast fail, or a stack buffer overrun',
}


def status_note(verdict):
  """' (0xC0000135: ...)' for a verdict `exit N` whose N is a Windows status; else ''."""
  try:
    code = int(verdict[len('exit '):]) if verdict.startswith('exit ') else 0
  except ValueError:
    return ''
  if code < 0xC0000000:
    return ''
  return ' (0x%X%s)' % (code, ': ' + STATUSES[code] if code in STATUSES else '')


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
    # The Visual Studio package's directory and the x64 toolchain's variables
    # (environment_entries), once the GN stage has found them.
    self.package = None
    self.environment = {}
    # The homes a stage made outside the scratch directory (wrap_rbe's), whose
    # servers leave ends and which it removes.
    self.homes = []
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

  # pylint: disable=too-many-arguments,too-many-locals
  def run(
      self, name, command, limit, cwd=None, env=None, show=30, big=False, shown=None, hide=None
  ):
    """Runs a command with its output in a file; says how it ended, and the output's end.

    The output goes to a file, never to a pipe: a pipe stays open as long as
    any process the command started holds it, and reading it would wait for
    a Bazel server. A command over its limit is ended with what it started.
    `big` output goes to the scratch directory (the caller archives it), the
    rest to the logs directory. `shown` replaces the command in the report
    (a command with arguments that are not to be printed); the strings of
    `hide` are replaced in the output before any of it reaches the report
    or the logs directory. Returns the verdict -- 'exit N', 'TIMEOUT ...',
    'not started: ...' -- and the output's path.
    """
    directory = self.scratch if big or hide else self.logs_dir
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
        '-- %s: %s%s in %.1f s: %s' %
        (name, verdict, status_note(verdict), seconds, bounded(' '.join(shown or command), 600))
    )
    self.results.append(('  ' + name, verdict, seconds))
    if hide:
      path = self.without(path, hide)
    if show:
      self.tail(path, show)
    return verdict, path

  def without(self, path, hide):
    """Copies an output into the logs directory with the strings of `hide` replaced; the copy."""
    copy = os.path.join(self.logs_dir, os.path.basename(path))
    try:
      with open(path, 'rb') as stream:
        text = stream.read().decode('utf-8', errors='replace')
      for word in sorted(hide, key=len, reverse=True):
        if word:
          text = text.replace(word, '(not printed)')
      with open(copy, 'w', encoding='utf-8', errors='replace', newline='') as stream:
        stream.write(text)
    except OSError as error:
      self.say('   (the output is not kept: %s)' % bounded(str(error)))
    return copy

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

  def archive(self, name, paths, root=None):
    """Zips files into the logs directory as `name`; says the sizes.

    A file is stored under its own name, or under its path from `root`,
    for files of one name in several directories.
    """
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
          stored = os.path.relpath(path, root) if root else os.path.basename(path)
          archive.write(path, stored.replace(os.sep, '/'))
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


def bare_environment(environment):
  """The least a Windows program starts with: the system's root, and its System32 as PATH."""
  root = environment.get('SYSTEMROOT') or r'C:\Windows'
  return {'SYSTEMROOT': root, 'PATH': root + r'\System32'}


def cmd_own_variables(probe):
  """Says which variables cmd.exe has where it inherits two: the ones it gives itself.

  GN's Windows toolchain script holds the environment it makes from the
  Visual Studio package's JSON against the one cmd.exe prints after the
  package's SetEnv.cmd (build/toolchain/win/setup_toolchain.py), PATHEXT
  among the variables it compares. A Bazel action's environment has no
  PATHEXT, and the wrapped GN build names one for that script
  (dart_wrap/BUILD.bazel): needed if cmd.exe has one here.
  """
  probe.run(
      'cmd_own_variables', ['cmd.exe', '/c', 'set'], 30, env=bare_environment(os.environ), show=12
  )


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
  if IS_WINDOWS:
    cmd_own_variables(probe)
  for setting in ('core.symlinks', 'core.longpaths', 'core.autocrlf', 'core.filemode'):
    probe.run(
        'git_' + setting.replace('.', '_'), ['git', 'config', '--get', setting],
        30,
        cwd=probe.repo_root,
        show=2
    )
  for path in LINE_ENDINGS_OF:
    full = os.path.join(probe.repo_root, *path.split('/'))
    probe.say('line endings of %s: %s' % (path, line_endings(full)))


def link_kind(path):
  """' (symbolic link)', ' (reparse point)' -- a junction is one -- or '' for a plain entry."""
  try:
    if os.path.islink(path):
      return ' (symbolic link)'
    attributes = getattr(os.lstat(path), 'st_file_attributes', 0)
    if attributes & getattr(stat, 'FILE_ATTRIBUTE_REPARSE_POINT', 0x400):
      return ' (reparse point)'
  except OSError:
    pass
  return ''


def listing(probe, path, depth, limit=120):
  """A directory's entries, `depth` levels of them, at most `limit` lines; links are marked."""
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
      lines.append(
          '%s%s%s%s' % ('  ' * level, name, os.sep if is_directory else '', link_kind(full))
      )
      if is_directory and level < depth:
        walk(full, level + 1)

  probe.say('%s:' % path)
  walk(path, 1)
  for line in lines:
    probe.say(line)
  if len(lines) >= limit:
    probe.say('  ... (cut at %d entries)' % limit)


def tools(probe):
  """The checkout's tools, and where depot_tools keeps the Visual Studio package."""
  flutter = os.path.join(probe.engine_src, 'flutter')
  host = 'windows-x64' if IS_WINDOWS else ('mac-arm64' if sys.platform == 'darwin' else 'linux-x64')
  clang = os.path.join(flutter, 'buildtools', host, 'clang', 'bin')
  versions = (
      ('git', ['git', '--version']),
      ('bash', ['bash', '--version']),
      ('bash_uname', ['bash', '-c', 'uname -a; echo "bash is $BASH"; command -v cygpath sed awk']),
      ('ninja', [find_ninja(probe.engine_src) or 'ninja', '--version']),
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
  resources = clang_resources(os.path.dirname(clang))
  if resources:
    listing(probe, os.path.join(resources, 'lib'), 1, limit=60)
  listing(probe, os.path.join(flutter, 'prebuilts', host, 'dart-sdk', 'bin'), 1, limit=40)
  listing(probe, os.path.join(flutter, 'third_party', 'bazelisk'), 1, limit=20)
  listing(probe, os.path.join(flutter, 'third_party', 'cpython3'), 2, limit=40)
  listing(probe, os.path.join(flutter, 'build', 'rbe'), 1, limit=30)

  # depot_tools keeps the Visual Studio package in the checkout and describes
  # it in a file beside it.
  toolchain = os.path.join(flutter, 'third_party', 'depot_tools', 'win_toolchain')
  description = os.path.join(toolchain, 'data.json')
  try:
    with open(description, encoding='utf-8') as stream:
      probe.say('%s:' % description)
      for line in stream.read().splitlines()[:60]:
        probe.say('   | ' + bounded(line))
  except OSError as error:
    probe.say('%s: %s' % (description, bounded(str(error))))
  listing(probe, toolchain, 2, limit=40)
  toolchain_root = os.environ.get('DEPOT_TOOLS_WIN_TOOLCHAIN_ROOT')
  if toolchain_root:
    listing(probe, toolchain_root, 2, limit=60)


# What an environment file of GN's Windows toolchain holds for the compiler
# and the linker. The file keeps other variables too (setup_toolchain.py);
# those are not reported.
TOOLCHAIN_VARIABLES = ('include', 'lib', 'libpath', 'path', 'pathext', 'systemroot')


def clang_resources(clang):
  """clang's resource directory (lib/clang/<version>) in the toolchain `clang`, or None."""
  versions = os.path.join(clang, 'lib', 'clang')
  try:
    names = sorted(os.listdir(versions), reverse=True)
  except OSError:
    return None
  for name in names:
    if os.path.isdir(os.path.join(versions, name, 'include')):
      return os.path.join(versions, name)
  return None


def environment_entries(path):
  """An environment file of GN's Windows toolchain (NUL-separated NAME=value) as a dictionary.

  The names are lowered; an unreadable file is an empty dictionary.
  """
  try:
    with open(path, 'rb') as stream:
      entries = stream.read().decode('utf-8', errors='replace').split('\0')
  except OSError:
    return {}
  values = {}
  for entry in entries:
    name, separator, value = entry.partition('=')
    if separator and name:
      values[name.lower()] = value
  return values


def environment_file(probe, path):
  """The toolchain's variables of an environment file, in the report."""
  values = environment_entries(path)
  probe.say('%s:%s' % (os.path.basename(path), '' if values else ' unreadable, or empty'))
  for name in TOOLCHAIN_VARIABLES:
    if name in values:
      probe.say('  %s=' % name.upper())
      for item in values[name].split(';'):
        probe.say('     %s' % item)


def package_root(values):
  """The Visual Studio package's directory, from an environment file's INCLUDE; None if not there.

  The entry `<package>\\VC\\Tools\\MSVC\\<version>\\include` names it.
  """
  for item in values.get('include', '').split(';'):
    parts = item.replace('/', '\\').rstrip('\\').split('\\')
    lowered = [part.lower() for part in parts]
    if lowered[-1:] == ['include'] and lowered[-5:-2] == ['vc', 'tools', 'msvc']:
      return '\\'.join(parts[:-5])
  return None


def find_package(engine_src):
  """The Visual Studio package depot_tools keeps in the checkout: its directory, or None."""
  packages = os.path.join(
      engine_src, 'flutter', 'third_party', 'depot_tools', 'win_toolchain', 'vs_files'
  )
  try:
    names = sorted(os.listdir(packages))
  except OSError:
    return None
  for name in names:
    if os.path.isdir(os.path.join(packages, name, 'VC')):
      return os.path.join(packages, name)
  return None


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
      if name == 'environment.x64':
        probe.environment = environment_entries(os.path.join(directory, name))
  probe.package = package_root(probe.environment) or find_package(probe.engine_src)
  if probe.package:
    probe.say('the Visual Studio package: %s' % probe.package)
    listing(probe, probe.package, 2, limit=60)
    listing(probe, os.path.join(probe.package, 'VC'), 4, limit=80)
    listing(probe, os.path.join(probe.package, 'Windows Kits', '10'), 2, limit=40)
  try:
    with open(os.path.join(directory, 'args.gn'), encoding='utf-8', errors='replace') as stream:
      probe.say('args.gn:')
      for line in stream.read().splitlines():
        probe.say('   | ' + bounded(line))
  except OSError as error:
    probe.say('args.gn: %s' % error)

  gn_exe = os.path.join(flutter, 'third_party', 'gn', 'gn' + EXE)
  ninja_exe = find_ninja(probe.engine_src) or 'ninja'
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
  """bazelisk: the checkout's (DEPS, download_bazelisk), else the one on PATH, else None.

  The package's program is `bazelisk` on every host: on Windows too it has
  no `.exe` (seen on a bot, 12 December 2026).
  """
  for name in ('bazelisk.exe', 'bazelisk'):
    synced = os.path.join(engine_src, 'flutter', 'third_party', 'bazelisk', name)
    if os.path.isfile(synced):
      return synced
  return shutil.which('bazelisk')


def find_ninja(engine_src):
  """ninja: the checkout's, where the recipe runs it from, else the one on PATH, else None.

  DEPS puts it in third_party/ninja at the repository's root; the wrapper
  depot_tools has on PATH wants a depot_tools that a bot's is not.
  """
  repo_root = os.path.normpath(os.path.join(engine_src, '..', '..'))
  program = os.path.join(repo_root, 'third_party', 'ninja', 'ninja' + EXE)
  if os.path.isfile(program):
    return program
  return shutil.which('ninja')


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


# The DLLs of the Visual C++ runtime that Bazel's own Windows programs load.
# Windows does not have them by itself: an installed redistributable brings
# them, and the Visual Studio package keeps them in its runtime directories
# (GN's environment files put the first of those on PATH).
RUNTIME_DLLS = ('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')


def runtime_directories(package):
  """The Visual Studio package's directories that have the C++ runtime's DLLs for x64 programs."""
  candidates = (os.path.join(package, 'sys64'), os.path.join(package, 'VC', 'bin', 'amd64'))
  return [
      directory for directory in candidates
      if all(os.path.isfile(os.path.join(directory, name)) for name in RUNTIME_DLLS)
  ]


def found_on_path(name, path):
  """The first directory of a PATH's value that has the file `name`, or None."""
  for directory in path.split(os.pathsep):
    if directory and os.path.isfile(os.path.join(directory, name)):
      return directory
  return None


def with_runtime(probe, environment):
  """Puts the C++ runtime's DLLs on an environment's PATH; the directory that has them, or None.

  Says where PATH has each DLL before, and what it begins with after.
  """
  path = environment.get('PATH', '')
  # Windows looks in its system directory before PATH.
  system = os.path.join(os.environ.get('SystemRoot', r'C:\Windows'), 'System32')
  for name in RUNTIME_DLLS:
    probe.say(
        '%-20s on PATH: %s; in %s: %s' % (
            name, found_on_path(name, path) or
            'nowhere', system, 'yes' if os.path.isfile(os.path.join(system, name)) else 'no'
        )
    )
  package = probe.package or find_package(probe.engine_src)
  directories = runtime_directories(package) if package else []
  if not directories:
    probe.say('no runtime directory of the Visual Studio package has them: PATH stays as it is')
    return None
  environment['PATH'] = directories[0] + os.pathsep + path
  probe.say('PATH of the Bazel commands begins with %s' % directories[0])
  return directories[0]


def runtime_beside(bazelisk_home, runtime):
  """Copies the C++ runtime's DLLs beside each Bazel program bazelisk has downloaded; where to."""
  directories = []
  for directory, _, names in os.walk(bazelisk_home):
    if any(name.lower().startswith('bazel') and name.lower().endswith('.exe') for name in names):
      for name in RUNTIME_DLLS:
        shutil.copy(os.path.join(runtime, name), os.path.join(directory, name))
      directories.append(directory)
  return directories


def usable_bazelisk(probe, home, environment, runtime=None, windows=IS_WINDOWS):
  """The bazelisk the stage runs, once it has shown its Bazel's version; None when none does.

  A Windows package's program has no `.exe`. Windows starts it as it is
  (seen on a bot); a copy with the extension is tried where it does not.
  Bazel's own program loads the C++ runtime's DLLs: if it does not start
  with them on PATH either, they are copied beside it from `runtime`, the
  directory that has them.
  """
  bazelisk = find_bazelisk(probe.engine_src)
  if not bazelisk:
    probe.say('no bazelisk in the checkout (download_bazelisk) or on PATH: nothing to run')
    return None
  probe.say('bazelisk: %s; .bazelversion: %s' % (bazelisk, bazel_version(probe.repo_root)))

  def version(name):
    verdict, _ = probe.run(
        name, [bazelisk, '--version'], 420, cwd=probe.repo_root, env=environment, show=8
    )
    return verdict

  verdict = version('bazel_version')
  if windows and verdict.startswith('not started') and not bazelisk.lower().endswith('.exe'):
    copy = os.path.join(home, 'bazelisk.exe')
    shutil.copy(bazelisk, copy)
    os.chmod(copy, 0o755)
    bazelisk = copy
    verdict = version('bazel_version_of_a_copy')
  if windows and runtime and verdict.startswith('exit ') and verdict != 'exit 0':
    beside = runtime_beside(environment['BAZELISK_HOME'], runtime)
    probe.say("the C++ runtime's DLLs copied beside Bazel: %s" % (', '.join(beside) or 'nowhere'))
    if beside:
      verdict = version('bazel_version_with_the_runtime_beside_it')
  if verdict == 'exit 0':
    return bazelisk
  probe.say('bazelisk did not get Bazel: the Bazel commands are not tried')
  return None


def write_files(directory, files):
  """Writes text files, their lines ending as on Linux, into a directory it makes.

  A shell script is made executable: Bazel wants a test's script so.
  """
  os.makedirs(directory, exist_ok=True)
  for name, text in files.items():
    path = os.path.join(directory, name)
    with open(path, 'w', encoding='utf-8', newline='\n') as stream:
      stream.write(text)
    if name.endswith('.sh'):
      os.chmod(path, 0o755)


def starlark(value):
  """A string, or a list of strings, as Starlark writes it."""
  return json.dumps(value, ensure_ascii=False)


def toolchain_packages(package, clang, environment, temporary):
  """The scratch workspace's toolchain packages, by name: a BUILD file and the flags it wants.

  `toolchain_sysroot` names the Visual Studio package to clang-cl and to
  lld-link (/winsysroot), as GN's compile commands do: to lld-link among
  the rule's link flags, to clang-cl with --copt and --host_copt, the rule
  having no attribute for compile flags that its clang-cl branch reads.
  `toolchain_environment`, there when GN's environment file was read, gives
  the tools its INCLUDE and LIB, as GN's link commands get them
  (build/toolchain/win/tool_wrapper.py). The tools are clang-cl, lld-link
  and llvm-lib of the toolchain `clang`.
  """

  def tool(name):
    return starlark(os.path.join(clang, 'bin', name + '.exe').replace('\\', '/'))

  resources = clang_resources(clang)
  builtin = [os.path.join(resources, 'include')] if resources else []
  common = {
      'clang_cl': tool('clang-cl'),
      'lld_link': tool('lld-link'),
      'llvm_lib': tool('llvm-lib'),
      'path': starlark(environment.get('path') or os.environ.get('PATH', '')),
      'tmp': starlark(temporary),
  }
  packages = {}
  if package:
    # The rule wants INCLUDE and LIB to have values; with /winsysroot neither
    # tool reads them.
    text = TOOLCHAIN_BUILD % dict(
        common,
        builtin=starlark([package] + builtin),
        link_flags=starlark(['/MACHINE:X64', '/winsysroot:' + package]),
        include=starlark('windows_probe_unused'),
        lib=starlark('windows_probe_unused')
    )
    sysroot = '/winsysroot' + package
    packages['toolchain_sysroot'] = (text, ['--copt=' + sysroot, '--host_copt=' + sysroot])
  if environment.get('include') and environment.get('lib'):
    directories = [item for item in environment['include'].split(';') if item]
    text = TOOLCHAIN_BUILD % dict(
        common,
        builtin=starlark(directories + builtin),
        link_flags=starlark(['/MACHINE:X64']),
        include=starlark(environment['include']),
        lib=starlark(environment['lib'])
    )
    packages['toolchain_environment'] = (text, [])
  return packages


def hidden(properties):
  """What of the workers' platform must not show: each property, each value, a value's parts.

  The parts are what a message may quote of a container image without
  quoting all of it: the value after its scheme, and what stands before and
  after its `@`. Of the values and the parts, the ones of some length: a
  short one is a word of every log.
  """
  words = list(properties)
  for item in properties:
    value = item.split('=', 1)[1]
    wholes = [value, value.split('://', 1)[-1]]
    for part in wholes + [part for whole in wholes for part in whole.split('@')]:
      if len(part) > 10 and part not in words:
        words.append(part)
  return words


class Scratch:
  """The Bazel stage's own workspace: where it is and how Bazel runs there."""

  def __init__(self, probe, directory, command, environment):
    self.probe = probe
    self.directory = directory
    self.command = command
    self.environment = environment

  # pylint: disable=too-many-arguments
  def bazel(self, name, arguments, limit=240, env=None, shown=None, hide=None):
    """Runs a Bazel command in the workspace."""
    return self.probe.run(
        'scratch_' + name,
        self.command + arguments,
        limit,
        cwd=self.directory,
        env=env or self.environment,
        show=25,
        shown=shown,
        hide=hide
    )

  def run_hello(self, name):
    """Runs the C++ binary the last build left."""
    self.probe.run(
        'scratch_run_' + name, [os.path.join(self.directory, 'bazel-bin', 'hello' + EXE)],
        60,
        show=4
    )

  def output(self, name, file_name):
    """The text of a file the last build left in bazel-bin, said under `name`; None if unread."""
    path = os.path.join(self.directory, 'bazel-bin', file_name)
    try:
      with open(path, encoding='utf-8', errors='replace') as stream:
        text = stream.read().strip()
    except OSError as error:
      self.probe.say('%s: %s' % (name, bounded(str(error))))
      return None
    self.probe.say('%s: %s' % (name, bounded(text, 4000)))
    return text

  def runfiles(self, name):
    """A test's runfiles, as the last test command left them."""
    listing(
        self.probe,
        os.path.join(self.directory, 'bazel-bin', name + EXE + '.runfiles'),
        2,
        limit=20
    )


def windows_cc(scratch):
  """C++ on Windows: Bazel's detection, told where the tools are; then toolchains written out.

  Returns the flags of the first written-out toolchain that built the
  binary, or None.
  """
  probe = scratch.probe
  clang = os.path.join(probe.engine_src, 'flutter', 'buildtools', 'windows-x64', 'clang')
  package = probe.package or find_package(probe.engine_src)
  detected = dict(scratch.environment, BAZEL_LLVM=clang)
  if package:
    detected['BAZEL_VC'] = os.path.join(package, 'VC')
  for name in ('BAZEL_VC', 'BAZEL_LLVM'):
    probe.say('%s=%s' % (name, detected.get(name)))
  scratch.bazel('cc_detected_msvc', ['build'] + PLAIN + ['//:hello'], env=detected)
  scratch.bazel(
      'cc_detected_clang_cl', ['build'] + PLAIN + DETECTED_CLANG_CL + ['//:hello'], env=detected
  )

  # The detection looks for a Visual Studio installation (its VCVARSALL.BAT),
  # which the package is not: the same toolchain rule, with everything named.
  packages = toolchain_packages(package, clang, probe.environment, tempfile.gettempdir())
  if not packages:
    probe.say('no toolchain is written out: the Visual Studio package was not found')
  built = None
  for name in sorted(packages, reverse=True):
    text, flags = packages[name]
    write_files(
        os.path.join(scratch.directory, name), {'BUILD.bazel': text, 'nop.bat': '@echo off\n'}
    )
    flags = PLAIN + STATIC_RUNTIME + ['--extra_toolchains=//%s:clang_cl' % name] + flags
    verdict, _ = scratch.bazel(
        'cc_' + name, ['build'] + flags + ['--subcommands', '//:hello'], limit=420
    )
    if verdict == 'exit 0':
      built = built or flags
      scratch.run_hello(name)
  return built


def strict_environment(scratch, built, runtime):
  """The strict action environment on this machine, and the tests under it; a PATH for it.

  The root .bazelrc gives every action an environment of Bazel's making
  (STRICT), whose PATH is not this process's. The programs Bazel brings for
  a test -- its test wrapper, a shell test's launcher -- load the C++
  runtime's DLLs as Bazel's own program does, so on a machine that has them
  only in the Visual Studio package they start only if an action's PATH
  names `runtime`, the directory that has them. The tests run under the
  strict environment as it is, then with that directory put before its PATH
  (--action_env, and --host_action_env for what is built to run in the
  build). Returns the second PATH, which a build of the repository would
  name on this machine, or None when there is none to name.
  """
  scratch.bazel('strict_path', ['build'] + PLAIN + STRICT + ['//:path'])
  path = scratch.output('PATH of an action under the strict environment', 'path.txt')
  scratch.bazel('strict_tests', ['test'] + built + TESTS + STRICT + TEST_TARGETS, limit=420)
  if not path or not runtime:
    return None
  named = runtime + os.pathsep + path
  with_runtime_named = ['--action_env=PATH=' + named, '--host_action_env=PATH=' + named]
  scratch.bazel(
      'strict_tests_with_runtime',
      ['test'] + built + TESTS + STRICT + with_runtime_named + TEST_TARGETS,
      limit=420
  )
  return named


def linked_runfiles(scratch, built):
  """The tests under --windows_enable_symlinks, a startup option: their runfiles, and Bazel's end.

  Without it Bazel on Windows copies where it would link. The option makes
  it a server of its own, which is also the one shut down here.
  """
  command = scratch.command + ['--windows_enable_symlinks']
  linked = Scratch(scratch.probe, scratch.directory, command, scratch.environment)
  linked.bazel('tests_with_symlinks', ['test'] + built + TESTS + TEST_TARGETS, limit=420)
  linked.runfiles('hello_test')
  linked.bazel('shutdown', ['shutdown'], limit=90)


# A Linux worker of Flutter's RBE instance, for a run of the probe on Linux.
LINUX_WORKERS = [
    'container-image=docker://gcr.io/cloud-marketplace/google/debian11@sha256:'
    '69e2789c9f3d28c6a0f13b25062c240ee7772be1f5e6d41bb4680b63eae6b304', 'OSFamily=Linux'
]


def remote_action(scratch):
  """One action on the workers of Flutter's RBE instance, as the GN builds' reclient asks for them.

  The action's key is this run's alone. The Windows workers' platform is a
  file of an internal package's: neither the command in the report nor
  Bazel's output shows it.
  """
  probe = scratch.probe
  properties = workers_platform(probe.engine_src) if IS_WINDOWS else LINUX_WORKERS
  probe.say(
      "the workers' platform has the properties: %s" %
      ' '.join(item.split('=')[0] for item in properties)
  )
  if not properties:
    return
  remote = ['build'] + PLAIN + REMOTE + ['--action_env=WINDOWS_PROBE_RUN=%d' % int(time.time())]
  scratch.bazel(
      'remote_genrule',
      remote + ['--remote_default_exec_properties=' + item for item in properties] + ['//:remote'],
      shown=scratch.command + remote + ["(the platform's properties)", '//:remote'],
      hide=hidden(properties)
  )
  probe.run(
      'scratch_remote_output', [
          sys.executable, '-c', 'import sys; print(open(sys.argv[1]).read())',
          os.path.join(scratch.directory, 'bazel-bin', 'remote.txt')
      ],
      30,
      show=4
  )


def scratch_workspace(probe, home, command, environment, runtime=None):
  """A workspace of its own: what Bazel does on this machine whatever the repository asks of it.

  `runtime` is the directory that has the C++ runtime's DLLs, when PATH
  was given one. Returns the PATH a build under the strict action
  environment would name for its actions here (strict_environment), or None.
  """
  scratch = Scratch(probe, os.path.join(home, 'ws'), command, environment)
  write_files(
      scratch.directory,
      dict(SCRATCH_FILES, **{'.bazelversion': bazel_version(probe.repo_root) + '\n'})
  )
  scratch.bazel('batch_genrule', ['build'] + PLAIN + ['//:bat'], limit=420)
  scratch.bazel('shell_genrule', ['build'] + PLAIN + ['//:sh'])
  verdict, _ = scratch.bazel('cc_default', ['build'] + PLAIN + ['//:hello'])
  if verdict == 'exit 0':
    scratch.run_hello('hello')
  built = windows_cc(scratch) if IS_WINDOWS else PLAIN
  action_path = None
  if built:
    scratch.bazel('tests', ['test'] + built + TESTS + TEST_TARGETS, limit=420)
    scratch.runfiles('hello_test')
    action_path = strict_environment(scratch, built, runtime)
  remote_action(scratch)
  if built:
    linked_runfiles(scratch, built)
  else:
    scratch.bazel('shutdown', ['shutdown'], limit=90)
  return action_path


# The Windows toolchain's own test (toolchains/tests): googletest and a few
# checks of the compiler, Microsoft's libraries and the SDK, a cc_test, which
# Windows starts without a launcher.
TOOLCHAIN_TEST = '//engine/src/flutter/build/bazel/toolchains/tests:windows_cc_toolchain_smoke_test'

# The first of the engine's suites with Windows branches in its generated
# BUILD files: fml and its unit tests over ICU, abseil and googletest, run
# as testing/run_tests.py runs a suite, through gtest-parallel.
ENGINE_TEST = '//engine/src/flutter/fml:fml_unittests'

# The script tests that build nothing of the engine, besides the probe's
# own: on Windows a batch file starts each through checkout_script_run.py,
# whose unit tests and the batch file's are the first of them
# (build_defs/testing); then the unit tests of three scripts of the build.
SCRIPT_TESTS = [
    '//build_defs/testing:all',
    '//build_defs/dist:archive_checksum_test',
    '//engine/src/flutter/testing:gtest_parallel_run_test',
    '//engine/src/flutter/build/bazel:bazel_ci_test',
]


def repository_commands(output_root, action_path=None):
  """The Bazel commands tried in the repository itself: name, arguments, time limit, lines shown.

  They show how far the repository gets on this host: its modules, the
  repositories a Windows build reads first -- one query each, so that one
  that fails does not hide the next --, its packages, and the Windows
  toolchain's own test, built unoptimized and optimized with the checkout's
  clang-cl against the Visual Studio package and run; then the repositories
  the engine's first suite there needs, and that suite, built and run the
  same way. `action_path` is the
  PATH the actions get (scratch_workspace); the test is also run once as the
  root .bazelrc alone has it. The checkout is the machine's, and its home
  directory outlives the task: so no command rewrites MODULE.bazel.lock,
  none keeps downloads or repositories in the caches the root .bazelrc names
  under the home directory (the scratch workspace's repository cache, under
  `output_root`, serves), and a build neither fills that .bazelrc's disk
  cache nor leaves Bazel's convenience links.
  """
  kept_out = PLAIN + [
      '--lockfile_mode=off',
      '--repository_cache=' + os.path.join(output_root, 'cache', 'repos', 'v1'),
      '--repo_contents_cache=',
  ]
  built = kept_out + [
      '--disk_cache=',
      '--experimental_convenience_symlinks=ignore',
      '--keep_going',
  ]
  kinds = kept_out + ['--output=label_kind']
  named = ['--action_env=PATH=' + action_path, '--host_action_env=PATH=' +
           action_path] if action_path else []
  toolchain_type = '@bazel_tools//tools/cpp:toolchain_type'
  tested = ['--test_output=all', TOOLCHAIN_TEST]
  # This script's own unit tests as the build runs them: a Python script of
  # the checkout under the synced interpreter, started on Windows by a batch
  # file through checkout_script_run.py.
  probe_test = '//engine/src/flutter/build/bazel:windows_probe_test'
  return [
      ('info', ['info'] + kept_out + ['release'], 180, 40),
      ('info_output_path', ['info'] + kept_out + ['output_path'], 180, 4),
      ('mod_graph', ['mod'] + kept_out + ['graph', '--depth=1'], 300, 40),
      # Whether the lock file is current on this host: `error` reads it, and
      # fails where the default, `update`, would rewrite it. A step of CI
      # runs with the default.
      (
          'mod_deps_lock', ['mod'] + [word for word in kept_out if word != '--lockfile_mode=off'] +
          ['--lockfile_mode=error', 'deps'], 300, 20
      ),
      ('query_host_platform', ['query'] + kept_out + ['@host_platform//:all'], 300, 12),
      ('query_engine_version', ['query'] + kept_out + ['@engine_version//:all'], 180, 12),
      # The same repository as a build of CI has it (the root .bazelrc's
      # --config=stamp, which --config=ci asks for): its rule then reads git
      # and runs the checkout's content hash script -- on Windows the
      # PowerShell one. Its files are the answer: the package has no rule.
      (
          'query_engine_version_stamped',
          ['query'] + kept_out + ['--repo_env=FLUTTER_BAZEL_STAMP=1', '@engine_version//:*'], 300,
          12
      ),
      ('query_cpython3', ['query'] + kinds + ['@cpython3//:all'], 300, 12),
      ('query_clang', ['query'] + kinds + ['kind(filegroup, @clang_windows_x64//:all)'], 300, 12),
      ('query_dart_sdk', ['query'] + kinds + ['@dart_sdk_windows_x64//:all'], 300, 20),
      ('query_win_toolchain', ['query'] + kinds + ['@win_toolchain//:all'], 300, 12),
      ('query_googletest', ['query'] + kinds + ['@googletest//:all'], 300, 12),
      # The package of the registered C++ toolchains: every analysis loads it.
      (
          'query_toolchains',
          ['query'] + kinds + ['//engine/src/flutter/build/bazel/toolchains:all'], 300, 12
      ),
      ('query_fml', ['query'] + kinds + ['//engine/src/flutter/fml:all'], 420, 12),
      (
          'query_packages',
          ['query'] + kept_out + ['--keep_going', '--output=package', '//engine/src/flutter/...'],
          300, 8
      ),
      (
          'test_toolchain', ['test'] + built + named +
          ['-c', 'dbg', '--subcommands', '--toolchain_resolution_debug=' + toolchain_type] + tested,
          900, 120
      ),
      ('test_toolchain_optimized', ['test'] + built + named + ['-c', 'opt'] + tested, 600, 60),
      ('test_toolchain_strict', ['test'] + built + ['-c', 'dbg'] + tested, 600, 60),
      ('query_icu', ['query'] + kinds + ['kind(cc_library, @icu//:all)'], 300, 12),
      (
          'query_abseil', ['query'] + kinds + ['kind(cc_library, @abseil-cpp//absl/base:all)'], 300,
          12
      ),
      ('query_gtest_parallel', ['query'] + kinds + ['@gtest_parallel//:all'], 300, 12),
      ('analysis_engine_test', ['build'] + built + ['--nobuild', ENGINE_TEST], 420, 40),
      (
          'test_engine_test',
          ['test'] + built + named + ['-c', 'dbg', '--test_output=errors', ENGINE_TEST], 1200, 80
      ),
      ('analysis_fml', ['build'] + built + ['--nobuild', '//engine/src/flutter/fml:fml'], 300, 40),
      ('analysis_probe_test', ['build'] + built + ['--nobuild', probe_test], 300, 40),
      ('test_probe_test', ['test'] + built + named + ['--test_output=errors', probe_test], 420, 40),
      (
          'test_script_tests', ['test'] + built + named + ['--test_output=errors'] + SCRIPT_TESTS,
          600, 60
      ),
      ('shutdown', ['shutdown'], 90, 40),
  ]


def last_line(path):
  """The last line of a text file that is not empty, or None."""
  try:
    with open(path, encoding='utf-8', errors='replace') as stream:
      lines = [line.strip() for line in stream.read().splitlines() if line.strip()]
  except OSError:
    return None
  return lines[-1] if lines else None


def response_files(directory):
  """The response files Bazel wrote under a directory: a compile's and a link's arguments."""
  found = []
  for parent, _, names in os.walk(directory):
    found += [os.path.join(parent, name) for name in names if name.endswith('.params')]
  return sorted(found)


# The wrapped GN build that is tried with its compiles on the instance's
# Windows workers, through reclient's proxy inside its action (wrap_rbe):
# GN's build of the Dart VM, by its small test, and the flag that gives a
# wrapped build the proxy (bazel_ci.py's WRAP_RBE_FLAG, which `--rbe` does
# not add on a Windows host). On the machine's own cores that build takes
# six minutes; the command gets the time for that and for a proxy that
# serves nothing.
WRAP_RBE_TEST = '//engine/src/flutter/build/bazel/dart_wrap/tests:dart_vm_smoke_test'
WRAP_RBE_FLAG = '--//engine/src/flutter/build/bazel:wrap_rbe'
WRAP_RBE_SECS = 20 * 60

# The directory under bazel_ci.py's home that is its output root.
CI_OUTPUT_ROOT = 'output'

# The name of bazel_ci.py's home in a bot's temporary directory (its
# bazel_home), and the names the trial's home may take beside it: as long,
# so that a wrapped build's directory is as long and as deep in the trial as
# in the builder's step. reclient's scanner opens a header of the Windows
# SDK by the build directory, GN's relative path to the Visual Studio
# package and the header's own, joined; under the stage's own home, four
# characters longer and a directory deeper than the builder's, four such
# paths of four in the scanner's log were 260 characters long and not
# opened, while the files that named them, at 245 to 254, were (the trial
# of 17 December: 1,761 of 1,814 compiles fell back to the bot's cores).
CI_HOME_NAME = 'bazel_ci'
WRAP_RBE_HOMES = tuple('bazel_w%d' % number for number in range(10))

# What is read of a proxy's directory (proxy_record), as a program of its
# own so that its output goes the way of every command's: the files, the
# proxy's count of the compiles by how they ended (rbe_metrics.txt), of the
# record of every compile (*.rrpl) the kinds of its lines that name a
# status, with their counts, and the first messages; and of each log the
# kinds of its lines with their counts (a kind is the place in the source
# that wrote the line and its first words, with paths, ids and numbers left
# out), the headers the dependency scanner did not find, the headers a
# worker's compile did not find and its other errors, and the log's end. A
# header the scanner did not find is given with the length of the path it
# would have beside the file that names it, from the wrapped build's
# directory, which is where the scanner forms its paths: the one directory
# of the root's `out` beside the proxy's (gn_build.py's layout). And of the
# record, when it is the whole one (a Windows host's: gn_build_windows.py),
# the files that were sent for the first compile that failed on a worker
# and for the first that was compiled there: how many, the compiler's own
# headers among them by place and by name, the headers the workers did not
# find, and the programs.
PROXY_RECORD = r"""
import collections, glob, os, re, sys
directory = sys.argv[1]
names = sorted(os.listdir(directory))
for name in names:
    path = os.path.join(directory, name)
    print('%12s  %s' % (os.path.getsize(path) if os.path.isfile(path) else 'directory', name))
def lines_of(name, limit):
    with open(os.path.join(directory, name), encoding='utf-8', errors='replace') as stream:
        return stream.read(limit).splitlines()
def records_of(name):
    block = []
    with open(os.path.join(directory, name), encoding='utf-8', errors='replace') as stream:
        for line in stream:
            line = line.rstrip('\r\n')
            if line:
                block.append(line)
            elif block and block[-1] == '':
                yield block[:-1]
                block = []
            elif block:
                block.append('')
    while block and block[-1] == '':
        block.pop()
    if block:
        yield block
builds = glob.glob(os.path.join(os.path.dirname(directory), 'root', 'out', '*'))
build = builds[0] if len(builds) == 1 else None
if build:
    print('the build directory: %s (%d characters)' % (build, len(build)))
else:
    print('the build directory: not told apart (%d under the root\'s out)' % len(builds))
def kinds_of(lines):
    kinds = collections.Counter()
    for line in lines:
        match = re.match(r'[IWEF]\d+ [\d:.]+\s+\d+ ([\w.]+:\d+)\] (.*)', line)
        if match:
            words = re.sub(r'\S*[\\/]\S*', '<path>', match.group(2)[:300])
            words = re.sub(r'\b(?=[0-9a-f-]*-)[0-9a-f-]{12,}\b', 'ID', words)
            kinds[match.group(1) + '] ' + re.sub(r'\d+', 'N', words)[:100]] += 1
    return kinds
def missed_of(lines):
    missed = collections.Counter()
    for line in lines:
        if 'HandleInclude failed' in line:
            match = re.search(r'#include [<"]([^>"]+)[>"] from (.*?) \[dir:', line)
            if match:
                missed[match.groups()] += 1
    return missed
def refused_of(lines):
    lacked = collections.Counter()
    errors = collections.Counter()
    for line in lines:
        if 'error:' in line:
            match = re.search(r"([^\\/\s(]+)\(\d+,\d+\): fatal error: '([^']+)' file not found", line)
            if match:
                lacked[(match.group(2), match.group(1))] += 1
                continue
            match = re.search(r'(?:fatal )?error: (.{1,90})', line)
            if match and not re.match(r'[IWEF]\d+ ', line):
                errors[re.sub(r'\d+', 'N', re.sub(r'\S*[\\/]\S*', '<path>', match.group(1)))] += 1
    return lacked, errors
def beside(header, source):
    return source[:max(source.rfind('/'), source.rfind('\\')) + 1] + header
def plain(text):
    return text.replace('\\\\', '\\')
logs = {}
lacking = set()
for name in names:
    if '.log' in name or 'outerr' in name:
        lines = lines_of(name, 1 << 26)
        logs[name] = (kinds_of(lines), missed_of(lines), refused_of(lines), lines[-40:])
        lacking.update(header for header, _ in logs[name][2][0])
for name in names:
    if name == 'rbe_metrics.txt':
        print('== ' + name)
        for line in lines_of(name, 1 << 20)[:400]:
            print(line[:300])
    elif name.endswith('.rrpl'):
        statuses = collections.Counter()
        messages = []
        sent = {}
        for block in records_of(name):
            found = []
            for line in block:
                if 'status' not in line and 'msg:' not in line:
                    continue
                found += re.findall(r'status:\s*"?([A-Za-z_]+)', line)
                for message in re.findall(r'msg:\s*"((?:[^"\\]|\\.){1,300})', line):
                    if message not in messages and len(messages) < 12:
                        messages.append(message)
            statuses.update(found)
            if 'NON_ZERO_EXIT' in found:
                kind = 'failed on a worker'
            elif 'STATUS_REMOTE_EXECUTION' in found:
                kind = 'was compiled on a worker'
            else:
                continue
            if kind not in sent:
                inputs = [plain(m.group(1)) for m in (re.match(r'\s*inputs: "(.*)"$', l) for l in block) if m]
                words = [plain(m.group(1)) for m in (re.match(r'\s*args: "(.*)"$', l) for l in block) if m]
                if inputs:
                    sent[kind] = (inputs, words)
        counts = ', '.join('%s %d' % item for item in statuses.most_common())
        print('== ' + name + ': statuses ' + counts)
        for message in messages:
            print('   msg: ' + message)
        for kind, (inputs, words) in sorted(sent.items()):
            print('== the files sent for a compile that %s: %d' % (kind, len(inputs)))
            print('   its first words: ' + ' '.join(words[:2])[:400])
            sources = [word for word in words if re.search(r'\.(c|cc|cpp|S|asm)$', word)]
            print('   its source: ' + ' '.join(sources)[:300])
            own = [one for one in inputs if re.search(r'[\\/]lib[\\/]clang[\\/]', one)]
            places = collections.Counter(re.sub(r'[\\/]lib[\\/]clang[\\/].*', '', one) for one in own)
            print('   of the compiler\'s own headers: %d, in %d place(s)' % (len(own), len(places)))
            for place, count in places.most_common(4):
                print('%8d  %s' % (count, place))
            print('   by name: ' + ' '.join(sorted(re.split(r'[\\/]', one)[-1] for one in own))[:1500])
            for header in sorted(lacking):
                where = [one for one in inputs if re.split(r'[\\/]', one)[-1] == header]
                print('   %s among the files sent: %s' % (header, '; '.join(where)[:500] or 'no'))
            programs = [one for one in inputs if one.lower().endswith('.exe')]
            print('   programs among them: ' + '; '.join(programs)[:600])
    elif name in logs:
        kinds, missed, (lacked, errors), end = logs[name]
        if kinds:
            print('== the kinds of lines in %s: %d' % (name, len(kinds)))
            for kind, count in kinds.most_common(15):
                print('%8d  %s' % (count, kind))
        if missed:
            print('== headers the scanner did not find in %s: %d' % (name, len(missed)))
            for (header, source), count in missed.most_common(20):
                path = beside(header, source)
                if build:
                    length = '%d characters' % (len(build) + 1 + len(path))
                else:
                    length = '%d characters after the build directory' % len(path)
                if len(source) > 120:
                    source = '...' + source[-117:]
                print('%8d  %s: %s from %s' % (count, length, header, source))
        if lacked:
            print('== headers a worker\'s compile did not find in %s: %d' % (name, len(lacked)))
            for (header, source), count in lacked.most_common(20):
                print('%8d  %s from %s' % (count, header, source))
        if errors:
            print('== other errors of a compile in %s: %d' % (name, len(errors)))
            for error, count in errors.most_common(10):
                print('%8d  %s' % (count, error))
        print('== the end of ' + name)
        for line in end:
            print(line[:400])
"""


def proxy_record(probe, directory, hide, index=0):
  """Says what a wrapped build's proxy left in its directory (PROXY_RECORD), not the platform.

  reclient writes its logs there (gn_build.py's Reproxy: `reproxy` in the
  build's scratch directory), and its record of each compile has the
  workers' platform: the output goes through `hide` like a command's that
  names it, and the files themselves stay where they are.
  """
  probe.run(
      'wrap_rbe_proxy' + ('_%d' % index if index else ''),
      [sys.executable, '-c', PROXY_RECORD, directory],
      120,
      show=120,
      hide=hide
  )


def compiler_place(probe, directory):
  """Says where the wrapped build's compiler is, and where it says its own headers are.

  `directory` is a proxy's, beside the build's GN root. The compiler there
  is a link into the checkout, as every file of the root is, and clang
  finds its own headers from the path of its executable -- its real path,
  unless it is told not to resolve it (-no-canonical-prefixes, which the
  build gives the gcc-style toolchains only). What the scanner then lists
  for a compile, and where a worker's compiler looks, depend on which it
  is: so the link and its real path are said, two of clang's own headers
  where the root has them and where the checkout has them, and what the
  compiler prints as its directory, started through the root, with the
  option and without.
  """
  root = os.path.join(os.path.dirname(directory), 'root')
  found = sorted(
      glob.glob(os.path.join(root, 'flutter', 'buildtools', '*', 'clang', 'bin', 'clang-cl*'))
  )
  if not found:
    probe.say('no clang-cl under %s' % os.path.join(root, 'flutter', 'buildtools'))
    return
  compiler = found[0]
  real = os.path.realpath(compiler)
  if os.path.islink(compiler):
    kind = 'a symbolic link; its real path is %s' % real
  elif real != compiler:
    kind = 'reached through a link; its real path is %s' % real
  else:
    kind = 'a file of its own'
  probe.say('the compiler in the root, %s, is %s' % (compiler, kind))
  places = (
      ('the root', os.path.dirname(os.path.dirname(compiler))),
      ('the real place', os.path.dirname(os.path.dirname(real))),
  )
  for name in ('intrin0.h', 'stddef.h'):
    for place, base in places:
      there = glob.glob(os.path.join(base, 'lib', 'clang', '*', 'include', name))
      if not there:
        what = 'not there'
      elif os.path.islink(there[0]):
        what = 'a symbolic link'
      else:
        what = 'a file'
      probe.say('   %s in %s: %s' % (name, place, what))
  asked = (
      ['-print-resource-dir'],
      ['/clang:-print-resource-dir'],
      ['-no-canonical-prefixes', '/clang:-print-resource-dir'],
  )
  for index, words in enumerate(asked):
    probe.run('wrap_rbe_compiler_%d' % index, [compiler] + words, 60, cwd=root, show=10)


def wrap_rbe_home(parent):
  """The trial's home, made in `parent` by the first free name of WRAP_RBE_HOMES; None if none."""
  for name in WRAP_RBE_HOMES:
    home = os.path.join(parent, name)
    try:
      os.mkdir(home)
    except OSError:
      continue
    return home
  return None


def wrap_rbe(probe, output_root, windows=IS_WINDOWS, parent=None):
  """A wrapped GN build with its compiles on the instance's Windows workers: the Dart VM's.

  On Linux and on a Mac a wrapped build's compiles go through reclient,
  whose proxy gn_build.py starts around ninja inside the action. A Windows
  host's wrapped builds compile on the machine, six minutes of its cores
  for the Dart VM in every build, which is all that the builder's step
  still costs there. This is that build with the proxy: `bazel_ci.py test
  --rbe` and WRAP_RBE_FLAG over WRAP_RBE_TEST, in a home of its own, so
  that nothing of it reaches the builder's steps -- whose `--rbe` has no
  such flag until this has passed here. The home is made in `parent` (the
  directory of the probe's scratch directory, a bot's temporary one, where
  bazel_ci.py's own home is) under a name as long as that home's
  (WRAP_RBE_HOMES): the wrapped build's paths are then as long as the
  builder's step would have them, which decides what reclient's scanner
  can open. `output_root` is the stage's, for the repositories it fetched.

  What cannot be known off such a machine: whether the proxy starts and
  gets its credentials there (the file bazel_ci.py writes at the output
  user root), whether its pipe serves GN's rewrapper, whether reclient
  takes the inputs through the root's links, whether the exec root that
  holds the Visual Studio package too is one it accepts, and whether its
  scanner finds the headers. So after the command the report has what the
  wrapped build said of itself (its lines begin with `gn_build`), and what
  the proxy left (proxy_record). A proxy that serves nothing leaves the
  build to the machine's cores: slow, and passing. `windows` is whether
  the host is one whose wrapped builds this is new for.
  """
  if not windows:
    probe.say("a wrapped build's proxy is not tried: this host's wrapped builds have one already")
    return
  script = os.path.join(probe.engine_src, 'flutter', 'build', 'bazel', 'bazel_ci.py')
  properties = workers_platform(probe.engine_src)
  if not os.path.isfile(script) or not properties:
    probe.say(
        "a wrapped build's proxy is not tried: no bazel_ci.py, or the checkout names no workers"
    )
    return
  parent = parent or os.path.dirname(probe.scratch)
  home = wrap_rbe_home(parent)
  if not home:
    probe.say("a wrapped build's proxy is not tried: no name is free for its home in %s" % parent)
    return
  probe.homes.append(home)
  probe.say(
      "the trial's home is %s: %d characters, the length of bazel_ci.py's on a bot (%s)" %
      (home, len(home), os.path.join(parent, CI_HOME_NAME))
  )
  hide = hidden(properties)
  command = [
      sys.executable, script, 'test', '--rbe', '--lockfile_mode=off',
      '--repository_cache=' + os.path.join(output_root, 'cache', 'repos', 'v1'), WRAP_RBE_FLAG,
      '--experimental_convenience_symlinks=ignore', '-c', 'dbg', '--keep_going', WRAP_RBE_TEST
  ]
  _, output = probe.run(
      'wrap_rbe',
      command,
      WRAP_RBE_SECS,
      cwd=probe.repo_root,
      env=dict(os.environ, BAZEL_CI_HOME=home),
      show=160,
      hide=hide
  )
  try:
    with open(output, encoding='utf-8', errors='replace') as stream:
      said = [line.strip() for line in stream if line.lstrip().startswith('gn_build')]
  except OSError:
    said = []
  probe.say('what the wrapped build said of itself: %d line(s)' % len(said))
  for line in said[:40]:
    probe.say('   | ' + bounded(line, 600))
  left = sorted(glob.glob(os.path.join(home, CI_OUTPUT_ROOT, '*', 'gn', '*', 'reproxy')))
  if not left:
    probe.say('no proxy left a directory under %s' % os.path.join(home, CI_OUTPUT_ROOT))
  for index, directory in enumerate(left[:2]):
    probe.say('a proxy left %s' % directory)
    proxy_record(probe, directory, hide, index)
  if left:
    compiler_place(probe, left[0])


def bazel(probe, home):
  """Bazel's first steps: the release, a scratch workspace, the repository."""
  environment = dict(os.environ)
  environment['BAZELISK_HOME'] = os.path.join(home, 'bazelisk')
  runtime = with_runtime(probe, environment) if IS_WINDOWS else None
  bazelisk = usable_bazelisk(probe, home, environment, runtime)
  if not bazelisk:
    return
  output_root = os.path.join(home, 'o')
  command = [bazelisk, '--output_user_root=' + output_root, '--max_idle_secs=60']
  action_path = scratch_workspace(probe, home, command, environment, runtime)
  output_path = None
  for name, arguments, limit, show in repository_commands(output_root, action_path):
    verdict, output = probe.run(
        'repository_' + name,
        command + arguments,
        limit,
        cwd=probe.repo_root,
        env=environment,
        show=show
    )
    if name == 'info_output_path' and verdict == 'exit 0':
      output_path = last_line(output)
  # What the compiles and the links of the toolchain's test were given: the
  # commands shown name their response files only.
  if output_path and os.path.isdir(output_path):
    probe.archive('toolchain_params', response_files(output_path)[:400], root=output_path)
  wrap_rbe(probe, output_root)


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
  """shutil.rmtree's handler: Bazel's outputs are read-only, which stops a removal on Windows.

  `function` is what failed on `path`. Not every one takes a path alone
  (os.open): such a one is not tried again here.
  """
  try:
    os.chmod(path, 0o700)
    function(path)
  except (OSError, TypeError):
    pass


def remove_tree(path):
  """Removes a directory with what Bazel left read-only in it.

  In two passes: Windows removes no read-only file, which the handler makes
  writable and removes; any other host removes no file of a read-only
  directory, which the handler leaves writable when the first pass cannot
  remove it, for the second.
  """
  for _ in range(2):
    if os.path.lexists(path):
      shutil.rmtree(path, onerror=writable_then_retry)


def leave(probe, home):
  """Ends the servers the stages left and removes what they wrote.

  The stage's own server, under `home`, and the one bazel_ci.py started in
  the trial's home (wrap_rbe), which nobody has shut down; then the trial's
  home, which is not in the scratch directory, and the scratch directory.
  """
  end_servers(probe, os.path.join(home, 'o'))
  for trial in probe.homes:
    end_servers(probe, os.path.join(trial, CI_OUTPUT_ROOT))
    remove_tree(trial)
  remove_tree(probe.scratch)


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
  leave(probe, home)
  return 0


if __name__ == '__main__':
  try:
    main(sys.argv)
  except BaseException as failure:  # pylint: disable=broad-except
    print('windows_probe.py: %s: %s' % (type(failure).__name__, failure), flush=True)
  sys.exit(0)
