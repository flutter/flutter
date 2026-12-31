#!/usr/bin/env bash
# Copyright 2014 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Runs felt's run step on one compiled test of lib/web_ui from a Bazel
# test's runfiles (build_defs/web/web_ui_tests.bzl's web_ui_test).
#
# felt takes every path from where its script lies -- engine/src is five
# directories above dev/felt.dill -- and its test server serves a file only
# when the file's real path lies inside the directory served
# (dev/test_platform.dart's resolveFileInDirectory, and shelf_static's
# handler over the package). A runfiles tree has the checkout's shape, but
# its files are links into other trees, which that check turns away. So felt
# runs from a tree made here, under the test's temporary directory:
# directories that hold a link for each of the runfiles' entries, and what
# the server serves as it really is --
#   - the compiled bundle and the artifacts, each one directory of the
#     build: links to their real directories (copies, should a directory's
#     files not really lie together under their own names);
#   - the package's lib/ and test/: copies (dom_http_fetch_test fetches a
#     file of lib/ through the server, other tests their fixtures in test/).
# The package's .dart_tool is a directory of that tree's own, with felt's
# package configuration linked into it: felt writes its results beside it,
# and they stay out of the runfiles.
#
# The screenshots: with WEB_UI_GOLD_BASELINES -- the directory of the
# suite's baselines from Flutter Gold, as the build fetched them
# (build_defs/repositories/gold.bzl's web_ui_gold_baselines: `baselines/` in
# the layout of felt's own cache, and `names.txt`) -- felt runs with
# --offline over that cache, and compares each screenshot with its baseline
# itself, as it does on a developer's machine, without the network. The
# images of a comparison that fails (felt's actual.png, expected.png and
# diff.png) go to the test's outputs. Without the variable felt looks for
# Gold, does not reach it from a test without the network, and compares
# nothing.
#
# The screenshots recorded instead: with WEB_UI_SCREENSHOT_RECORDS felt
# compares none. It writes each one, with the parameters of its comparison
# (`<name>.png` and `<name>.png.json`), to the test's outputs under
# screenshots/ and passes, as it does on a bot, where it sends each one to
# Gold on the spot (--record-screenshots; with --offline, under which felt
# makes its Skia Gold client without looking for Gold). What sends them to
# Flutter Gold afterwards reads them there (lib/web_ui's
# dev/send_screenshots.dart).
#
# Usage, from the runfiles' main directory, where Bazel starts a test:
#   felt_test_run.sh <dart> <package> <web tests> <bundle> <suite> [felt's arguments...]
#     dart:      the Dart VM, by absolute path
#     package:   lib/web_ui's path in the repository
#     web tests: felt's build directory in it (engine/src/out/web_tests)
#     bundle:    the bundle's name (felt_config.yaml's test-bundles)
#     suite:     felt's suite

set -euo pipefail

dart="$1"
package="$2"
web_tests="$3"
bundle="$4"
suite="$5"
shift 5

runfiles="$PWD"
temporary="${TEST_TMPDIR:-$(mktemp -d)}"
export HOME="$temporary/home"
tree="$temporary/felt"
main="$tree/${runfiles##*/}"

# The real path of a file, whatever links lead to it.
real_path() {
  local file="$1" target
  while [[ -L "$file" ]]; do
    target="$(readlink "$file")"
    case "$target" in
      /*) file="$target" ;;
      *) file="$(dirname "$file")/$target" ;;
    esac
  done
  echo "$(cd -P "$(dirname "$file")" && pwd -P)/${file##*/}"
}

# One of the build's directories as it really is: the runfiles' directory $1
# at $3, as a link to its real directory when its file $2 really lies there
# under that name, and as a copy when it does not.
real_directory() {
  local file
  file="$(real_path "$1/$2")"
  if [[ "$file" == */"$2" ]]; then
    ln -s "${file%/"$2"}" "$3"
  else
    echo "felt_test_run.sh: $1 is copied: $2 is really $file" >&2
    cp -RL "$1" "$3"
  fi
}

