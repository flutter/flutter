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
    Windows toolchain's own test, built and run), with tests at the end as
    a step of CI would run them, through bazel_ci.py, which makes its
    commands by itself: the build's own rules' and scripts', then what has
    not passed on a Windows machine -- the suites that need no Dart VM,
    while there are any -- and the wrapped GN build of the Dart VM with its
    test (where that build fails, what it left, and its ninja once more,
    not stopping at a failure); last, the engine's targets of the builder's
    own step with their compiles on the Windows workers of Flutter's RBE
    instance (`bazel_ci.py test --rbe`), which no step asks for yet.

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
import collections
import glob
import json
import os
import platform
import re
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
# later than this at the latest. The last commands of the Bazel stage build
# the Dart VM, on the machine's own cores -- GN's build of it inside a Bazel
# action, and where that fails its ninja once more -- and then the engine's
# targets with their compiles on remote workers, for a time of their own
# (RBE_SUITE_SECS, RBE_STEP_SECS, RBE_REAL_SECS).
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


# The step a Linux bot runs after its build: the tests of the build's own
# rules and scripts, through bazel_ci.py, the way every Bazel step of CI
# goes (ci.md).
CI_TESTS = '//build_defs:tests'

# The engine's targets with Windows branches that have not passed on a
# Windows machine and need no Dart VM: none now. (What has passed, through
# bazel_ci.py in this script -- the six suites, the font subsetter with its
# archive and its test, Impeller's shader compiler, the tessellator's DLL,
# the text library's suite built as GN's Windows builder has it -- is a step
# of the builder's own since: ci/builders/standalone/windows_unopt.json.)
# The next ones take the Dart VM ...
SUITES = []

# ... GN's build of the Dart VM, wrapped in one Bazel action
# (build_defs/gn's gn_build): the wrap's small test links the VM library
# and dart:io's glue and starts the VM. It passed here, and is a label of
# the builder's step since. The command stays: it fills the disk cache that
# step reads, so the step builds nothing a second time, and what the build
# left is read after it (wrapped_builds).
VM_TEST = '//engine/src/flutter/build/bazel/dart_wrap/tests:dart_vm_smoke_test'

# The package of the wrapped builds of Dart, under bazel-bin: where an
# action leaves its GN root (`<name>.gn`, gn_build.py's scratch directory).
WRAP_PACKAGE = os.path.join('engine', 'src', 'flutter', 'build', 'bazel', 'dart_wrap')

# The root target of the wrapped builds there (dart_wrap/BUILD.gn), and what
# their ninja is asked for (gn_build.py: the root target's directory and
# dart_wrap/BUILD.bazel's ninja_target).
WRAP_ROOT_TARGET = '//flutter/build/bazel/dart_wrap'
WRAP_NINJA_TARGET = 'flutter/build/bazel/dart_wrap:dart_wrap'

# The seconds a wrapped build's ninja gets when it is run once more
# (ninja_goes_on), how much of its output is read, and how many kinds of
# error the report names.
WRAP_NINJA_SECS = 25 * 60
WRAP_NINJA_BYTES = 64 * 1024 * 1024
WRAP_NINJA_KINDS = 30

# The prebuilt Dart SDK that bootstraps the wrapped build (DEPS), whose
# programs are inputs of it under the host's names
# (third_party/dart/BUILD.dart.bazel's build_tree).
BOOTSTRAP_SDK_BIN = os.path.join(
    'flutter', 'third_party', 'dart', 'tools', 'sdks', 'dart-sdk', 'bin'
)

# The directory under bazel_ci.py's home that is its output root.
CI_OUTPUT_ROOT = 'output'

# The builder file this script is a step of. Its first step that has
# bazel_ci.py test ENGINE_TEST is the engine's targets under Bazel
# (engine_step).
BUILDER_FILE = os.path.join('flutter', 'ci', 'builders', 'standalone', 'windows_unopt.json')

