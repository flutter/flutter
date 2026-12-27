#!/usr/bin/env bash
# Copyright 2014 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Run on macOS with an APFS temporary directory.
set -euo pipefail
umask 022

tool="$(dirname "$0")/../../../packages/flutter_tools/bin/share_build_artifacts.swift"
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

if ./share --macos --ios source third 2>/dev/null; then
  exit 1
fi

ios=build/ios/Debug-iphoneos
mac=build/macos/Build/Products/Debug
for project in source third; do
  for file in "$ios/Flutter.framework/Flutter" "$ios/App.framework/flutter_assets/isolate_snapshot_data" \
    "$mac/FlutterMacOS.framework/Versions/A/FlutterMacOS" \
    "$mac/App.framework/Versions/A/Resources/flutter_assets/isolate_snapshot_data" \
    "$mac/Runner.app/Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS"; do
    mkdir -p "$project/$(dirname "$file")"
    printf engine > "$project/$file"
  done
done
app="third/$mac/Runner.app/Contents/Frameworks/FlutterMacOS.framework/Versions/A/FlutterMacOS"
app_before="$(stat -f %i "$app")"
for mode in --ios --macos; do
  ./share "$mode" source third > preview
  [[ "$(grep -c '^Would clone ' preview)" -eq 2 ]]
  ./share "$mode" --apply source third > applied
  [[ "$(grep -c '^Cloned ' applied)" -eq 2 ]]
  ./share "$mode" source third > repeat
  [[ ! -s repeat ]]
done
[[ "$app_before" == "$(stat -f %i "$app")" ]]

# Different root-package identities can still refer to the same binary archive.
a="$PWD/source/SourcePackages"
b="$PWD/third/SourcePackages"
checksum="$(printf '%064d' 1)"
package() {
  local root="$1" id="$2" hash="$3"
  local bundle="$root/artifacts/$id/Widget/Widget.xcframework"
  mkdir -p "$bundle/ios-arm64/Widget.framework" "$root/checkouts"
  cat > "$root/workspace-state.json" <<EOF
{"object":{"artifacts":[{"packageRef":{"identity":"$id"},"targetName":"Widget",
"path":"$bundle","source":{"type":"remote","checksum":"$hash"}}]}}
EOF
  cat > "$bundle/Info.plist" <<EOF
<plist version="1.0"><dict><key>AvailableLibraries</key><array><dict>
<key>LibraryIdentifier</key><string>ios-arm64</string>
<key>LibraryPath</key><string>Widget.framework</string>
<key>BinaryPath</key><string>Widget.framework/Widget</string>
</dict></array></dict></plist>
EOF
}
package "$a" first "$checksum"
package "$b" second "$(printf '%064d' 2)"
one="$a/artifacts/first/Widget/Widget.xcframework"
two="$b/artifacts/second/Widget/Widget.xcframework"
binary="ios-arm64/Widget.framework/Widget"
printf widget > "$one/$binary"
printf widget > "$two/$binary"
./share --apply --swiftpm "$a" "$b" > skipped
[[ ! -s skipped ]]
package "$b" second "$checksum"
printf other1 > "$two/$binary"
./share --apply --swiftpm "$a" "$b" > skipped
[[ ! -s skipped && "$(cat "$two/$binary")" == other1 ]]
printf widget > "$two/$binary"
sed -i '' 's|ios-arm64|../checkouts|' "$two/Info.plist"
./share --apply --swiftpm "$a" "$b" > skipped
[[ ! -s skipped ]]
package "$b" second "$checksum"
mv "$two/ios-arm64" "$two/real-slice"
ln -s real-slice "$two/ios-arm64"
if ./share --apply --swiftpm "$a" "$b" 2>/dev/null; then
  exit 1
fi
rm "$two/ios-arm64"
mv "$two/real-slice" "$two/ios-arm64"
printf widget > "$b/checkouts/Widget"
before="$(stat -f %i "$b/checkouts/Widget" "$b/workspace-state.json" "$two/Info.plist")"
./share --swiftpm --apply "$a" "$b" > applied
[[ "$(grep -c '^Cloned ' applied)" -eq 1 ]]
[[ "$(stat -f %i "$b/checkouts/Widget" "$b/workspace-state.json" "$two/Info.plist")" == "$before" ]]
./share --swiftpm --apply "$a" "$b" > repeat
[[ ! -s repeat ]]
printf changed > "$two/$binary"
[[ "$(cat "$one/$binary")" == widget ]]
printf 'invalid' > "$b/workspace-state.json"
if ./share --swiftpm --apply "$a" "$b" 2>/dev/null; then
  exit 1
fi
[[ -z "$(find . -name '.flutter-clone-*' -print)" ]]
