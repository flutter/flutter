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
    Windows toolchain's own test, built and run).

What has passed here through bazel_ci.py, the way a step of CI runs its
tests, is the builder's own steps' since and no longer this script's: the
tests of the build's rules and scripts; the engine's first suites and
builds and the wrapped GN build of the Dart VM with its test; these with
`--rbe`, which puts Bazel's own C++ compiles on the Windows workers of
Flutter's RBE instance; and last that wrapped build's compiles on the same
workers, through reclient's proxy inside its action. What the port's next
targets need to know of the machine is asked here again before they become
a step.

Those steps stand after GN's own tests in the builder file, and the recipe
ends a build at the first test step that fails. GN's tests failed on every
attempt in 10 of this builder's 57 builds before 19 December 2026,
whatever the pull request: in such a build the Bazel steps do not run, and
the check says nothing of the port. So a stage here, `steps`, runs each of
them once as the recipe will -- the same script, with the builder file's
own parameters, in this process's environment and working directory, and
so into the same directories. This script stands first and cannot fail:
what the steps do is then in every build's report. The recipe's steps find
the work done, and it is still they that decide the check.

After them the stage tries the port's next targets (TRIAL_LABELS): the
command of the builder's step for the engine's targets, with those labels
for the step's own and --keep_going -- and with the trial's own options
(TRIAL_OPTIONS), where what is on trial is a way of building as well --
and what Bazel says of each label in the report. A label that was built
and passed here on a CI machine moves into the builder's step and off the
list; one that did not stays here, where it turns no check red.

Then the builder's own build as it would be under Bazel, for as long as its
builder file gives it to GN (OWN_BUILD): one more command of the same
script, with the options that run_tests.py's command has for a build
directory tools/gn --bazel wrote -- the build's configuration among them,
which the builder's step does not name -- over the suites the builds' table
has for the build's run_tests.py types and, built and not run, everything:
what `ninja` with no target builds there. What Bazel says of each label is
in the report.

Then that build's install (the stage `install`). The build names no ninja
target, so under Bazel its `ninja` runs the install of everything into the
build directory -- which on this machine is GN's, just built. The stage lays
it into a directory of its own: the build found by the builder file's flags
as tools/gn --bazel finds it, the directory's two files written by that
script's own function, ninja run over it as the recipe runs it. Then what
was laid is counted and its paths are held against GN's directory.

Then the resources of a DLL both builds made (RESOURCE_DLLS): what GN's
toolchain compiled into it with the Windows SDK's resource compiler, beside
what this build's rule did with llvm-rc, resource by resource.

Then what the Windows archives ship, as far as both builds have made it
(ARTIFACT_BINARIES, ARTIFACT_ARCHIVES): of each binary the names it exports,
the DLLs it imports from, the name of its PDB as the binary holds it and
its sections, GN's beside this build's; of each archive its entries, held
against GN's archive or, where GN's build has not written one, against the
names GN's command for it gives them.

Then the converter of the GN files (tools/gn_to_bazel) checks itself on
the machine: its unit tests, and its comparison of every checked-in
generated file with what this host generates. A repository made of GN
files is converted where it is fetched, by the host's Dart over the host's
paths, and the hosts the converter is written on are not this one.

Last, unit tests on trial (TRIAL_TESTS): tests of scripts whose subject is
how a host treats a file, run here by this machine's Python before their
test targets join the rules' tests on a Windows machine.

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
import hashlib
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


def prebuilt_hosts(system):
  """A host's names in the checkout's directories of prebuilt tools.

  The compiler's (buildtools/) and the Dart SDK's (prebuilts/): one name on
  a Windows and on a Linux host, two on a Mac.
  """
  if system.startswith('win'):
    return 'windows-x64', 'windows-x64'
  if system == 'darwin':
    return 'mac-arm64', 'macos-arm64'
  return 'linux-x64', 'linux-x64'


PREBUILT_HOST, DART_HOST = prebuilt_hosts(sys.platform)

# The names of the files the probe leaves in the logs directory begin with
# this.
PREFIX = 'windows_probe_'