# The seconds the commands of rbe_step get: one suite, then the targets of
# the builder's step, then that step's own command. On the bot's own cores
# the step's first run takes a quarter of an hour: a run on the workers
# that is not done in a little more has said what it costs. The last
# command builds the Dart VM besides, on the machine.
RBE_SUITE_SECS = 10 * 60
RBE_STEP_SECS = 18 * 60
RBE_REAL_SECS = 20 * 60


def named_action_path(output):
  """The PATH that a command bazel_ci.py printed names for the actions, or None.

  `output` is the file with what bazel_ci.py said. The option is followed by
  the one for the tools the build runs; Windows' quotes are around each when
  the value has a space.
  """
  try:
    with open(output, encoding='utf-8', errors='replace') as stream:
      match = re.search(r'--action_env=PATH=(.*?)"? "?--host_action_env=PATH=', stream.read())
  except OSError:
    return None
  return match.group(1) if match else None


def path_held_against(probe, output, action_path):
  """Says the PATH a command of bazel_ci.py names for the actions, and whether it is `action_path`.

  `output` is the file with what bazel_ci.py said; `action_path` the PATH
  read from a build of the scratch workspace, with the runtime before it.
  """
  named = named_action_path(output)
  if named is None:
    probe.say('bazel_ci.py named no PATH for the actions')
    return
  probe.say('the PATH bazel_ci.py named for the actions: %s' % bounded(named, 1200))
  if not action_path:
    probe.say('no PATH was read in the scratch workspace to hold it against')
  elif named == action_path:
    probe.say('it is the one read in the scratch workspace, with the runtime before it')
  elif named.lower() == action_path.lower():
    probe.say('it is the one read in the scratch workspace but for the case of its letters')
  else:
    probe.say('it is NOT the one read in the scratch workspace: %s' % bounded(action_path, 1200))


def toolchain_release(probe, output_root):
  """Says the Visual Studio release @win_toolchain hands on, under an output root.

  The repository's package.bzl (build_defs/repositories/win_toolchain.bzl):
  `VS_VERSION`, read from depot_tools' record of the package, which a
  wrapped GN build is given as GYP_MSVS_VERSION (build/bazel/dart_wrap).
  The file is there once a build has loaded that package.
  """
  found = sorted(
      glob.glob(os.path.join(output_root, '*', 'external', '*win_toolchain', 'package.bzl'))
  )
  if not found:
    probe.say('no package.bzl of @win_toolchain under %s' % output_root)
    return
  for path in found[:2]:
    try:
      with open(path, encoding='utf-8', errors='replace') as stream:
        lines = [line.strip() for line in stream if line.startswith('VS_VERSION')]
    except OSError as error:
      lines = ['(not read: %s)' % error]
    probe.say("@win_toolchain's package.bzl says: %s" % bounded('; '.join(lines) or '(nothing)'))


