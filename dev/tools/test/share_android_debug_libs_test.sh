#!/usr/bin/env bash
# Copyright 2014 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Run on macOS with an APFS temporary directory.
set -euo pipefail
umask 022

tool="$(dirname "$0")/../share_android_debug_libs.swift"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc -warnings-as-errors "$tool" -o "$scratch/share"
cd -P "$scratch"

directory=build/app/intermediates/merged_native_libs/debug/mergeDebugNativeLibs/out/lib/arm64-v8a
for project in source "other project" third; do
  mkdir -p "$project/$directory"
  touch "$project/pubspec.yaml"
  printf engine > "$project/$directory/libflutter.so"
  printf validation > "$project/$directory/libVkLayer_khronos_validation.so"
  printf private > "$project/$directory/libapp.so"
done

source_lib="source/$directory/libflutter.so"
target="other project/$directory"
engine="$target/libflutter.so"
layer="$target/libVkLayer_khronos_validation.so"
printf different! > "$layer"
touch -t 202501010001 "$engine"
before="$(stat -f %i "$engine")"
date_before="$(stat -f %m "$engine")"
untouched="$(stat -f %i "$layer" "$target/libapp.so")"

./share source "other project" third > preview
[[ "$(grep -c '^Would clone ' preview)" -eq 3 ]]
[[ "$(stat -f %i "$engine")" == "$before" ]]
./share --apply source "other project" third > applied
[[ "$(grep -c '^Cloned ' applied)" -eq 3 ]]
[[ "$(stat -f %i "$layer" "$target/libapp.so")" == "$untouched" ]]
[[ "$(stat -f %m "$engine")" == "$date_before" ]]
[[ "$(stat -f %i "$engine")" != "$before" ]]
[[ ! "$source_lib" -ef "$engine" ]]
cmp "$source_lib" "$engine"
./share --apply source "other project" third > repeat
[[ ! -s repeat ]]
printf changed > "$engine"
[[ "$(cat "$source_lib")" == engine ]]
[[ "$(cat "third/$directory/libflutter.so")" == engine ]]

# Recreate independent files to exercise each exclusion without a shared clone ID.
rm "$engine"
ln -s "$PWD/$source_lib" "$engine"
./share --apply source "other project" > skipped
[[ ! -s skipped && -L "$engine" ]]
rm "$engine"
printf engine > "$engine"
ln "$engine" sibling
./share --apply source "other project" > skipped
[[ ! -s skipped && "$engine" -ef sibling ]]
rm sibling
chmod 400 "$engine"
./share --apply source "other project" > skipped
[[ ! -s skipped ]]
chmod 644 "$engine"
xattr -w test.attribute value "$engine"
./share --apply source "other project" > skipped
[[ ! -s skipped && "$(xattr -p test.attribute "$engine")" == value ]]

mkdir linked
touch linked/pubspec.yaml
ln -s "$PWD/other project/build" linked/build
if ./share --apply source linked 2>/dev/null; then
  exit 1
fi
[[ -z "$(find . -name '.flutter-clone-*' -print)" ]]