# Seconds for all the stages together; the watchdog ends the script that much
# later than this at the latest. The stages before the last take a few
# minutes as they are; the room is for the builder's own steps (the last
# stage: ten minutes when none of their compiles is in a cache) and for the
# commands that try the port's next targets before they become a step of the
# builder (GN's build of the Dart VM inside a Bazel action took seven
# minutes of the machine's own cores here).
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
  """The report, the clock and the processes of one run.

  `prefix` is what the names of its files in the logs directory begin with:
  this script's, or another's that reports the same way (windows_trial.py).
  """

  def __init__(self, engine_src, logs_dir, budget, prefix=PREFIX):
    self.engine_src = engine_src
    self.prefix = prefix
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
        os.path.join(logs_dir, prefix + 'report.txt'), 'w', encoding='utf-8', errors='replace'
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
    path = os.path.join(directory, self.prefix + name + '.txt')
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
    target = os.path.join(self.logs_dir, self.prefix + name + '.zip')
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

  def keep(self, name, text):
    """Writes `text` as the file `name` of the logs directory, with the prefix: a list in full."""
    try:
      with open(os.path.join(self.logs_dir, self.prefix + name), 'w', encoding='utf-8',
                errors='replace', newline='\n') as stream:
        stream.write(text)
    except OSError as error:
      self.say('   (%s is not kept: %s)' % (name, bounded(str(error))))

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
          'files in the logs directory: ' +
          ', '.join(n for n in names if n.startswith(self.prefix))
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
  host = PREBUILT_HOST
  clang = os.path.join(flutter, 'buildtools', host, 'clang', 'bin')
  versions = (
      ('git', ['git', '--version']),
      ('bash', ['bash', '--version']),
      ('bash_uname', ['bash', '-c', 'uname -a; echo "bash is $BASH"; command -v cygpath sed awk']),
      ('ninja', [find_ninja(probe.engine_src) or 'ninja', '--version']),
      ('gn', [os.path.join(flutter, 'third_party', 'gn', 'gn' + EXE), '--version']),
      ('clang_cl', [os.path.join(clang, 'clang-cl' + EXE if IS_WINDOWS else 'clang'), '--version']),
      (
          'dart', [
              os.path.join(flutter, 'prebuilts', DART_HOST, 'dart-sdk', 'bin', 'dart' + EXE),
              '--version'
          ]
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


# The builder file this script is a test step of, from engine/src, and the
# script of that file's Bazel steps as the file names it.
BUILDER_FILE = 'flutter/ci/builders/standalone/windows_unopt.json'
STEP_SCRIPT = 'flutter/build/bazel/bazel_ci.py'

# Seconds for one of the builder's Bazel steps here, and the lines shown of
# what it printed. The first step took ten minutes on a bot with none of the
# wrapped Dart build's compiles in a cache (every one on a Windows worker,
# 18 December 2026). A test step's last lines are its tests' verdicts; the
# wrapped build's own two lines stand some twenty before them.
STEP_LIMIT_SECS = 30 * 60
STEP_LINES = 45

# The labels on trial: targets of GN's Windows builders that the port has
# reached and no step of the builder file names yet. A suite there, and the
# engine as a DLL, links the Dart VM, whose archives only a Windows host's
# wrapped build makes: the hosts the port is written on compile it and
# cannot link it, so a CI machine is the first to build and run it.
#
# On trial now: one suite, the Windows shell's (below). The labels that
# are no tests have all passed and are the builder's step's: the rest of
# what the build that uploads a debug engine ships. artifacts.zip (the
# tester, flutter_tester.exe, beside gen_snapshot, the snapshots,
# impellerc, the shader library and two DLLs); the Impeller SDK's archive
# (impeller_sdk.zip: impeller.dll with its import library, and the static
# library of the same objects, impeller.lib -- one archive of a whole
# closure); the C++ client wrapper's sources
# (flutter-cpp-client-wrapper.zip); and the tester's second program
# (flutter_tester_opengles.exe, over ANGLE), which GN's group of the two
# builds beside the first and no archive holds: a build of the archive
# does not ask for it, so it is a label of its own. Those four passed
# their trial (21 December 2026). The Dart SDK's archive (the prebuilt
# SDK's tree, file by file) failed in it: its 847 entries on one command
# line are more than the 32,767 characters Windows starts a command with.
# The archive rule hands a long list over in a params file since, and the
# next two trials built the archive. Of a label that is no test Bazel says
# whether it was built; the `artifacts` stage then sets the files beside
# GN's own, and an archive GN's build has not written beside the names
# GN's command gives its entries.
#
# The first three of that kind passed their trial (21 December 2026) and
# are the builder's step's: the Windows shell's DLL (flutter_windows.dll:
# the sources that the shell's suite links, as GN's shared library of them)
# in its archive (windows-x64-flutter.zip), which holds the public headers,
# the DLL, what its link leaves beside it -- the import library and the
# PDB, under the names GN's link gives them, where Bazel's link has others
# (build_defs/cc/shared_library.bzl) -- and the host's gen_snapshot; the
# embedder's DLL (flutter_engine.dll) in its archive
# (windows-x64-embedder.zip); and the path operations' DLL (path_ops.dll,
# whose label stands for the target named after the file: Bazel's line of
# the build names that one). Each archive had the names of GN's command in
# its order, and each DLL GN's exports and imported DLLs.
#
# The suite on trial is the Windows shell's (flutter_windows_unittests):
# the shell's sources over the accessibility bridge and over ANGLE linked
# statically, with the suite's Dart fixtures. It passed its second to
# fifth trials (21 December 2026) and stays here for one reason: one of
# its tests fails in some runs of GN's own builder, whatever the change --
# in the suite's sixth trial it failed here too, in both of its runs --
# and whether the suite enters the step with a retry, as it is, or
# without that test is not decided. The accessibility tree's
# own suite (accessibility_unittests) passed the second trial too and is the
# builder's step's. Both had been built and run on a CI machine in their
# first trial (20 December 2026), and each failed for something that GN's
# build directory gives an executable without a word, and the port had not. One
# test of the accessibility suite's reads ICU's data from icudtl.dat beside
# its executable, which was not there; the suite's other tests passed. The
# shell's suite stopped ending tests after 256 of its 948 runs and was cut
# off by Bazel's limit. Before that, four of its tests had failed because
# their engines found no kernel: the shell resolves a relative path of the
# fixtures against the directory of the executable, where GN compiles an
# absolute path in. (A test of the suite that waits for a word from its
# engine waits in a loop without a limit; which tests were running at the
# end, the log of a run that is cut off does not say.) And two of its tests
# expect the executable to be flutter_windows_unittests.exe, where a
# suite's binary is <name>_binary.exe. Each of the two suites has ICU's
# data beside its binary since. The shell's is told its fixtures by an
# absolute path, runs under GN's name, and has a limit of gtest-parallel's
# own inside Bazel's, so that a run that stalls again ends with the names
# of the tests it interrupted (build_defs/testing/testing.bzl; the
# converter's testRuns and icuDataBinaries). The third suite of that trial
# passed and is the builder's step's: the desktop embeddings' common suite,
# which on Windows has the accessibility bridge's tests
# (common_cpp_unittests).
#
# The tree is Chromium's ui/accessibility, trimmed;
# on Windows it is written against ATL, whose headers and library are the
# Visual Studio package's. Eight headers that these sources include are in
# no GN target's lists -- five for the tree's suite and library, three in
# the shell's directory -- and a compile that is given its inputs and no
# more is given them (the converter's manifest). A Linux host compiles the
# suites for Windows; it cannot link them, and it starts nothing it builds
# for Windows.
#
# The suites that link ANGLE -- runtime_unittests, ui_unittests and the
# embedder's two -- passed their third trial (20 December 2026) and are the
# builder's step's; so is the program whose own static object owns a
# directory handle to its end (toolchains/tests:windows_static_handle_test),
# which passed with them. In the suites' second
# trial (20 December 2026) they were built and run on the CI machine for
# the first time, and failed in one way: a case's test ended well -- it
# passed, or in six runs skipped a comparison -- and the program ended
# with an access violation afterwards. The static objects of the
# shader cache own directory handles to a program's end; a handle's release
# looks into fml's table of its directory handles, a static object too; and
# Bazel links a library after the files that use it, so that the table was
# destroyed before the cache -- where GN's link order has it destroyed
# after. fml constructs the table ahead of every ordinary static object
# since (fml/unique_fd.cc), whatever the order of a link; the small program
# is that order's own test. In the suites' first
# trial one action of ANGLE's build had failed on the CI machine, the
# script that writes ANGLE's commit into a header: the repository made of
# ANGLE's tree had the tree's git directory in it, the script found it -- a
# Windows host runs an action in the execution root itself, not in a
# sandbox of the action's inputs -- and asked git, which an action's PATH
# has not. A repository leaves a tree's git directory out since
# (build_defs/repositories/repositories.bzl). A Linux host compiles the
# suites for Windows; it cannot link them, and it starts nothing it builds
# for Windows.
#
# The first trial (19 December 2026) was of ten labels. Two became the
# builder's step's: common_cpp_core_unittests passed, and the engine's
# snapshot library was built. Two suites were built and not started -- the
# paths of their binaries in their runfiles trees are longer than Windows
# starts a program from, and the launcher has taken such a suite to a
# shorter one since. Six were not analysed: they read ANGLE's headers, and
# on a Windows host the converter lowercased the paths that ANGLE's GN
# files are known by. Those eight passed their second trial the same day --
# flow_unittests, the two client wrapper suites, tonic_unittests, the plugin
# registrant's two, gpu_unittests and embedder_proctable_unittests -- and
# are the step's as well. So is the label of the third trial, which passed
# it that day too: the Windows client wrapper's suite, the first of the
# suites that GN's test script runs on a Windows host alone. The fourth was
# gpu_surface_unittests, the first suite of the port that renders with
# SwiftShader, the Vulkan driver, built for Windows from its own GN files:
# linked whole into the suite, and as vk_swiftshader.dll next to its binary,
# where the engine's test utilities open it by name. It passed three trials,
# the last (20 December 2026) with the loader beside it and built by the
# toolchain that was on trial then (TRIAL_OPTIONS), and is the step's; so
# is that toolchain's own test, which passed with it. And so are the two
# small tests of the GPU test backends the suites render with
# (gl_wrap/tests), which passed their trial beside the suites that day:
# ANGLE on SwiftShader through EGL, with the Khronos loader (vulkan-1.dll)
# and the driver found beside the binary, and the driver linked whole into
# a test. The unit tests keep the builder file's labels off this list.
#
# The six tests of the toolchain's link-time optimization (toolchains/tests'
# windows_lto_test) were on trial beside the suite (22 December 2026),
# passed, and are the step's, under the one label of their suite. So are,
# since their own trial later that day, the six tests of a Windows snapshot
# library (toolchains/tests' windows_snapshot_test, a suite of five that
# read command lines, and windows_snapshot_library_test, which builds a
# small DLL the way the VM service's is built, opens it as the engine opens
# that one and reads a word through the name it exports; docs/toolchains.md).
# The Windows shell's suite is alone on the list again.
TRIAL_LABELS = ('//engine/src/flutter/shell/platform/windows:flutter_windows_unittests',)

# The trial's own options, which its command has after the step's: none
# now. One trial had a toolchain here: the compiler under its GNU name,
# which reads a compile's response file as Bazel writes it -- ANGLE's
# Direct3D backend hands every target that links it a define with spaces in
# it, and clang-cl under its own name takes such an argument apart
# (toolchains/windows_toolchain.bzl). A CI machine built with it in that
# trial, and it is the Windows toolchain since.
TRIAL_OPTIONS = ()

# Where the engine's packages are, as the first words of a label.
ENGINE_LABELS = '//engine/'


def builder_steps(engine_src, builder_file=BUILDER_FILE):
  """The builder file's Bazel steps: the name and the parameters of each, in the file's order.

  They are the tests whose script is bazel_ci.py (STEP_SCRIPT). A standalone
  builder file is one build; any other has its builds in a list.
  """
  with open(os.path.join(engine_src, *builder_file.split('/')), encoding='utf-8') as stream:
    config = json.load(stream)
  builds = config.get('builds') if isinstance(config.get('builds'), list) else [config]
  found = []
  for build in builds:
    for test in build.get('tests') or []:
      if test.get('script') == STEP_SCRIPT:
        found.append(
            (str(test.get('name') or ''), [str(word) for word in test.get('parameters') or []])
        )
  return found


def steps_output_root(engine_src):
  """The output root of the builder's Bazel steps, as bazel_ci.py names it; None if it cannot.

  bazel_ci.py is the script beside this one. It is asked here and not when
  this script starts: a probe ends with status 0 whatever becomes of it.
  """
  try:
    import bazel_ci  # pylint: disable=import-outside-toplevel
    options = bazel_ci.startup_options(engine_src)
  except Exception:  # pylint: disable=broad-except
    return None
  for option in options:
    if option.startswith('--output_user_root='):
      return option.partition('=')[2]
  return None


def trial_parameters(found, labels, extra=()):
  """The trial's parameters, from the builder's steps (builder_steps); None when there is no trial.

  They are those of the first step that names a target of the engine, with
  `labels` for the step's own and, before them, the trial's own options
  (`extra`: TRIAL_OPTIONS) and two more: --keep_going, as each label's
  verdict is wanted whatever becomes of the others, and --show_result for
  as many targets as there are labels, so that Bazel says of a label that
  is no test whether it was built. There is no trial without labels, or
  without such a step to take the command from.
  """
  if not labels:
    return None
  for _, parameters in found:
    if any(word.startswith(ENGINE_LABELS) for word in parameters):
      options = [word for word in parameters if not word.startswith('//')]
      more = ['--keep_going', '--show_result=%d' % len(labels)]
      return options + list(extra) + more + list(labels)
  return None


# The mark of a target's configuration, as Bazel writes it after a label in
# the chain of dependencies that makes a target incompatible.
CONFIGURATION_MARK = re.compile(r'\([0-9a-f]+\)$')


def trial_verdicts(path, labels):
  """What Bazel's output at `path` says of each label: (label, words) pairs.

  A test's line of the summary is its label and its verdict (`PASSED in
  1.4s`, `FAILED TO BUILD`, `NO STATUS`); the last such line of a label
  counts. A label that is no test has none: of it Bazel says whether it was
  built (`Target <label> up-to-date`, `Target <label> failed to build`). A
  label whose analysis failed has neither: Bazel warns that it will not be
  built (--keep_going), and that is its verdict. A label that the platform
  built for cannot have -- a Windows suite, where the stage runs on another
  host -- gets all three: the warning, `Target <label> is incompatible and
  cannot be built`, the chain of dependencies that makes it so (each line a
  label and the mark of its configuration, `(5b86ce)`: no line of the
  summary) and `failed to build`; that it is incompatible is its verdict.
  A label that no such line names was not reached, or the command ended
  before its results.
  """
  tests = {}
  builds = {}
  unread = {}
  incompatible = {}
  warning = "errors encountered while analyzing target '"
  try:
    with open(path, encoding='utf-8', errors='replace') as stream:
      for line in stream.read().splitlines():
        words = line.split(None, 2)
        if len(words) >= 2 and words[0] in labels and not CONFIGURATION_MARK.match(words[1]):
          tests[words[0]] = line.split(None, 1)[1].strip()
        elif len(words) == 3 and words[0] == 'Target' and words[1] in labels:
          said = words[2].strip().rstrip(':')
          if said.startswith('is incompatible'):
            incompatible[words[1]] = 'not built: incompatible with the platform built for'
          else:
            builds[words[1]] = said
        elif warning in line:
          label = line.partition(warning)[2].partition("'")[0]
          if label in labels:
            unread[label] = 'not analysed: errors in its analysis'
  except OSError:
    pass
  none = 'no line of the output names it'
  verdicts = []
  for label in labels:
    said = tests.get(label) or incompatible.get(label) or builds.get(label) or unread.get(label)
    verdicts.append((label, said or none))
  return verdicts


# What the launcher of a suite on Windows says of itself begins with this
# (testing/gtest_parallel_run.py): that it ran the suite from a short link
# to its runfiles, and the path that was too long where they are.
LAUNCHER_SAYS = 'gtest_parallel_run.py: '


def launcher_notes(output_root, labels):
  """What the suites' launcher said in the logs of `labels`' tests: (label, configuration, line).

  A test's log is <output root>/<output base>/execroot/_main/bazel-out/
  <configuration>/testlogs/<package>/<name>/test.log, whether the test
  passed -- then Bazel shows none of it -- or failed. The launcher speaks
  before the suite does: the log's first lines are looked through.
  """
  found = []
  for label in labels:
    package, _, name = label.lstrip('/').partition(':')
    below = package.split('/') + [name, 'test.log']
    logs = os.path.join(output_root, '*', 'execroot', '_main', 'bazel-out', '*', 'testlogs', *below)
    for path in sorted(glob.glob(logs)):
      configuration = path.split(os.sep)[-len(below) - 2]
      try:
        with open(path, encoding='utf-8', errors='replace') as stream:
          lines = stream.read(20000).splitlines()
      except OSError:
        continue
      found += [(label, configuration, line) for line in lines if line.startswith(LAUNCHER_SAYS)]
  return found


# How a test's log counts the tests that ran. gtest-parallel, which the
# engine's suites run under (testing/gtest_parallel_run.py), numbers each
# test as it ends -- `[12/92] Suite.Test (5 ms)` -- so the last such line of
# a run that came to its end has the count twice. A program whose main is
# Google Test's own says `[==========] 14 tests from 3 test suites ran.`
PARALLEL_PROGRESS = re.compile(r'^\[(\d+)/(\d+)\] ')
GTEST_RAN = re.compile(r'^\[=+\] (\d+) tests? from \d+ test (?:suite|case)s? ran\.')

# What is said of a log that counts nothing.
NO_COUNT = 'no count in its log'


def count_in_log(text):
  """What a test's log says of how many tests ran, in words.

  The launcher's count where the log has one: under it every test that
  fails prints Google Test's count of itself, one test. Google Test's
  otherwise, the last of them. Neither: NO_COUNT.
  """
  ended = None
  ran = None
  for line in text.splitlines():
    progress = PARALLEL_PROGRESS.match(line)
    if progress:
      ended = (int(progress.group(1)), int(progress.group(2)))
      continue
    total = GTEST_RAN.match(line)
    if total:
      ran = int(total.group(1))
  if ended:
    return '%d of %d tests ended (gtest-parallel)' % ended
  if ran is not None:
    return '%d test(s) ran (Google Test)' % ran
  return NO_COUNT


def suite_counts(output_root, labels):
  """How many tests the logs of `labels`' tests say ran: (label, configuration, words).

  A log is where launcher_notes finds it, there for a test that passed as
  for one that failed -- and Bazel shows a failed test's alone, so that a
  suite that passed after running nothing would not be told from one that
  ran everything. Each log is read whole (count_in_log). A program that is
  its own test counts nothing, and is said to: what a suite should have run
  -- GN's build of it, on the same machine, runs as many -- is for the
  reader of the report to hold against these lines.
  """
  found = []
  for label in labels:
    package, _, name = label.lstrip('/').partition(':')
    below = package.split('/') + [name, 'test.log']
    logs = os.path.join(output_root, '*', 'execroot', '_main', 'bazel-out', '*', 'testlogs', *below)
    for path in sorted(glob.glob(logs)):
      configuration = path.split(os.sep)[-len(below) - 2]
      try:
        with open(path, encoding='utf-8', errors='replace') as stream:
          text = stream.read()
      except OSError:
        continue
      found.append((label, configuration, count_in_log(text)))
  return found


# The builder's own build, by its name in the builder file and in the
# builds' table, and the run_tests.py types of its test step. While the
# file gives the build to GN, the stage runs what the recipe's two steps
# would run for it under Bazel: `ninja` with no target builds everything
# (EVERYTHING: the local engine, whose contents such a build's install lays
# out), and run_tests.py runs the suites the table has for the types --
# both under the build's configuration. The builder's Bazel step names its
# labels itself and no configuration; the suites are the same programs.
OWN_BUILD = 'ci\\host_debug_unopt'
OWN_BUILD_TYPES = ('engine', 'font-subset')
EVERYTHING = '//engine/src/flutter:local_engine'

# Seconds for it. With nothing of the configuration in the workers' cache it
# is four and a half thousand compiles there, and three hundred links and
# the suites' runs here; one that is cut off leaves what the workers
# finished in their cache. The stages after this one keep their time: the
# probe has 45 minutes, and the stages it has besides took about twelve
# together in a presubmit.
OWN_BUILD_LIMIT_SECS = 20 * 60


def own_build_parameters(engine_src):
  """bazel_ci.py's parameters for the builder's own build under Bazel, and their labels.

  The options are those of run_tests.py's command for a build directory
  tools/gn --bazel wrote (bazel_ci.run_tests on a Windows bot): the build's
  configuration; link-time optimization off where the recipe's --no-lto
  after the build's flags would turn it off (a presubmit, and flags without
  the word); the tests' strategy, a Windows host's; no convenience links.
  Two more are the trial's, as for the labels on trial: --keep_going and
  --show_result. The labels are the suites of the build's run_tests.py
  types (OWN_BUILD_TYPES) and, last, everything (EVERYTHING), which
  `bazel test` builds and does not run.

  Without a trial the parameters are None and the second value says why:
  the table is not read or has not the one build, the build has no
  configuration or lacks a type's suites, or its flags are a Bazel build's
  already -- the builder then runs all this itself.
  """
  try:
    import bazel_ci  # pylint: disable=import-outside-toplevel
    builds = [
        build for build in bazel_ci.load_builds(engine_src, 'windows')
        if build.get('name') == OWN_BUILD
    ]
    if len(builds) != 1:
      return None, 'the table has %d builds named %s' % (len(builds), OWN_BUILD)
    build = builds[0]
    flags = build.get('gn') or []
    if '--bazel' in flags:
      return None, '%s is a Bazel build already' % OWN_BUILD
    if not build.get('config'):
      return None, '%s has no configuration' % OWN_BUILD
    missing = (build.get('tests') or {}).get('missing')
    if missing:
      # run_tests.py would run less than GN's builder runs.
      return None, 'not run, no Bazel test yet: ' + bounded(', '.join(missing))
    suites = bazel_ci.test_suites(build, list(OWN_BUILD_TYPES))
    options = []
    if bazel_ci.luci_realm() == bazel_ci.TRY_REALM and bazel_ci.NO_LTO_FLAG not in flags:
      options.append(bazel_ci.LTO_OFF_OPTION)
    labels = suites + [EVERYTHING]
    parameters = ['test', '--rbe', '--config=' + build['config']] + options
    parameters += bazel_ci.test_options() + [bazel_ci.NO_LINKS_OPTION]
    parameters += ['--keep_going', '--show_result=%d' % len(labels)] + labels
    return parameters, labels
  except Exception as error:  # pylint: disable=broad-except
    return None, bounded('%s: %s' % (type(error).__name__, error))


def steps(probe):
  """The builder's own Bazel steps, each run once as the recipe runs it after GN's tests.

  The script the builder file names, with the file's parameters for the
  step, under this Python, in this process's environment and working
  directory: bazel_ci.py then names the directories it names for the
  recipe, and the recipe's steps find there what these built and tested.
  The parameters are handed on as they are: these steps have no word of the
  kind the recipe fills in (${FLUTTER_LOGS_DIR}), and the unit tests hold
  the builder file to that. A step that fails does not keep the next one
  from running, as it would in the recipe: here the report is the point.
  Should a step ever print the workers' platform, it is hidden. bazel_ci.py
  shuts its server down after a command on a Windows bot; a step that was
  ended at its limit could not, and the servers under its output root are
  ended for it.

  Then the trial, when there are labels on trial (TRIAL_LABELS,
  trial_parameters): one more command of the same script, with the trial's
  own options (TRIAL_OPTIONS), and Bazel's verdict of each label as a line
  of the report. Then the builder's own build under Bazel
  (own_build_parameters), the same way. Last, what the suites'
  launcher said in the logs of the steps' and the trial's tests
  (launcher_notes): which suites it ran from a short link, and why; and how
  many tests each of those logs says ran (suite_counts).
  """
  try:
    found = builder_steps(probe.engine_src)
  except (OSError, ValueError, AttributeError, TypeError) as error:
    probe.say('the builder file is not read: %s' % bounded(str(error)))
    return
  if not found:
    probe.say('%s has no test that runs %s' % (BUILDER_FILE, STEP_SCRIPT))
    return
  script = os.path.join(probe.engine_src, *STEP_SCRIPT.split('/'))
  hide = hidden(workers_platform(probe.engine_src))
  ended = False
  for index, (name, parameters) in enumerate(found, 1):
    probe.say('step %d of %d: %s' % (index, len(found), name))
    verdict, _ = probe.run(
        'step_%d' % index, [sys.executable, script] + parameters,
        STEP_LIMIT_SECS,
        show=STEP_LINES,
        hide=hide
    )
    ended = ended or not verdict.startswith('exit ')
  trial = trial_parameters(found, TRIAL_LABELS, TRIAL_OPTIONS)
  if trial:
    probe.say('trial of %d label(s) no step of the builder names' % len(TRIAL_LABELS))
    for option in TRIAL_OPTIONS:
      probe.say('trial: with %s' % option)
    verdict, output = probe.run(
        'trial', [sys.executable, script] + trial, STEP_LIMIT_SECS, show=STEP_LINES, hide=hide
    )
    ended = ended or not verdict.startswith('exit ')
    for label, words in trial_verdicts(output, TRIAL_LABELS):
      probe.say('trial: %s: %s' % (label, bounded(words)))
  own, labels = own_build_parameters(probe.engine_src)
  if own is None:
    probe.say('own build: not tried: %s' % labels)
  else:
    probe.say(
        'own build: %s under Bazel, as its builder would run it: %d label(s)' %
        (OWN_BUILD, len(labels))
    )
    probe.say('own build: with %s' % ' '.join(word for word in own if word.startswith('--')))
    verdict, output = probe.run(
        'own_build', [sys.executable, script] + own,
        OWN_BUILD_LIMIT_SECS,
        show=STEP_LINES,
        hide=hide
    )
    ended = ended or not verdict.startswith('exit ')
    for label, words in trial_verdicts(output, labels):
      probe.say('own build: %s: %s' % (label, bounded(words)))
  output_root = steps_output_root(probe.engine_src)
  if output_root:
    named = [word for _, parameters in found for word in parameters if word.startswith('//')]
    for label, configuration, line in launcher_notes(output_root, named + list(TRIAL_LABELS)):
      probe.say('launcher: %s (%s): %s' % (label, configuration, bounded(line, 700)))
    for label, configuration, words in suite_counts(output_root, named + list(TRIAL_LABELS)):
      probe.say('ran: %s (%s): %s' % (label, configuration, words))
    if ended:
      end_servers(probe, output_root)


# The install of the builder's own build, for as long as the builder file
# gives the build to GN (OWN_BUILD). The build names no ninja target, so its
# install is the install of everything (build_defs/dist/everything.bzl), and
# under Bazel the builder's `ninja` would run it into out/<the build's
# directory> -- which on this machine is GN's, built by the task's own build
# step. So the stage lays it into a directory of the probe's
# (OWN_INSTALL_ROOT, in the place of engine/src): the build as tools/gn
# --bazel would find it, by the builder file's flags (bazel_ci.match_build);
# the directory's two files as that script writes them
# (bazel_ci.write_build_directory); and ninja over the directory, which runs
# the one edge, `bazel_ci.py install`. tools/gn itself is not run: what it
# does for a build besides is read its arguments, as it does for every
# Windows build that is Bazel's already. Then the stage counts what the
# install laid and holds the paths against GN's directory: the contents are
# GN's default target as it was read for a Windows host, and no Windows
# machine had laid them.
OWN_INSTALL_ROOT = 'own'

# Seconds for ninja's one edge: Bazel's start and analysis, whatever of
# everything the stage before did not leave built, and the copies.
OWN_INSTALL_LIMIT_SECS = 10 * 60

# The files of such a directory that are tools/gn --bazel's and ninja's own,
# not the install's (bazel_ci.NINJA_FILE, BAZEL_JSON and STAMP; ninja's two
# logs).
OWN_INSTALL_OWN_FILES = (
    'build.ninja', 'bazel.json', 'bazel_install.stamp', '.ninja_log', '.ninja_deps'
)

# How many of the paths that GN's directory lacks the report names; the
# logs directory gets all of them as a file.
OWN_INSTALL_SHOWN = 20

# The longest path Windows opens for a program that has not been told of
# longer ones: MAX_PATH, 260, less the character that ends a path.
OWN_INSTALL_LONGEST_PATH = 259


def own_install_build(engine_src):
  """The builder's own build as tools/gn --bazel would find it, and the flags it is found by.

  The table's build of the name (OWN_BUILD), matched by its own flags as
  the recipe would hand them to tools/gn -- in a presubmit with --no-lto
  after flags that lack it -- so that it comes with the options the match
  adds and is refused where tools/gn would refuse it
  (bazel_ci.match_build): without a configuration, or without an install.
  Without a trial the build is None and the second value says why: the
  table is not read or has not the one build, the match refuses it, or its
  flags are a Bazel build's already -- the builder then lays the install
  itself.
  """
  try:
    import bazel_ci  # pylint: disable=import-outside-toplevel
    builds = bazel_ci.load_builds(engine_src, 'windows')
    named = [build for build in builds if build.get('name') == OWN_BUILD]
    if len(named) != 1:
      return None, 'the table has %d builds named %s' % (len(named), OWN_BUILD)
    flags = [str(flag) for flag in named[0].get('gn') or []]
    if '--bazel' in flags:
      return None, '%s is a Bazel build already' % OWN_BUILD
    if bazel_ci.luci_realm() == bazel_ci.TRY_REALM and bazel_ci.NO_LTO_FLAG not in flags:
      flags.append(bazel_ci.NO_LTO_FLAG)
    return bazel_ci.match_build(builds, flags), flags
  except Exception as error:  # pylint: disable=broad-except
    return None, bounded('%s: %s' % (type(error).__name__, error))


def own_install_command(ninja, directory):
  """ninja over a build directory with no target, as the recipe runs it for such a build."""
  return [ninja, '-C', directory]


def installed_count(path):
  """The count in an install's last word of itself, `<n> files into <directory>`, or None.

  `path` is the file with the output of the command that ran the install.
  """
  try:
    with open(path, encoding='utf-8', errors='replace') as stream:
      counts = re.findall(r'^(\d+) files into ', stream.read(), re.M)
  except OSError:
    return None
  return int(counts[-1]) if counts else None


def tree_files(directory):
  """What is under a directory: its files' sizes by their paths below it, and the links' paths.

  The paths have forward slashes. A link -- a symbolic one, or a reparse
  point, as a junction is -- is named and not followed.
  """
  files = {}
  links = []
  pending = ['']
  while pending:
    below = pending.pop()
    try:
      names = sorted(os.listdir(os.path.join(directory, *below.split('/'))))
    except OSError:
      continue
    for name in names:
      path = below + '/' + name if below else name
      full = os.path.join(directory, *path.split('/'))
      if link_kind(full):
        links.append(path)
      elif os.path.isdir(full):
        pending.append(path)
      else:
        try:
          files[path] = os.path.getsize(full)
        except OSError:
          files[path] = -1
  return files, sorted(links)


def held_against_directory(laid, directory):
  """What of `laid` a directory has: the paths it has too, those of the same size, the rest.

  `laid` is sizes by path. Three sorted lists: the paths the directory has,
  those of them whose file there has the same size, and the paths it lacks.
  """
  there, same, lacking = [], [], []
  for path in sorted(laid):
    full = os.path.join(directory, *path.split('/'))
    if not os.path.lexists(full):
      lacking.append(path)
      continue
    there.append(path)
    try:
      if os.path.getsize(full) == laid[path]:
        same.append(path)
    except OSError:
      pass
  return there, same, lacking


def own_install_report(probe, laid, links, build_directory, variant):
  """Says what the install laid, and holds its paths against GN's directory out/<variant>."""
  megabytes = sum(size for size in laid.values() if size > 0) / (1024.0 * 1024.0)
  probe.say(
      'own install: %d file(s) laid, %.1f MB in all; %d link(s)' %
      (len(laid), megabytes, len(links))
  )
  for path in links[:OWN_INSTALL_SHOWN]:
    probe.say('   a link: %s' % bounded(path))
  probe.keep(
      'own_install_laid.txt', ''.join('%12d %s\n' % (laid[path], path) for path in sorted(laid))
  )
  if laid:
    longest = max(sorted(laid), key=len)
    # In the builder's own directory the path stands after engine/src's.
    whole = len(os.path.join(probe.engine_src, 'out', *build_directory.split('/'))
               ) + 1 + len(longest)
    probe.say(
        'own install: the longest path below the directory has %d characters, %d in the '
        "builder's own out/%s%s" % (
            len(longest), whole, build_directory,
            ': MORE THAN %d' % OWN_INSTALL_LONGEST_PATH if whole > OWN_INSTALL_LONGEST_PATH else ''
        )
    )
    probe.say('   the longest: %s' % bounded(longest))
  of_gn = os.path.join(probe.engine_src, 'out', *variant.split('/'))
  if not os.path.isdir(of_gn):
    probe.say("own install: GN's out/%s is not there: the paths are held against nothing" % variant)
    return
  there, same, lacking = held_against_directory(laid, of_gn)
  probe.say(
      "own install: %d of the %d path(s) are in GN's out/%s too, %d of them with GN's size; "
      '%d are not there' % (len(there), len(laid), variant, len(same), len(lacking))
  )
  for path in lacking[:OWN_INSTALL_SHOWN]:
    probe.say("   not in GN's: %s" % bounded(path))
  if len(lacking) > OWN_INSTALL_SHOWN:
    probe.say('   ... and %d more' % (len(lacking) - OWN_INSTALL_SHOWN))
  if lacking:
    probe.keep('own_install_not_in_gn.txt', ''.join(path + '\n' for path in lacking))


def own_install(probe, variant):
  """The install of the builder's own build, laid into a directory of the probe's.

  `variant` is GN's build directory under out/, which the paths are held
  against and which stays as it is. The directory the install is laid
  into is the build's own name under a root of the probe's, and is removed
  again. A build that was ended at its limit could not shut its server
  down, which is done for it (bazel_ci.end_server, a Windows bot's).
  """
  build, flags = own_install_build(probe.engine_src)
  if build is None:
    probe.say('own install: not tried: %s' % flags)
    return
  import bazel_ci  # pylint: disable=import-outside-toplevel
  ninja = find_ninja(probe.engine_src)
  if not ninja:
    probe.say('own install: not tried: no ninja in the checkout or on PATH')
    return
  build_directory = build.get('build_directory') or variant
  root = os.path.join(probe.scratch, OWN_INSTALL_ROOT)
  directory = os.path.join(root, 'out', *build_directory.split('/'))
  probe.say(
      "own install: %s, the install of %s, into a directory of the probe's" %
      (build['install'], OWN_BUILD)
  )
  probe.say('own install: found as tools/gn --bazel finds it, by the flags %s' % ' '.join(flags))
  if build.get('options'):
    probe.say('own install: with %s' % ' '.join(build['options']))
  try:
    written = bazel_ci.write_build_directory(
        probe.engine_src, build, directory, bazel_ci.find_bazelisk(probe.engine_src),
        bazel_ci.rbe_flag(flags)
    )
    probe.say(
        'own install: the directory has %s' % ', '.join(os.path.basename(path) for path in written)
    )
    try:
      verdict, output = probe.run(
          'own_install',
          own_install_command(ninja, directory),
          OWN_INSTALL_LIMIT_SECS,
          cwd=probe.engine_src,
          show=STEP_LINES,
          hide=hidden(workers_platform(probe.engine_src))
      )
    finally:
      description = bazel_ci.read_build_directory(directory)
      if description is not None:
        bazel_ci.end_server(description)
    probe.say('own install: %s%s' % (verdict, status_note(verdict)))
    count = installed_count(output)
    if count is not None:
      probe.say("own install: the install's own count: %d file(s)" % count)
    files, links = tree_files(directory)
    laid = {path: size for path, size in files.items() if path not in OWN_INSTALL_OWN_FILES}
    own_install_report(probe, laid, links, build_directory, variant)
  finally:
    remove_tree(root)
    probe.say(
        'own install: the directory %s' %
        ('is still there' if os.path.lexists(root) else 'is removed again')
    )


# The DLLs whose resources are read, as GN's build has them and as the
# builder's Bazel steps left them: the file's name in GN's build directory,
# and its place under a configuration's `bin` in Bazel's output. GN's
# toolchain compiles a target's resource scripts with the Windows SDK's
# resource compiler; the Bazel build compiles them with llvm-rc, after
# clang-cl's preprocessor (build_defs/cc/windows_resource.bzl). What each
# leaves in the DLL is set side by side here. SwiftShader's Vulkan driver
# has a resource script of its tree; the Khronos loader has one that an
# action of its build writes. The Vulkan surface's suite runs with both,
# from beside its binary.
RESOURCE_DLLS = (
    ('vk_swiftshader.dll', 'engine/src/flutter/shell/gpu/vk_swiftshader.dll'),
    ('vulkan-1.dll', 'engine/src/flutter/shell/gpu/vulkan-1.dll'),
)

# Seconds for llvm-readobj to list a file's resources.
RESOURCES_LIMIT_SECS = 120

# What llvm-readobj's listing nests a resource in, outermost first.
RESOURCE_PARTS = ('Type', 'Name', 'Language')


def built_copies(engine_src, variant, output_root, files):
  """The copies of each file of `files` that the two builds made: (file, whose, path), GN's first.

  `files` are pairs: a file's path under GN's build directory, and its
  place under a configuration's `bin` in Bazel's output. GN's copy is the
  file in its build directory (`whose` is 'gn'), there or not. Bazel's are
  the files at the place under each configuration's `bin` in every output
  base under `output_root` (`whose` is the configuration's name): none when
  the root is not known, or when nothing built the file.
  """
  found = []
  out = ('out/' + variant.replace('\\', '/')).split('/')
  for file, place in files:
    found.append((file, 'gn', os.path.join(engine_src, *out, *file.split('/'))))
    if not output_root:
      continue
    below = place.split('/')
    built = os.path.join(output_root, '*', 'execroot', '_main', 'bazel-out', '*', 'bin', *below)
    for path in sorted(glob.glob(built)):
      found.append((file, path.split(os.sep)[-len(below) - 2], path))
  return found


def resource_files(engine_src, variant, output_root):
  """The copies of each DLL of RESOURCE_DLLS to read (built_copies)."""
  return built_copies(engine_src, variant, output_root, RESOURCE_DLLS)


def resource_entries(text):
  """The resources in llvm-readobj's listing of a file (`--coff-resources`).

  Each as (type, name, language, bytes). The listing nests a resource's
  languages in its names and those in its types (`Type: VERSIONINFO (ID 16) [`,
  `Name: (ID 1) [`, `Language: (ID 1033) [`), and prints a resource's bytes
  between `Data (` and `)`: lines of hexadecimal words, each after its
  offset and before the same bytes as text. Anything else -- what the tool
  says of a file it cannot read -- has none.
  """
  entries = []
  where = {}
  data = None
  for line in text.splitlines():
    words = line.strip()
    key, _, value = words.partition(':')
    if data is not None:
      if words == ')':
        kind, name, language = (where.get(part, '') for part in RESOURCE_PARTS)
        entries.append((kind, name, language, bytes(data)))
        data = None
        continue
      try:
        data += bytes.fromhex(''.join(value.partition('|')[0].split()))
      except ValueError:
        pass
    elif words == 'Data (':
      data = bytearray()
    elif key in RESOURCE_PARTS and value.endswith(' ['):
      where[key] = value[:-1].strip()
  return entries


def resource_texts(data):
  """The texts in a resource's bytes: its runs of four or more printable characters, as UTF-16."""
  return re.findall('[ -~]{4,}', bytes(data).decode('utf-16-le', errors='replace'))


def resource_differences(of_gn, of_bazel):
  """How the resources Bazel built differ from GN's (resource_entries): lines; none when the same.

  A resource is known by its type, its name and its language. Of one that
  both have with other bytes, the line has the two sizes and the texts only
  one of them has (a description that says `64-bit` here and `32-bit` there).
  """
  ours = {entry[:3]: entry[3] for entry in of_gn}
  theirs = {entry[:3]: entry[3] for entry in of_bazel}
  lines = []
  for key in sorted(set(ours) | set(theirs)):
    label = ' / '.join(key)
    if key not in theirs:
      lines.append("%s: GN's alone" % label)
    elif key not in ours:
      lines.append("%s: Bazel's alone" % label)
    elif ours[key] != theirs[key]:
      first, second = resource_texts(ours[key]), resource_texts(theirs[key])
      lines.append(
          "%s: %d bytes in GN's, %d in Bazel's; texts of GN's alone: %s; of Bazel's alone: %s" % (
              label, len(ours[key]), len(theirs[key]),
              bounded(' | '.join(text for text in first if text not in second) or 'none', 400),
              bounded(' | '.join(text for text in second if text not in first) or 'none', 400)
          )
      )
  return lines


def dll_resources(probe, variant):
  """What each DLL of RESOURCE_DLLS has of resources, as GN built it and as Bazel's steps did.

  llvm-readobj of the checkout's clang package lists a file's resources.
  The listing is kept in the logs directory; of each resource the report
  has the size, a digest of the bytes and the texts in them. Then a line
  for each copy Bazel built: the same as GN's, or how it differs. Nothing is
  built here: where the steps did not build the DLL, or GN's build is not
  there, the stage says so.
  """
  readobj = os.path.join(
      probe.engine_src, 'flutter', 'buildtools', PREBUILT_HOST, 'clang', 'bin', 'llvm-readobj' + EXE
  )
  read = {}
  root = steps_output_root(probe.engine_src)
  for dll, whose, path in resource_files(probe.engine_src, variant, root):
    name = '%s (%s)' % (dll, whose)
    if not os.path.isfile(path):
      probe.say('resources: %s: %s is not there' % (name, path))
      continue
    listing_name = 'resources_' + re.sub('[^A-Za-z0-9_.-]', '_', '%s_%s' % (dll, whose))
    verdict, output = probe.run(
        listing_name, [readobj, '--coff-resources', path], RESOURCES_LIMIT_SECS, show=0
    )
    try:
      with open(output, encoding='utf-8', errors='replace') as stream:
        entries = resource_entries(stream.read())
    except OSError:
      entries = []
    probe.say(
        'resources: %s: %d resource(s); the file has %d bytes' %
        (name, len(entries), os.path.getsize(path))
    )
    for kind, label, language, data in entries:
      probe.say(
          'resources: %s: %s / %s / %s: %d bytes, sha256 %s: %s' % (
              name, kind, label, language, len(data), hashlib.sha256(data).hexdigest()[:16],
              bounded(' | '.join(resource_texts(data)), 700)
          )
      )
    if verdict == 'exit 0':
      read.setdefault(dll, {})[whose] = entries
  for dll, copies in read.items():
    for whose, entries in copies.items():
      if whose == 'gn':
        continue
      name = '%s (%s)' % (dll, whose)
      if 'gn' not in copies:
        probe.say("resources: %s: GN's was not read: nothing to hold it against" % name)
        continue
      differences = resource_differences(copies['gn'], entries)
      if not differences:
        probe.say("resources: %s: the %d resource(s) of GN's, byte for byte" % (name, len(entries)))
      for line in differences:
        probe.say("resources: %s against GN's: %s" % (name, line))


# What a Windows build ships, as far as GN's unoptimized build leaves it in
# its build directory and a step or the trial of this build makes it too:
# each file's path under GN's build directory, and its place under a
# configuration's `bin` in Bazel's output. The DLLs of the archives first,
# then their programs.
# GN's link names a DLL's import library and PDB after the DLL
# (flutter_windows.dll.lib, flutter_windows.dll.pdb) and writes the PDB's
# path on the machine into the DLL; Bazel's link names the two files
# otherwise, an archive holds them under GN's names, and the DLL is told
# GN's name of its PDB without a directory (build_defs/cc/shared_library.bzl).
ARTIFACT_BINARIES = (
    ('flutter_windows.dll', 'engine/src/flutter/shell/platform/windows/flutter_windows.dll'),
    ('flutter_engine.dll', 'engine/src/flutter/shell/platform/embedder/flutter_engine.dll'),
    ('libtessellator.dll', 'engine/src/flutter/impeller/tessellator/libtessellator.dll'),
    ('path_ops.dll', 'engine/src/flutter/tools/path_ops/path_ops.dll'),
    ('impeller.dll', 'engine/src/flutter/impeller/toolkit/interop/impeller.dll'),
    ('flutter_tester.exe', 'engine/src/flutter/shell/testing/flutter_tester.exe'),
    ('flutter_tester_opengles.exe', 'engine/src/flutter/shell/testing/flutter_tester_opengles.exe'),
    ('impellerc.exe', 'engine/src/flutter/impeller/compiler/impellerc.exe'),
    ('font-subset.exe', 'engine/src/flutter/tools/font_subset/font-subset.exe'),
)

# The archives of the build that uploads a debug engine: each one's path
# under GN's build directory, and the package of its rule, under whose
# directory Bazel's copy has the same path. GN's default target writes the
# last two; the others GN builds for the builder that uploads them, and
# here its command for the archive says what it would hold.
ARTIFACT_ARCHIVES = (
    ('zip_archives/windows-x64-debug/windows-x64-flutter.zip', 'engine/src/flutter/build/archives'),
    (
        'zip_archives/windows-x64/windows-x64-embedder.zip',
        'engine/src/flutter/shell/platform/embedder'
    ),
    ('zip_archives/windows-x64/artifacts.zip', 'engine/src/flutter/build/archives'),
    ('zip_archives/dart-sdk-windows-x64.zip', 'engine/src/flutter/build/archives'),
    (
        'zip_archives/windows-x64/flutter-cpp-client-wrapper.zip',
        'engine/src/flutter/shell/platform/windows/client_wrapper'
    ),
    ('zip_archives/windows-x64/impeller_sdk.zip', 'engine/src/flutter/impeller/toolkit/interop'),
    ('zip_archives/windows-x64/font-subset.zip', 'engine/src/flutter/tools/font_subset'),
)

# How many names of one kind a line of the report lists before it says
# that there are more.
ARTIFACT_NAMES = 12

# The first line of a block in llvm-readobj's listing: a word and a bracket.
LISTING_BLOCK = re.compile(r'^([A-Za-z]+) [{\[]$')


def link_facts(text):
  """What llvm-readobj's listing says of a binary's ties to others: (exports, imports, PDB).

  The listing of `--coff-exports --coff-imports --coff-debug-directory` has
  a block for each name the binary exports (`Export {`, with a `Name:`),
  one for each DLL it imports from, at once or on first use (`Import {`,
  `DelayImport {`: a `Name:`, then the symbols), and in its debug directory
  the path of its PDB as the binary holds it (`PDBFileName:`). The exports
  and the DLLs come back sorted, the DLLs in lower case -- Windows takes
  KERNEL32.dll and kernel32.dll for one -- and the path as it is, None
  where the listing has none. Anything else, what the tool says of a file
  it cannot read, has nothing.
  """
  exports = set()
  imports = set()
  pdb = None
  block = None
  depth = 0
  for line in text.splitlines():
    words = line.strip()
    opening = LISTING_BLOCK.match(words)
    if opening:
      if depth == 0:
        block = opening.group(1)
      depth += 1
    elif words in ('}', ']'):
      depth = max(0, depth - 1)
    else:
      key, _, value = words.partition(':')
      value = value.strip()
      if key == 'PDBFileName':
        pdb = value
      elif key == 'Name' and depth == 1 and block == 'Export':
        exports.add(value)
      elif key == 'Name' and depth == 1 and block in ('Import', 'DelayImport'):
        imports.add(value.lower())
  return sorted(exports), sorted(imports), pdb


def pdb_words(path):
  """A PDB's path as a binary holds it, for the report: its name, and whether in a directory.

  The directory itself is left out: GN's link writes the path on the
  machine that linked.
  """
  if not path:
    return 'none named'
  name = re.split(r'[\\/]', path)[-1]
  return '%s (%s)' % (name, 'no directory' if name == path else 'after a directory')


# A section's name or its size in the file, in llvm-readobj's listing.
SECTION_LINE = re.compile(r'^(Name|RawDataSize): (\S+)')


def section_sizes(text):
  """The sections in llvm-readobj's listing of a binary: (name, bytes in the file), in its order.

  The listing of `--sections` has, for each section, a `Name:` (the name,
  then its bytes) and further down a `RawDataSize:`, a number as C writes
  one (`0x12F2200`). Anything else has none.
  """
  sizes = []
  name = None
  for line in text.splitlines():
    found = SECTION_LINE.match(line.strip())
    if found and found.group(1) == 'Name':
      name = found.group(2)
    elif found and name is not None:
      try:
        sizes.append((name, int(found.group(2), 0)))
      except ValueError:
        pass
      name = None
  return sizes


def pdb_file_size(binary):
  """The size of the PDB a link left beside `binary`, or None: GN's `a.dll.pdb`, Bazel's `a.pdb`."""
  for path in (binary + '.pdb', os.path.splitext(binary)[0] + '.pdb'):
    if os.path.isfile(path):
      return os.path.getsize(path)
  return None


def name_differences(kind, of_gn, of_bazel):
  """How the names of Bazel's file differ from those of GN's: lines; none when they are the same.

  A line has how many names of `kind` only one of the two has, whose they
  are, and the first ARTIFACT_NAMES of them.
  """
  lines = []
  alone = (("GN's", set(of_gn) - set(of_bazel)), ("Bazel's", set(of_bazel) - set(of_gn)))
  for whose, names in alone:
    if names:
      listed = sorted(names)
      more = len(listed) - ARTIFACT_NAMES
      shown = ', '.join(listed[:ARTIFACT_NAMES]) + (', and %d more' % more if more > 0 else '')
      lines.append('%d %s of %s alone: %s' % (len(listed), kind, whose, shown))
  return lines


def archive_entries(path):
  """An archive's entries in its order, (name, size) pairs; None where no archive is at `path`."""
  try:
    with zipfile.ZipFile(path) as archive:
      return [(entry.filename, entry.file_size) for entry in archive.infolist()]
  except (OSError, zipfile.BadZipFile):
    return None


def archive_modes(path):
  """The mode each entry of an archive is stored with, by name; None without an archive."""
  try:
    with zipfile.ZipFile(path) as archive:
      return {entry.filename: (entry.external_attr >> 16) & 0o7777 for entry in archive.infolist()}
  except (OSError, zipfile.BadZipFile):
    return None


def mode_counts(modes):
  """An archive's modes as the report has them: each mode and how many entries have it."""
  counts = {}
  for mode in modes.values():
    counts[mode] = counts.get(mode, 0) + 1
  return ', '.join('%o (%d)' % (mode, counts[mode]) for mode in sorted(counts)) or 'no entries'


def order_difference(of_gn, of_bazel):
  """Where the names both lists have stop coming in the same order.

  None when they come in the same order; else (the place, counted from 1,
  Bazel's name there, GN's name there). A name only one list has does not
  count.
  """
  theirs = [name for name in of_gn if name in set(of_bazel)]
  ours = [name for name in of_bazel if name in set(of_gn)]
  for place, (one, other) in enumerate(zip(ours, theirs)):
    if one != other:
      return place + 1, one, other
  return None


def order_words(of_gn, of_bazel):
  """What the report says of the order of the names both lists have."""
  difference = order_difference(of_gn, of_bazel)
  if difference is None:
    return "in GN's order"
  return 'in another order from entry %d on: %s where GN has %s' % difference


# A pair of GN's command for an archive: a source, and its name in the
# archive.
ARCHIVE_PAIR = re.compile(r' -i (\S+) (\S+)')


def archive_command_entries(build_directory, archive):
  """The names GN's build gives the entries of `archive`, by its command for it; None without one.

  The build directory's toolchain.ninja has the command of every archive,
  built or not: zip_bundle.gni runs build/zip.py with the archive after
  `-o` and, for each entry, `-i`, the source from the build directory and
  the entry's name. A source that is a directory there stands for the files
  under it, each named by its path below the name.
  """
  try:
    with open(os.path.join(build_directory, 'toolchain.ninja'), encoding='utf-8',
              errors='replace') as stream:
      commands = [line for line in stream if 'zip.py -o %s ' % archive in line]
  except OSError:
    return None
  if not commands:
    return None
  names = []
  for source, name in ARCHIVE_PAIR.findall(commands[0]):
    directory = os.path.join(build_directory, *source.split('/'))
    if not os.path.isdir(directory):
      names.append(name)
      continue
    for folder, _, files in os.walk(directory):
      below = os.path.relpath(folder, directory).replace(os.sep, '/')
      names += ['/'.join(([name] if below == '.' else [name, below]) + [file]) for file in files]
  return names


def held_against_gn(probe, read, same):
  """Says of each copy Bazel built how its names differ from those of GN's copy, if they do.

  `read` has, by file and by whose copy it is, a list of (kind, names)
  pairs; `same` makes the line for a copy without a difference from them.
  """
  for file, copies in read.items():
    for whose, kinds in copies.items():
      if whose == 'gn':
        continue
      name = '%s (%s)' % (file.split('/')[-1], whose)
      if 'gn' not in copies:
        probe.say("artifacts: %s: GN's was not read: nothing to hold it against" % name)
        continue
      differences = []
      for (kind, of_gn), (_, of_bazel) in zip(copies['gn'], kinds):
        differences += name_differences(kind, of_gn, of_bazel)
      if not differences:
        probe.say('artifacts: %s: %s' % (name, same(kinds)))
      for line in differences:
        probe.say("artifacts: %s against GN's: %s" % (name, line))


def binary_sections(probe, readobj, log, name, path):
  """Says how the bytes of the binary at `path` are spread over its sections, and its PDB's size."""
  _, output = probe.run(log, [readobj, '--sections', path], RESOURCES_LIMIT_SECS, show=0)
  try:
    with open(output, encoding='utf-8', errors='replace') as stream:
      sizes = section_sizes(stream.read())
  except OSError:
    sizes = []
  pdb = pdb_file_size(path)
  probe.say(
      'artifacts: %s: sections, bytes in the file: %s; the PDB beside it: %s' % (
          name, ', '.join('%s %d' % pair for pair in sizes) or
          'none read', 'none' if pdb is None else '%d bytes' % pdb
      )
  )


def artifact_binaries(probe, variant, root):
  """Each binary of ARTIFACT_BINARIES as both builds made it: its ties to others, compared."""
  readobj = os.path.join(
      probe.engine_src, 'flutter', 'buildtools', PREBUILT_HOST, 'clang', 'bin', 'llvm-readobj' + EXE
  )
  options = ['--coff-exports', '--coff-imports', '--coff-debug-directory']
  read = {}
  for dll, whose, path in built_copies(probe.engine_src, variant, root, ARTIFACT_BINARIES):
    name = '%s (%s)' % (dll, whose)
    if not os.path.isfile(path):
      probe.say('artifacts: %s: %s is not there' % (name, path))
      continue
    listing_name = 'artifacts_' + re.sub('[^A-Za-z0-9_.-]', '_', '%s_%s' % (dll, whose))
    verdict, output = probe.run(
        listing_name, [readobj] + options + [path], RESOURCES_LIMIT_SECS, show=0
    )
    try:
      with open(output, encoding='utf-8', errors='replace') as stream:
        exports, imports, pdb = link_facts(stream.read())
    except OSError:
      exports, imports, pdb = [], [], None
    probe.say(
        'artifacts: %s: %d bytes; %d export(s); imports from %d DLL(s): %s; its PDB: %s' % (
            name, os.path.getsize(path), len(exports), len(imports),
            bounded(', '.join(imports) or 'none', 400), pdb_words(pdb)
        )
    )
    binary_sections(probe, readobj, listing_name.replace('artifacts_', 'sections_', 1), name, path)
    if verdict == 'exit 0':
      read.setdefault(dll, {})[whose] = [('export(s)', exports), ('imported DLL(s)', imports)]
  held_against_gn(
      probe, read, lambda kinds: "GN's %d export(s) and %d imported DLL(s), name for name" %
      (len(kinds[0][1]), len(kinds[1][1]))
  )


def artifact_archives(probe, variant, root):
  """Each archive of ARTIFACT_ARCHIVES as both builds made it: its entries, compared.

  Where GN's build has not made an archive, the names its command for the
  archive gives the entries stand for it (archive_command_entries).
  """
  read = {}
  modes = {}
  places = [(archive, package + '/' + archive) for archive, package in ARTIFACT_ARCHIVES]
  out = os.path.join(probe.engine_src, *('out/' + variant.replace('\\', '/')).split('/'))
  for archive, whose, path in built_copies(probe.engine_src, variant, root, places):
    name = '%s (%s)' % (archive.split('/')[-1], whose)
    entries = archive_entries(path)
    listed = archive_command_entries(out, archive) if entries is None and whose == 'gn' else None
    if listed is not None:
      probe.say(
          'artifacts: %s: not built; its command names %d entries: %s' %
          (name, len(listed), bounded(', '.join(listed), 1500))
      )
      read.setdefault(archive, {})[whose] = [('entries', listed)]
      continue
    if entries is None:
      probe.say('artifacts: %s: %s is not there, or is no archive' % (name, path))
      continue
    probe.say(
        'artifacts: %s: %d bytes; %d entries: %s' % (
            name, os.path.getsize(path), len(entries),
            bounded(', '.join('%s (%d bytes)' % entry for entry in entries), 1500)
        )
    )
    read.setdefault(archive, {})[whose] = [('entries', [entry[0] for entry in entries])]
    modes.setdefault(archive, {})[whose] = archive_modes(path) or {}
    probe.say('artifacts: %s: modes: %s' % (name, mode_counts(modes[archive][whose])))
  held_against_gn(probe, read, lambda kinds: "GN's %d entries, name for name" % len(kinds[0][1]))
  archive_orders_and_modes(probe, read, modes)


def archive_orders_and_modes(probe, read, modes):
  """Says of each archive Bazel built whether its entries come in GN's order and have GN's modes.

  `read` has the names by archive and by whose copy it is (GN's copy, or
  the names of GN's command), `modes` each built copy's modes by name. The
  lists in full are kept as files: a line of the report is cut.
  """
  for archive, copies in read.items():
    file = archive.split('/')[-1]
    for whose, kinds in copies.items():
      probe.keep('entries_%s_%s.txt' % (file, whose), ''.join(name + '\n' for name in kinds[0][1]))
      if whose == 'gn' or 'gn' not in copies:
        continue
      name = '%s (%s)' % (file, whose)
      probe.say('artifacts: %s: %s' % (name, order_words(copies['gn'][0][1], kinds[0][1])))
      of_gn = modes.get(archive, {}).get('gn')
      ours = modes.get(archive, {}).get(whose, {})
      if of_gn is None:
        continue
      other = sorted(entry for entry in ours if entry in of_gn and ours[entry] != of_gn[entry])
      if other:
        listed = ', '.join('%s (%o, %o)' % (e, of_gn[e], ours[e]) for e in other[:ARTIFACT_NAMES])
        probe.say(
            'artifacts: %s: %d entries have another mode (GN, Bazel): %s' %
            (name, len(other), bounded(listed, 600))
        )
      else:
        probe.say("artifacts: %s: the modes are GN's" % name)


def artifacts(probe, variant):
  """What a Windows build ships, as GN built it and as Bazel's steps did, side by side.

  For each binary of ARTIFACT_BINARIES, llvm-readobj of the checkout's
  clang package lists what it exports and imports and the name of its PDB
  as the binary holds it; the listing is kept in the logs directory, and
  the report has the counts, the DLLs imported from and the PDB's name. For
  each archive of ARTIFACT_ARCHIVES the report has its entries with their
  sizes. Then a line for each copy Bazel built: the same names as GN's, or
  which names only one of the two has. Nothing is built here: where the
  steps did not build a file, the stage says so; an archive GN's build has
  not made is held against the names GN's command for it gives.
  """
  root = steps_output_root(probe.engine_src)
  artifact_binaries(probe, variant, root)
  artifact_archives(probe, variant, root)


# The converter of the GN files, and the package configuration gclient's
# hook writes for the engine's Dart tools (the converter's dependencies are
# packages of the checkout).
CONVERTER = 'flutter/tools/gn_to_bazel'
PACKAGE_CONFIG = 'flutter/.dart_tool/package_config.json'


def converter_gn(engine_src):
  """The checkout's GN, with which the converter parses every GN file."""
  return os.path.join(engine_src, 'flutter', 'third_party', 'gn', 'gn' + EXE)


def converter_commands(engine_src):
  """The converter's checks of itself on this host: name, command, seconds, lines shown.

  Under the Dart a fetch converts with (the checkout's prebuilt SDK for the
  host), with the checkout's packages. `check` compares every checked-in
  generated file with what this host generates of the GN file beside it:
  the words of the step that does so on a Linux bot
  (ci/check_generated_bazel_files.sh), which write nothing, and the
  checkout's GN by its name on this host. Then every file of the
  converter's unit tests, each of which is a program, under its own name.
  """
  flutter = os.path.join(engine_src, 'flutter')
  dart = os.path.join(flutter, 'prebuilts', DART_HOST, 'dart-sdk', 'bin', 'dart' + EXE)
  packages = '--packages=' + os.path.join(engine_src, *PACKAGE_CONFIG.split('/'))
  directory = os.path.join(engine_src, *CONVERTER.split('/'))
  check = [
      dart, packages,
      os.path.join(directory, 'bin', 'gn_to_bazel.dart'), '--check', '--buildifier=none',
      '--root=' + engine_src, '--gn=' + converter_gn(engine_src)
  ]
  commands = [('check', check, 600, 40)]
  tests = os.path.join(directory, 'test')
  try:
    names = sorted(name for name in os.listdir(tests) if name.endswith('_test.dart'))
  except OSError:
    names = []
  for name in names:
    commands.append((name[:-len('.dart')], [dart, packages, os.path.join(tests, name)], 900, 60))
  return commands


def converter(probe):
  """The converter of the GN files on this host: its check of the generated files, its tests.

  A repository made of GN files (ANGLE, SwiftShader, ...) is converted
  where it is fetched: by the host's Dart, over the host's paths. On
  19 December 2026 the first fetch of ANGLE on a Windows machine failed --
  the converter lowercased the host's paths, and with them the names GN
  files are known by -- where every check on the hosts the converter is
  written on had passed. No command builds anything, and none writes into
  the checkout. Each is started in the converter's directory; the tests
  are told where GN is (they would look for it from that directory, by a
  name without the host's ending).
  """
  directory = os.path.join(probe.engine_src, *CONVERTER.split('/'))
  environment = dict(os.environ, GN=converter_gn(probe.engine_src))
  for name, command, limit, show in converter_commands(probe.engine_src):
    probe.run('converter_' + name, command, limit, cwd=directory, env=environment, show=show)


# Unit tests on trial on this machine: tests of scripts whose subject is how
# a host treats a file -- a mode, a line end -- and of the trial script. A
# file's Bazel test target is incompatible with Windows (this directory's
# BUILD file) until a machine has run the file here and it passed; then the
# target joins the rules' tests there and the file leaves this list. A file
# that has passed and gets new cases stays, or comes back, since a case is
# new to that machine like a file. Four files passed here (21 December
# 2026): the install's tests joined the rules' tests then; the two about the
# modes an archive stores and a params file's lines passed again with the
# cases they had got since (22 December) and have joined them too. The
# trial script's has new cases once more: the profile build's, and after
# them the ones of a build tried with its own flags and of the task's
# deadline. Paths from the checkout's root.
TRIAL_TESTS = ('engine/src/flutter/build/bazel/windows_trial_test.py',)

# Seconds for one file of tests.
TRIAL_TEST_LIMIT_SECS = 180


def tests_on_trial(probe):
  """Runs each file of TRIAL_TESTS with this Python, from its own directory; says how it ended."""
  if not TRIAL_TESTS:
    probe.say('no unit tests are on trial')
  for file in TRIAL_TESTS:
    path = os.path.join(probe.repo_root, *file.split('/'))
    if not os.path.isfile(path):
      probe.say('test on trial: %s: not there' % file)
      continue
    name = 'test_' + os.path.splitext(os.path.basename(path))[0]
    verdict, _ = probe.run(
        name, [sys.executable, '-B', path],
        TRIAL_TEST_LIMIT_SECS,
        cwd=os.path.dirname(path),
        show=12
    )
    passed = 'passed' if verdict == 'exit 0' else 'DID NOT PASS (%s)' % verdict
    probe.say('test on trial: %s: %s' % (file, passed))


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
      ('steps', steps, (probe,)),
      ('install', own_install, (probe, arguments.variant)),
      ('resources', dll_resources, (probe, arguments.variant)),
      ('artifacts', artifacts, (probe, arguments.variant)),
      ('converter', converter, (probe,)),
      ('tests', tests_on_trial, (probe,)),
  )
  for name, function, parameters in stages:
    if name in skipped:
      probe.say('')
      probe.say('#### %s: left out (--skip)' % name)
      continue
    probe.stage(name, function, *parameters)
  probe.finish()
  # The stage's own server, which nobody has shut down.
  end_servers(probe, os.path.join(home, 'o'))
  remove_tree(probe.scratch)
  return 0


if __name__ == '__main__':
  try:
    main(sys.argv)
  except BaseException as failure:  # pylint: disable=broad-except
    print('windows_probe.py: %s: %s' % (type(failure).__name__, failure), flush=True)
  sys.exit(0)