def wrapped_builds(probe, output_root):
  """Says what the wrapped GN builds left under an output root, and what GN says of their arguments.

  gn_build.py lays its GN root beside the action's outputs -- on a Windows
  host at the output base, where the paths are short enough for every
  program (its _scratch_directory) -- and Windows has no sandbox that would
  take it away with the action: args.gn as the action wrote it, GN's
  Windows toolchain's environment file where it got as far (the toolchain's
  variables in it), the end of
  ninja's log, and the arguments GN's files declare there (`gn args --list
  --short`) -- the list that `gn gen --fail-on-unused-args` holds the build
  file's against. Read after the build, passed or failed. Returns the
  directories read: the first two, in the order of their paths.
  """
  beside = os.path.join(
      output_root, '*', 'execroot', '_main', 'bazel-out', '*', 'bin', WRAP_PACKAGE, '*.gn'
  )
  at_the_base = os.path.join(output_root, '*', 'gn', '*')
  found = sorted(
      path for pattern in (beside, at_the_base) for path in glob.glob(pattern)
      if os.path.isdir(path)
  )
  if not found:
    probe.say('no wrapped GN build left its directory under %s' % output_root)
    return []
  if len(found) > 2:
    probe.say('%d wrapped GN builds left a directory: the first two are read' % len(found))
  gn_exe = os.path.join(probe.engine_src, 'flutter', 'third_party', 'gn', 'gn' + EXE)
  for index, scratch in enumerate(found[:2]):
    root = os.path.join(scratch, 'root')
    out = os.path.join(root, 'out', 'bazel')
    probe.say('a wrapped GN build left %s (%d characters)' % (scratch, len(scratch)))
    for name in ('args.gn', 'build.ninja', 'toolchain.ninja', 'environment.x64'):
      path = os.path.join(out, name)
      size = '%d bytes' % os.path.getsize(path) if os.path.isfile(path) else 'not there'
      probe.say('   %s: %s' % (name, size))
    if os.path.isfile(os.path.join(out, 'environment.x64')):
      # What GN's toolchain script kept of the action's environment for the
      # tools it wraps, the linker first.
      environment_file(probe, os.path.join(out, 'environment.x64'))
    probe.say('   args.gn:')
    probe.tail(os.path.join(out, 'args.gn'), 60)
    probe.say("   the end of ninja's log:")
    probe.tail(os.path.join(scratch, 'ninja.log'), 40)
    if os.path.isfile(gn_exe) and os.path.isdir(out):
      probe.run(
          'wrapped_gn_args' + ('_%d' % index if index else ''), [
              gn_exe, 'args', out, '--list', '--short', '--root=' + root,
              '--root-target=' + WRAP_ROOT_TARGET, '--script-executable=' + sys.executable
          ],
          300,
          cwd=root,
          show=200
      )
  return found[:2]


# A line that names an error: clang-cl's and the linker's (`error:`, `fatal
# error:`, Microsoft's `error C1083:` and `error LNK2019:`), ninja's own,
# and the last line of a Python script that raised (`FileNotFoundError:`).
ERROR_LINE = re.compile(r'(?:(?:fatal )?error(?: [A-Z]+[0-9]+)?:|\b[A-Za-z]+Error:).*')

# How ninja begins the line of an edge it has run, where no terminal is.
EDGE_LINE = re.compile(r'\[\d+/\d+\] ')


def failed_edges(text):
  """What failed in ninja's output.

  Returns the failed edges (the outputs ninja names after `FAILED:`), the
  kinds of error as (message, count, the first failed edge that has it),
  the most frequent first, and the first failed edge as ninja printed it.
  An error is counted by its message without the place before it, so that
  one cause is one line however many files meet it.
  """
  edges = []
  counts = collections.Counter()
  where = {}
  first = []
  current = None
  for line in text.splitlines():
    if line.startswith('FAILED: '):
      current = line[len('FAILED: '):].strip()
      edges.append(current)
    elif EDGE_LINE.match(line) or line.startswith('ninja: '):
      current = None
    if current is None:
      continue
    if len(edges) == 1:
      first.append(line)
    match = ERROR_LINE.search(line)
    if match and not line.startswith('FAILED: '):
      counts[match.group(0)] += 1
      where.setdefault(match.group(0), current)
  kinds = [(message, count, where[message]) for message, count in counts.most_common()]
  return edges, kinds, first


