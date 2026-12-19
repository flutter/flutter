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
  working directory (the script says more).

Usage: gtest_parallel_run.py <python3> <gtest-parallel> [options...] <binary> -- [arguments...]
"""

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
  the Vulkan driver's manifests, if the suite names any, by absolute paths.
  """
  result = {name: value for name, value in environment.items() if name not in DROPPED}
  cache = os.path.join(temporary_directory(environment), 'gtest_parallel_run.cache')
  os.makedirs(cache, exist_ok=True)
  result['XDG_CACHE_HOME'] = cache
  result['LOCALAPPDATA'] = cache
  if result.get(VULKAN_DRIVER_FILES):
    result[VULKAN_DRIVER_FILES] = absolute_entries(result[VULKAN_DRIVER_FILES])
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