# Links in the directory $2 to the entries of the directory $1 it lacks.
link_entries() {
  local from="$1" to="$2" entry
  set --
  for entry in "$from"/* "$from"/.[!.]*; do
    if [[ -e "$entry" && ! -e "$to/${entry##*/}" && ! -L "$to/${entry##*/}" ]]; then
      set -- "$@" "$entry"
    fi
  done
  if [[ $# -gt 0 ]]; then
    ln -s "$@" "$to/"
  fi
}

rm -rf "$tree"
mkdir -p "$HOME" "$main/$web_tests/test_bundles" "$main/$package/.dart_tool"
real_directory "$runfiles/$web_tests/test_bundles/$bundle" results.json "$main/$web_tests/test_bundles/$bundle"
real_directory "$runfiles/$web_tests/artifacts" assets/FontManifest.json "$main/$web_tests/artifacts"
cp -RL "$runfiles/$package/lib" "$runfiles/$package/test" "$main/$package/"
ln -s "$runfiles/$package/.dart_tool/package_config.json" "$main/$package/.dart_tool/"

# Everything else, from the package up to the directory that holds the
# repositories, is the runfiles' own.
directory="$package"
while [[ -n "$directory" ]]; do
  link_entries "$runfiles/$directory" "$main/$directory"
  case "$directory" in
    */*) directory="${directory%/*}" ;;
    *) directory="" ;;
  esac
done
link_entries "$runfiles" "$main"
link_entries "$(dirname "$runfiles")" "$tree"

cd "$main/$package"
felt=("$dart" --packages="$main/$package/.dart_tool/package_config.json" dev/felt.dill test --run --suite="$suite")
if [[ -n "${WEB_UI_SCREENSHOT_RECORDS:-}" ]]; then
  exec "${felt[@]}" --offline --record-screenshots="${TEST_UNDECLARED_OUTPUTS_DIR:-$temporary}/screenshots" "$@"
fi
gold="${WEB_UI_GOLD_BASELINES:-}"
if [[ -z "$gold" ]]; then
  exec "${felt[@]}" "$@"
fi

# felt's cache (dev/environment.dart's webUiGoldensCacheDirectory): the
# baselines are the build's, by a link; the failures felt writes beside
# them are the tree's own. A fetch that did not reach Gold left no
# baselines, and felt then finds none.
cache="$main/$package/.dart_tool/web_goldens_cache"
mkdir -p "$cache"
case "$gold" in
  /*) ;;
  *) gold="$runfiles/$gold" ;;
esac
if [[ -d "$gold/baselines" ]]; then
  ln -s "$gold/baselines" "$cache/baselines"
fi
log="$temporary/felt.log"
status=0
"${felt[@]}" --offline "$@" 2>&1 | tee "$log" || status=$?

if [[ -d "$cache/failures" && -n "${TEST_UNDECLARED_OUTPUTS_DIR:-}" ]]; then
  mkdir -p "$TEST_UNDECLARED_OUTPUTS_DIR/goldens"
  cp -R "$cache/failures/." "$TEST_UNDECLARED_OUTPUTS_DIR/goldens/"
  echo "felt_test_run.sh: the images of the comparisons that failed are in the test's outputs, under goldens/ (their paths above are this run's temporary ones)" >&2
fi

# A screenshot felt found no baseline for, of a name Gold has one for under
# the suite's keys: felt looked for another trace than the build fetched, so
# the keys the build repeats (felt_config.bzl's gold_keys, from
# tools/gn_to_bazel) or the trace's name (gold.bzl's web_ui_gold.py) are no
# longer felt's. That is an error whatever the tests said: the comparison was
# not made.
missed=()
if [[ -f "$gold/names.txt" ]]; then
  marker='[OFFLINE] No local baseline found for '
  while IFS= read -r line; do
    file="${line##*"$marker"}"
    name="engine.${file%.png}"
    if grep -qxF -- "$name" "$gold/names.txt"; then
      missed+=("$name")
    fi
  done < <(grep -F -- "$marker" "$log" || true)
fi
if [[ ${#missed[@]} -gt 0 ]]; then
  echo "felt_test_run.sh: felt found no baseline for ${missed[*]}, though Flutter Gold has one under this suite's keys: the trace felt looks a screenshot up by is no longer the one the build fetches by (lib/web_ui/dev/steps/run_suite_step.dart's _createSkiaClient and testing/skia_gold_client's getTraceID, against felt_config.bzl's gold_keys and build_defs/repositories/web_ui_gold.py)" >&2
  exit 1
fi
exit "$status"
