# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Runs a googletest suite through gtest-parallel under `bazel test` on Windows.

gtest_parallel_run.sh is what the suites of the other hosts run through,
and says what the wrapper is for: testing/run_tests.py runs every engine
suite through gtest-parallel (flutter/third_party/gtest-parallel), each test
in a process of its own and every test twice (`--repeat=2`), and a Bazel
test does the same. A Windows test is started by a batch file, which has no
shell to hand that script to; this is the same wrapper for it, in the
language the runner is written in:

- the suite's shards, if any, are gtest-parallel's (`--shard_count` and
  `--shard_index` from Bazel's variables), and the shard status file is
  touched; the GTEST_* names a wrapper before this one may have set are
  dropped, or each test's process would shard again;
- `XML_OUTPUT_FILE` and `TEST_PREMATURE_EXIT_FILE` are dropped: every
  test's process would write the one file, or create and remove it, in turn;
- the per-test logs go to the undeclared outputs, and gtest-parallel's
  timing cache to the test's temporary directory rather than the user's;
- a runner option given after the path replaces the one added here (the
  last `--repeat` counts);
- `FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT`, when set, is run_tests.py's
  allowed_failure_output for the suite, a string a line: a run that fails
  with one of them in its output passes all the same;
- `VK_DRIVER_FILES`, when a suite's environment has it, reaches the tests
  with every relative entry made absolute: a test's environment names a
  file from the runfiles tree, run_tests.py names the Vulkan driver's
  manifest by its absolute path, and ANGLE opens the loader from another
  working directory (the script says more);
- `FLUTTER_TEST_FIXTURES_DIR`, when a suite's environment has it, reaches
  the tests as an absolute path: GN compiles the absolute path of a suite's
  fixtures in (testing/testing.gni), a Bazel build can name them from the
  runfiles tree alone, and the Windows shell resolves a relative path of its
  assets against the directory of the executable, not the working directory
  (shell/platform/windows/flutter_project_bundle.cc);
- a suite with a path in its runfiles tree that Windows cannot use -- it
  starts no program from a path of 260 characters or more, a test's binary
  opens no file from one, and a path there holds the package's and the
  suite's names twice -- is run from a junction to that tree in the test's
  temporary directory, a much shorter path to the same files (LONGEST_PATH,
  below).

Usage: gtest_parallel_run.py <python3> <gtest-parallel> [options...] <binary> -- [arguments...]
"""

import contextlib
import ntpath
import os
import subprocess
import sys
import tempfile

# What Bazel, or a wrapper before this one, tells one googletest process,
# and every test's process here would act on in turn.
DROPPED = (
    'GTEST_TOTAL_SHARDS',
    'GTEST_SHARD_INDEX',
    'GTEST_SHARD_STATUS_FILE',
    'XML_OUTPUT_FILE',
    'TEST_PREMATURE_EXIT_FILE',
)

ALLOWED_FAILURE_OUTPUT = 'FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT'

# The Vulkan loader's list of driver manifests (run_tests.py's extra_env for
# ui_unittests), which a test's environment names from the runfiles tree.
VULKAN_DRIVER_FILES = 'VK_DRIVER_FILES'

# Where a suite's fixtures are, when its environment says (testing.cc's
# GetFixturesPath reads it ahead of the path compiled in): a directory of
# the runfiles tree.
FIXTURES_DIRECTORY = 'FLUTTER_TEST_FIXTURES_DIR'

# The longest path a Windows host is trusted to start a program from, and a
# program to open a file from unless its manifest says it knows long paths
# (the interpreter's does, a test binary has none). MAX_PATH, 260, counts
# the character that ends the string, and CreateProcess fails beyond it
# (error 206, "The filename or extension is too long") -- also on a machine
# with long paths enabled, as CI's builders are --; a relative name counts
# with the working directory it is resolved against. Under `bazel test` that
# directory is the suite's runfiles tree, <output base>/execroot/_main/
# bazel-out/<configuration>/bin/<package>/<suite>.bat.runfiles/_main, and
# the binary in it is at <package>/<suite>_binary.exe again: on a builder of
# CI, 277 characters for
# shell/platform/common/client_wrapper:client_wrapper_unittests. A suite's
# data lies deeper than its binary: the embedder's fixtures would be at up
# to 273 there, beside a binary at 259.
#
# The bound is what a builder showed, not the arithmetic. In one build
# there, under a configuration whose directory has a name six characters
# longer than the default one's, the binary of
# third_party/accessibility:accessibility_unittests was at 259 characters
# and was not started (error 206), and that of
# shell/platform/windows:flutter_windows_unittests at 257 was. 257 is the
# longest path seen to work; one of 258 has not been seen either way. No
# other host has such a limit, so no other host is given a short path.
WINDOWS_LONGEST_PATH = 257


def longest_path_on(host):
  """The longest path a host (os.name) is trusted with; None where it has no such limit."""
  return WINDOWS_LONGEST_PATH if host == 'nt' else None


LONGEST_PATH = longest_path_on(os.name)

# The directories looked into for a suite's longest path, at most. The
# workspace's part of a suite's runfiles is a few dozen files; the bound is
# for a link in it that leads back up, which a walk would follow for ever.
MOST_DIRECTORIES = 2000


def runner_options(environment):
  """gtest-parallel's options ahead of the caller's: the repeat, Bazel's shard, the logs' place."""
  options = ['--repeat=2']
  if environment.get('TEST_TOTAL_SHARDS'):
    options += [
        '--shard_count=' + environment['TEST_TOTAL_SHARDS'],
        '--shard_index=' + environment['TEST_SHARD_INDEX'],
    ]
  if environment.get('TEST_UNDECLARED_OUTPUTS_DIR'):
    options.append('--output_dir=' + environment['TEST_UNDECLARED_OUTPUTS_DIR'])
  return options


def temporary_directory(environment):
  """The test's temporary directory, or the machine's."""
  return environment.get('TEST_TMPDIR') or tempfile.gettempdir()


def absolute_entries(paths):
  """A list of paths (the host's separator) with each relative one made absolute from here."""
  return os.pathsep.join(
      entry if not entry or os.path.isabs(entry) else os.path.abspath(entry)
      for entry in paths.split(os.pathsep)
  )


def runner_environment(environment):
  """The environment the runner and the tests' processes get.

  Without the variables of DROPPED, with the directory gtest-parallel
  keeps its timing cache under (the user's cache directory: XDG_CACHE_HOME,
  on Windows LOCALAPPDATA) inside the test's temporary directory, and with
  the Vulkan driver's manifests and the fixtures' directory, if the suite
  names any, by absolute paths.
  """
  result = {name: value for name, value in environment.items() if name not in DROPPED}
  cache = os.path.join(temporary_directory(environment), 'gtest_parallel_run.cache')
  os.makedirs(cache, exist_ok=True)
  result['XDG_CACHE_HOME'] = cache
  result['LOCALAPPDATA'] = cache
  if result.get(VULKAN_DRIVER_FILES):
    result[VULKAN_DRIVER_FILES] = absolute_entries(result[VULKAN_DRIVER_FILES])
  if result.get(FIXTURES_DIRECTORY):
    result[FIXTURES_DIRECTORY] = os.path.abspath(result[FIXTURES_DIRECTORY])
  return result


def allowed_failure(output, allowed):
  """The first of run_tests.py's allowed strings a failed run's output holds, or None."""
  for line in allowed.split('\n'):
    if line and line in output:
      return line
  return None


def run_logged(command, environment):
  """Runs a command, its two streams to this process's output; returns (exit code, the output)."""
  with subprocess.Popen(command, env=environment, stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT) as process:
    chunks = []
    for line in iter(process.stdout.readline, b''):
      sys.stdout.buffer.write(line)
      sys.stdout.buffer.flush()
      chunks.append(line)
    return process.wait(), b''.join(chunks).decode('utf-8', errors='replace')


def binary_of(arguments):
  """The suite's binary among the runner's arguments: the word before `--`, or the last."""
  end = arguments.index('--') if '--' in arguments else len(arguments)
  return arguments[end - 1] if end > 0 else None


def place_in(tree, directory):
  """`directory` as a path relative to `tree`, or None when it is not `tree` or inside it."""
  try:
    relative = os.path.relpath(directory, tree)
  except ValueError:  # Windows: another drive.
    return None
  if relative == os.pardir or relative.startswith(os.pardir + os.sep) or os.path.isabs(relative):
    return None
  return relative


@contextlib.contextmanager
def junction(target, link):
  """For its block, `link` is a junction to the directory `target`.

  Windows' link to a directory that any user may make (a symbolic link needs
  a privilege or the developer mode), made by cmd.exe's mklink, whose words
  are paths with backslashes: a slash starts an option there. Removing the
  junction removes the link alone; one that cannot be removed is said, and
  stays in the test's temporary directory for Bazel to remove with it.
  """
  subprocess.check_call([
      os.environ.get('COMSPEC', 'cmd.exe'), '/c', 'mklink', '/J',
      ntpath.normpath(link),
      ntpath.normpath(target)
  ],
                        stdin=subprocess.DEVNULL,
                        stdout=subprocess.DEVNULL)
  try:
    yield
  finally:
    try:
      os.rmdir(link)
    except OSError as error:
      print('gtest_parallel_run.py: the junction %s is still there: %s' % (link, error))
      sys.stdout.flush()


def longest_path(directory, most=MOST_DIRECTORIES):
  """The longest path of a file in or below a directory, links followed; '' where there is none.

  As a program started in the directory has it in full: the directory's
  path and the file's from there. No more than `most` directories are
  looked into.
  """
  longest = ''
  for visited, (parent, _, names) in enumerate(os.walk(directory, followlinks=True)):
    if visited >= most:
      break
    for name in names:
      path = os.path.join(parent, name)
      if len(path) > len(longest):
        longest = path
  return longest


@contextlib.contextmanager
def short_path_to(binary, environment, limit, linked):
  """For its block, the working directory is one the suite's paths are short enough from.

  Nothing changes where the host has no limit (`limit` is None), or where
  the binary's path and the path of every file below the working directory
  -- the workspace's part of the suite's runfiles: its binary and its data
  -- are within it. Otherwise the working directory becomes the same place
  under a link to the runfiles tree (TEST_SRCDIR) in the test's temporary
  directory -- to the whole tree, as the launcher's words reach out of the
  workspace's directory for the interpreter and the runner
  (`../<repository>/...`), and Windows takes `..` off a path before it
  follows a link. `linked` makes the link for a block (junction). The block
  is given the link, or None; where none is made -- this is no test's
  runfiles tree, or the host makes none -- that is said, and the block runs
  from here.
  """
  if limit is None:
    yield None
    return
  here = os.getcwd()
  longest = max(longest_path(here), os.path.abspath(binary) if binary else '', key=len)
  if len(longest) <= limit:
    yield None
    return
  found = 'gtest_parallel_run.py: %s is %d characters long, more than the %d a Windows host ' \
      'is trusted to open a file or start a program from' % (longest, len(longest), limit)
  tree = environment.get('TEST_SRCDIR')
  place = place_in(tree, here) if tree else None
  if place is None:
    print(
        '%s; no link is made: this is not the runfiles tree of a test (TEST_SRCDIR: %s).' %
        (found, tree or 'not set')
    )
    sys.stdout.flush()
    yield None
    return
  link = os.path.normpath(os.path.join(temporary_directory(environment), 'r%d' % os.getpid()))
  with contextlib.ExitStack() as stack:
    try:
      stack.enter_context(linked(tree, link))
    except (OSError, subprocess.SubprocessError) as error:
      print('%s, and no link to the runfiles tree could be made at %s: %s' % (found, link, error))
      sys.stdout.flush()
      yield None
      return
    os.chdir(os.path.join(link, place))
    # Unwound last in, first out: back to the tree, then the link goes.
    stack.callback(os.chdir, here)
    print('%s; run from %s, a link to the runfiles tree.' % (found, link))
    sys.stdout.flush()
    yield link


def main(argv, environment=None):
  environment = dict(os.environ if environment is None else environment)
  if len(argv) < 4:
    sys.stderr.write(__doc__.rsplit('\n\n', maxsplit=1)[-1])
    return 2
  python, runner = argv[1], argv[2]
  if environment.get('TEST_TOTAL_SHARDS') and environment.get('TEST_SHARD_STATUS_FILE'):
    with open(environment['TEST_SHARD_STATUS_FILE'], 'a', encoding='utf-8'):
      pass
  command = [python, '-B', runner] + runner_options(environment) + argv[3:]
  allowed = environment.get(ALLOWED_FAILURE_OUTPUT, '')
  with short_path_to(binary_of(argv[3:]), environment, LONGEST_PATH, junction):
    # Read inside: what is made absolute here is made so from where the
    # tests run.
    runner_env = runner_environment(environment)
    if not allowed:
      return subprocess.call(command, env=runner_env)
    status, output = run_logged(command, runner_env)
  if status != 0:
    found = allowed_failure(output, allowed)
    if found is not None:
      print(
          'gtest_parallel_run.py: the run failed (exit code %d) with "%s" in its output:' %
          (status, found)
      )
      print('allowed, as testing/run_tests.py allows it (allowed_failure_output).')
      return 0
  return status


if __name__ == '__main__':
  sys.exit(main(sys.argv))