def ninja_goes_on(probe, scratch, environment, index=0):
  """Runs a wrapped build's ninja once more where its action left it, not stopping at a failure.

  The action's ninja stops at the first edge that fails, and a round on a
  bot would show one fault of a first build that may have many. Here it
  goes on (`-k 0`) over everything that can still be built, so that one
  round brings every failed edge home: their count, each kind of error with
  its count, the first edge as ninja said it, and the whole output as a
  file. Where GN did not get as far as build.ninja there is nothing to go
  on with. Returns ninja's verdict, or None when it was not run.
  """
  out = os.path.join(scratch, 'root', 'out', 'bazel')
  if not os.path.isfile(os.path.join(out, 'build.ninja')):
    probe.say('   no build.ninja there: GN did not finish, and ninja has nothing to go on with')
    return None
  ninja = find_ninja(probe.engine_src)
  if not ninja:
    probe.say('   no ninja to go on with')
    return None
  name = 'wrapped_ninja' + ('_%d' % index if index else '')
  verdict, output = probe.run(
      name, [ninja, '-C', out, '-k', '0', WRAP_NINJA_TARGET],
      WRAP_NINJA_SECS,
      env=environment,
      show=0,
      big=True
  )
  try:
    with open(output, 'rb') as stream:
      text = stream.read(WRAP_NINJA_BYTES).decode('utf-8', errors='replace')
  except OSError as error:
    probe.say('   (no output: %s)' % bounded(str(error)))
    return verdict
  edges, kinds, first = failed_edges(text)
  probe.say('   %d failed edge(s); %d kind(s) of error' % (len(edges), len(kinds)))
  for message, count, edge in kinds[:WRAP_NINJA_KINDS]:
    probe.say('   %6d x %s (first in: %s)' % (count, bounded(message, 200), bounded(edge, 120)))
  if len(kinds) > WRAP_NINJA_KINDS:
    probe.say('   ... (%d more kinds, in the file)' % (len(kinds) - WRAP_NINJA_KINDS))
  if first:
    probe.say('   the first failed edge, as ninja said it:')
    for line in first[:40]:
      probe.say('   | ' + bounded(line))
  else:
    probe.tail(output, 30)
  probe.archive(name, [output])
  return verdict


def step_disk_cache(environment):
  """The disk cache of the builder's own Bazel steps on a bot, or None off one.

  bazel_ci.py's, where its bazel_home puts it for a step that names no home
  of its own: under `bazel_ci` in the task's temporary directory. The
  stage's commands write what they build there too, so that the builder's
  step after them compiles nothing a second time; a result is keyed by its
  command and its inputs' contents, so the step takes from it what it would
  have built itself.
  """
  if 'LUCI_CONTEXT' not in environment:
    return None
  # As bazel_home reads the task's temporary directory.
  task_tmp = environment.get('TMPDIR') or os.path.dirname(
      os.path.abspath(environment['LUCI_CONTEXT'])
  )
  return os.path.join(task_tmp, 'bazel_ci', 'disk_cache')


