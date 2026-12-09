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
exec "$dart" --packages="$main/$package/.dart_tool/package_config.json" dev/felt.dill test --run --suite="$suite" "$@"
