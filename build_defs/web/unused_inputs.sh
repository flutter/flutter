#!/usr/bin/env bash
# Copyright 2014 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# The inputs a compile did not read, for Bazel's unused-inputs list
# (build_defs/web/web_ui_tests.bzl's web_ui_test_bundle).
#
# Every file of lib/web_ui/test is an input of a test's compile -- a test
# file imports helpers, fixtures and other test files -- and a change to one
# should recompile only what reads it. The compilers say what they read:
# dart2js in <output>.deps, a URL a line (file:///<where it ran>/<path>);
# dart2wasm in its depfile, in make's syntax, by absolute paths. Where it
# ran is Bazel's execroot, a sandbox's copy of it or a remote worker's
# directory, each with a path of its own, so a candidate counts as read
# when a path the compiler names ends in it: a list made against one of
# those places alone calls every input unused in the others, and an edit
# then recompiles nothing.
#
# Usage: unused_inputs.sh <candidates> <unused> <deps file>...
#   candidates: the inputs in question, a path a line, as the action names
#               them (from the execroot).
#   unused:     written: the candidates no deps file names, sorted.
#   deps file:  what a compiler read (dart2js's .deps, dart2wasm's depfile).

set -euo pipefail

candidates="$1"
unused="$2"
shift 2

cat "$@" | tr ' ' '\n' | awk -v candidates="$candidates" '
  BEGIN {
    while ((getline line < candidates) > 0) {
      if (line != "") {
        candidate[line] = 1
      }
    }
  }
  {
    path = $0
    sub(/^file:\/\//, "", path)
    sub(/:$/, "", path)
    count = split(path, part, "/")
    suffix = ""
    for (i = count; i >= 1; i--) {
      suffix = (suffix == "" ? part[i] : part[i] "/" suffix)
      if (suffix in candidate) {
        read[suffix] = 1
        break
      }
    }
  }
  END {
    for (path in candidate) {
      if (!(path in read)) {
        print path
      }
    }
  }
' | LC_ALL=C sort > "$unused"