def ci_step(probe, home, output_root, action_path):
  """Tests through bazel_ci.py, as a step of CI runs them: the build's own, then the port's.

  bazel_ci.py makes its commands by itself -- bazelisk, the directory of the
  C++ runtime before PATH, the shell, the actions' PATH -- from this
  process's environment as the task gave it: nothing the stage worked out
  is handed to it. Its state goes under `home` (BAZEL_CI_HOME: bazelisk's
  download is the stage's own, the output root is a new one beside the
  stage's), and the options that leave the checkout and the home directory
  as they are go before the labels; the repository cache is the stage's,
  under `output_root`, and on a bot the disk cache is the one of the
  builder's own steps (step_disk_cache). First the tests of the build's
  rules and scripts (CI_TESTS), with a word on the PATH the command names
  for the actions (path_held_against); then the targets that have not
  passed on a Windows machine, built unoptimized: the suites that need no
  Dart VM while there are any (SUITES), and last the wrapped GN build of
  the Dart VM with its test (VM_TEST) -- before it the prebuilt SDK's
  programs as this host names them, after it the Visual Studio release the
  build was given (toolchain_release), what that build left
  (wrapped_builds) and, when it failed, its ninja once more, not stopping
  at a failure (ninja_goes_on).
  """
  script = os.path.join(probe.engine_src, 'flutter', 'build', 'bazel', 'bazel_ci.py')
  if not os.path.isfile(script):
    probe.say('%s is not there: its step is not tried' % script)
    return
  environment = dict(os.environ, BAZEL_CI_HOME=home)
  tests = [
      sys.executable, script, 'test', '--lockfile_mode=off',
      '--repository_cache=' + os.path.join(output_root, 'cache', 'repos', 'v1'),
      '--experimental_convenience_symlinks=ignore'
  ]
  shared = step_disk_cache(os.environ)
  if shared:
    # After bazel_ci.py's own option of that name: Bazel takes the last.
    tests.append('--disk_cache=' + shared)
  _, output = probe.run(
      'ci_step',
      tests + ['--keep_going', CI_TESTS],
      600,
      cwd=probe.repo_root,
      env=environment,
      show=80
  )
  path_held_against(probe, output, action_path)
  if SUITES:
    probe.run(
        'ci_step_suites',
        tests + ['-c', 'dbg', '--keep_going'] + SUITES,
        1800,
        cwd=probe.repo_root,
        env=environment,
        show=80
    )
  # The wrapped build's inputs that have the host's names: the prebuilt
  # SDK's programs.
  listing(probe, os.path.join(probe.engine_src, BOOTSTRAP_SDK_BIN), 2, limit=80)
  verdict, _ = probe.run(
      'ci_step_vm',
      tests + ['-c', 'dbg', '--keep_going', VM_TEST],
      2400,
      cwd=probe.repo_root,
      env=environment,
      show=160
  )
  toolchain_release(probe, os.path.join(home, CI_OUTPUT_ROOT))
  left = wrapped_builds(probe, os.path.join(home, CI_OUTPUT_ROOT))
  if verdict == 'exit 0':
    return
  # The first of them in which something fails says what; a build in which
  # nothing does (another configuration's, which passed) is passed over.
  for index, scratch in enumerate(left):
    probe.say("the wrapped build's ninja once more in %s, not stopping at a failure:" % scratch)
    if ninja_goes_on(probe, scratch, environment, index) not in (None, 'exit 0'):
      break


def engine_step(engine_src):
  """The words after `test` of the builder's Bazel step for the engine's targets; [] if unread.

  The first test of BUILDER_FILE that bazel_ci.py runs with ENGINE_TEST
  among its words: the step's options and its labels, as the file has them.
  """
  try:
    with open(os.path.join(engine_src, BUILDER_FILE), encoding='utf-8') as stream:
      tests = json.load(stream).get('tests')
  except (OSError, ValueError, AttributeError):
    return []
  for test in tests if isinstance(tests, list) else []:
    if not isinstance(test, dict) or not str(test.get('script')).endswith('bazel_ci.py'):
      continue
    words = test.get('parameters')
    if isinstance(words, list) and words[:1] == ['test'] and ENGINE_TEST in words:
      return [word for word in words[1:] if isinstance(word, str)]
  return []


def first_error(probe, output, count=30):
  """Says how many lines of a Bazel command's output name an error, and the first with what follows.

  The end of such an output is the last of many failures and the summary;
  what the first one said -- the action's command, where it ran, what its
  program printed -- stands far above it.
  """
  try:
    with open(output, encoding='utf-8', errors='replace') as stream:
      lines = stream.read().splitlines()
  except OSError as error:
    probe.say('   (no output: %s)' % bounded(str(error)))
    return
  errors = [index for index, line in enumerate(lines) if 'ERROR: ' in line]
  probe.say('   %d line(s) of the output name an error' % len(errors))
  if errors:
    probe.say('   the first of them, with what follows it:')
    for line in lines[errors[0]:errors[0] + count]:
      probe.say('   | ' + bounded(line, 600))


