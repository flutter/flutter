#!/bin/bash
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Runs a googletest suite the way testing/run_tests.py runs the engine's:
# through gtest-parallel (flutter/third_party/gtest-parallel), which lists
# the suite's tests and runs each in a process of its own, every test twice
# (--repeat=2, run_tests.py's repeat_flags), on as many workers as the
# machine has cores. A test that leaks state into its process, or fails the
# second time round, fails here as it fails there; gtest's own summary lines
# give way to gtest-parallel's ("[N/M] Suite.Test (ms)" for each run, the
# failed tests' output in full).
#
# Under `bazel test` the suite's shards, if any, are gtest-parallel's
# (--shard_count/--shard_index from Bazel's variables; the GTEST_* names a
# wrapper before this one may have set are dropped, or each test's process
# would shard again and find its one test on another shard), its per-test
# logs go to the undeclared outputs, and its timing cache to the test's
# temporary directory.
#
# The runner's own options follow its path. One of them may be another
# --repeat, which replaces the one added here, the last being the one that
# counts: run_tests.py gives the Vulkan synchronization validation run of
# impeller_unittests no repeat.
#
# $FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT, when set, is run_tests.py's
# allowed_failure_output for the suite, a string a line: a run that fails
# with one of them in its output passes all the same, as its command does
# there (a Mac's impeller_unittests and two messages of the Metal compiler,
# flutter/flutter#123733).
#
# On a Mac the directory of the GPU test backends goes on DYLD_LIBRARY_PATH
# here as well as in testing/xvfb_run.sh, which says why it is needed: this
# script is run by /bin/bash, a protected binary, from whose environment
# dyld takes every DYLD_* variable the display wrapper has set.
#
# $VK_DRIVER_FILES, when a suite's environment has it (ui_unittests':
# run_tests.py's extra_env for the suite, the manifest of the Vulkan driver
# its tests are to use), reaches the tests with every relative entry made
# absolute. A test's environment can name a file only from the runfiles
# tree, where this script starts, and run_tests.py names the manifest by
# its absolute path in the build directory -- which a suite with ANGLE in
# it needs: while ANGLE opens the Vulkan loader, the working directory is
# its module's (ScopedVkLoaderEnvironment, on every platform but macOS),
# and the loader prefers this variable to the one ANGLE sets for itself.
# With the relative name the suite's OpenGL ES tests found no driver.
#
# Usage: gtest_parallel_run.sh <python3> <gtest-parallel> [options...] <binary> -- [arguments...]
#   options:   gtest-parallel's own (run_tests.py's --timeout=90 for ui_unittests)
#   arguments: the binary's (flow_unittests' --golden-dir, after run_tests.py's --)

set -eu

python="$1"
runner="$2"
shift 2

options=(--repeat=2)
if [[ -n "${TEST_TOTAL_SHARDS:-}" ]]; then
  options+=("--shard_count=$TEST_TOTAL_SHARDS" "--shard_index=$TEST_SHARD_INDEX")
  if [[ -n "${TEST_SHARD_STATUS_FILE:-}" ]]; then
    touch "$TEST_SHARD_STATUS_FILE"
  fi
fi
unset GTEST_TOTAL_SHARDS GTEST_SHARD_INDEX GTEST_SHARD_STATUS_FILE
# Bazel asks a test for its results as XML in $XML_OUTPUT_FILE, and a
# googletest binary writes the file on its own: here every test's process
# would write it in turn, the listing's first, and what stayed would be the
# account of the test that finished last (of a suite with no test on the
# platform, the listing). Without the variable Bazel writes the file itself:
# the suite as one case, passed or failed, with this log.
unset XML_OUTPUT_FILE
# Bazel also names a file in $TEST_PREMATURE_EXIT_FILE, which a googletest
# binary creates when it starts and removes when it ends, so that a test
# that calls exit() is told from one that ran to its end. Here every test's
# process would create and remove that one file, side by side. Most then
# find it gone when they come to remove it, and googletest writes to the
# file without a look at what fopen() returned: a process whose fopen()
# fails crashes there (seen on an RBE worker: SIGSEGV in fwrite under
# ScopedPrematureExitFile in one of a suite's 132 processes, before its
# test ran, while 29 others found the file already removed).
# gtest-parallel tells a process that ends early by its exit code.
unset TEST_PREMATURE_EXIT_FILE
if [[ -n "${TEST_UNDECLARED_OUTPUTS_DIR:-}" ]]; then
  options+=("--output_dir=$TEST_UNDECLARED_OUTPUTS_DIR")
fi
cache="${TEST_TMPDIR:-${TMPDIR:-/tmp}}/gtest_parallel_run.cache"
mkdir -p "$cache"
export XDG_CACHE_HOME="$cache"
if [[ "$(uname -s)" == Darwin && -n "${FLUTTER_TEST_LIBRARY_PATH:-}" ]]; then
  export DYLD_LIBRARY_PATH="$PWD/$FLUTTER_TEST_LIBRARY_PATH${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
fi
if [[ -n "${VK_DRIVER_FILES:-}" ]]; then
  manifests=
  remaining="$VK_DRIVER_FILES:"
  while [[ -n "$remaining" ]]; do
    manifest="${remaining%%:*}"
    remaining="${remaining#*:}"
    if [[ -n "$manifest" && "$manifest" != /* ]]; then
      manifest="$PWD/$manifest"
    fi
    manifests="$manifests${manifests:+:}$manifest"
  done
  export VK_DRIVER_FILES="$manifests"
fi

if [[ -z "${FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT:-}" ]]; then
  exec "$python" -B "$runner" "${options[@]}" "$@"
fi

# run_tests.py's allowed_failure_output: its run_cmd lets a command that
# failed pass when the command's output, both streams, holds one of the
# strings.
log="${TEST_TMPDIR:-${TMPDIR:-/tmp}}/gtest_parallel_run.log"
set +e
"$python" -B "$runner" "${options[@]}" "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
set -e
if [[ "$status" -ne 0 ]]; then
  while IFS= read -r allowed; do
    if [[ -n "$allowed" ]] && grep -q -F -e "$allowed" "$log"; then
      echo "gtest_parallel_run.sh: the run failed (exit code $status) with \"$allowed\" in its output:"
      echo "allowed, as testing/run_tests.py allows it (allowed_failure_output)."
      exit 0
    fi
  done <<< "$FLUTTER_GTEST_ALLOWED_FAILURE_OUTPUT"
fi
exit "$status"