def rbe_step(probe, home, output_root, windows=IS_WINDOWS):
  """The engine's targets with their compiles on the instance's Windows workers: `test --rbe`.

  bazel_ci.py's own command once more (ci_step), with `--rbe`: on a Windows
  host the root .bazelrc's build:rbe_win, under which the C++ compiles run
  on the workers that the checkout's reclient configuration names
  (@rbe_windows) and everything else runs here. No step of a builder asks
  for that yet; these commands say whether one can, and what it costs.

  Two of them measure. They run without a disk cache, so that every compile
  is the instance's -- run on a worker, or found in its cache -- and without
  the local fallback, so that a compile the service fails is a failure in
  this report and not a compile on this machine. First one suite
  (ENGINE_TEST): whether a compile runs on a worker at all, and in a later
  run whether another machine's results are found. Then what the builder's
  own step builds and tests (engine_step) but for the Dart VM's test, whose
  wrapped build compiles on the machine under either config: Bazel's time,
  and its count of the actions by where they ran.

  The third is the step's own command as it would be with `--rbe`: every
  label of the step, the Dart VM's test too, with the config's own fallback
  and, on a bot, the disk cache the builder's steps share (step_disk_cache).
  It is the command that has to pass here before the builder's step may
  take `--rbe`. Under the config the wrapped build of the VM is another
  action than without it, and runs here once more.

  Each command runs if the one before it passed. Of one that does not, the
  first error is said besides its end (first_error). The workers' platform
  is not for a log: its values are taken out of what the commands print
  before any of it is kept (hidden). `windows` is whether the host is one
  whose `--rbe` this is.
  """
  if not windows:
    probe.say('`bazel_ci.py test --rbe` is not tried: it is another config on this host')
    return
  script = os.path.join(probe.engine_src, 'flutter', 'build', 'bazel', 'bazel_ci.py')
  words = engine_step(probe.engine_src)
  labels = [word for word in words if word.startswith('//')]
  if not os.path.isfile(script) or not labels:
    probe.say(
        '`bazel_ci.py test --rbe` is not tried: no bazel_ci.py, or no step of %s to try it with' %
        BUILDER_FILE
    )
    return
  properties = workers_platform(probe.engine_src)
  probe.say(
      "the workers' platform has the properties: %s" %
      ' '.join(item.split('=')[0] for item in properties)
  )
  if not properties:
    probe.say('`bazel_ci.py test --rbe` is not tried: the checkout names no workers')
    return
  asked = [
      sys.executable, script, 'test', '--rbe', '--lockfile_mode=off',
      '--repository_cache=' + os.path.join(output_root, 'cache', 'repos', 'v1')
  ] + [word for word in words if not word.startswith('//')]
  # After bazel_ci.py's own option of that name: Bazel takes the last.
  measured = asked + ['--disk_cache=', '--noremote_local_fallback', '--keep_going']
  shared = step_disk_cache(os.environ)
  as_the_step = asked + (['--disk_cache=' + shared] if shared else []) + ['--keep_going']
  commands = (
      ('rbe_suite', measured + [ENGINE_TEST], RBE_SUITE_SECS, 120),
      ('rbe_step', measured + [label for label in labels if label != VM_TEST], RBE_STEP_SECS, 160),
      ('rbe_real', as_the_step + labels, RBE_REAL_SECS, 160),
  )
  for name, command, limit, show in commands:
    verdict, output = probe.run(
        name,
        command,
        limit,
        cwd=probe.repo_root,
        env=dict(os.environ, BAZEL_CI_HOME=home),
        show=show,
        hide=hidden(properties)
    )
    if verdict == 'exit 0':
      continue
    if verdict != 'not run':
      first_error(probe, output)
      probe.say('%s did not pass that way: what would follow it is not tried' % name)
    return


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
  ci_step(probe, home, output_root, action_path)
  rbe_step(probe, home, output_root)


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
  # The stage's own server, and the one bazel_ci.py started (ci_step), which
  # nobody has shut down.
  for output_root in ('o', CI_OUTPUT_ROOT):
    end_servers(probe, os.path.join(home, output_root))
  remove_tree(probe.scratch)
  return 0


if __name__ == '__main__':
  try:
    main(sys.argv)
  except BaseException as failure:  # pylint: disable=broad-except
    print('windows_probe.py: %s: %s' % (type(failure).__name__, failure), flush=True)
  sys.exit(0)
