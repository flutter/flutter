// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:bazel_tools/bazel_tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `install-sysroot.py`, the gclient hook, patches the Debian sysroot it
/// unpacks (`PatchAtkVersionHeader`, flutter/flutter#195883: at-spi2-core's
/// atkversion.h gets the `G_BEGIN_DECLS`/`G_END_DECLS` it lacks), and the GTK
/// shell's C++ sources rely on the patched header. A sysroot Bazel unpacks
/// itself -- in a clone `gclient sync` never ran in, or under
/// `FLUTTER_BAZEL_FETCH_TOOLCHAINS` -- is patched by `_patch_sysroot` of
/// build_defs/repositories/fetched_archive.bzl, which repeats the script's
/// strings. This checks that the two agree, and that the script patches
/// nothing else: a second patch upstream fails here until
/// fetched_archive.bzl has it too.
void main() {
  final String repoRoot = findRepositoryRoot()!;
  const scriptPath = 'engine/src/build/linux/sysroot_scripts/install-sysroot.py';
  const rulePath = 'build_defs/repositories/fetched_archive.bzl';
  final String script = io.File(p.joinAll(<String>[repoRoot, ...scriptPath.split('/')]))
      .readAsStringSync();
  final String rule = io.File(p.joinAll(<String>[repoRoot, ...rulePath.split('/')]))
      .readAsStringSync();

  // The text between the quotes of `name = "..."` (or '...') on a line of
  // its own, escapes as written: Python and Starlark spell `\n` alike.
  String assigned(String source, String name, String file) {
    final RegExpMatch? match = RegExp(
      '^ *${RegExp.escape(name)} = ([\'"])(.*)\\1\$',
      multiLine: true,
    ).firstMatch(source);
    expect(match, isNotNull, reason: '$file assigns no string to $name');
    return match!.group(2)!;
  }

  test(
    'the script patches the sysroot in one function, called for a new and for a present sysroot',
    () {
      final List<String> patches = RegExp(
        r'^def (Patch\w*)\(',
        multiLine: true,
      ).allMatches(script).map((RegExpMatch m) => m.group(1)!).toList();
      expect(patches, <String>[
        'PatchAtkVersionHeader',
      ], reason: '$scriptPath patches something $rulePath does not');
      // The definition and the two calls: after unpacking, and for a sysroot
      // that was there already.
      expect('PatchAtkVersionHeader(sysroot)'.allMatches(script), hasLength(3));
    },
  );

  test('the header is the one the script patches', () {
    final RegExpMatch? joined = RegExp(
      r'atkversion = os\.path\.join\(sysroot,((?:\s*"[^"]*",?)+)\)',
    ).firstMatch(script);
    expect(joined, isNotNull, reason: '$scriptPath names no header as before');
    final String header = RegExp('"([^"]*)"')
        .allMatches(joined!.group(1)!)
        .map((RegExpMatch m) => m.group(1)!)
        .join('/');
    expect(assigned(rule, '_ATK_VERSION_HEADER', rulePath), header);
  });

  test('a patched header is known by the same mark', () {
    final RegExpMatch? mark = RegExp(
      r'^    if "([^"]*)" in content:\n        return  # Already patched$',
      multiLine: true,
    ).firstMatch(script);
    expect(mark, isNotNull, reason: '$scriptPath tells a patched header otherwise');
    expect(assigned(rule, '_ATK_PATCHED', rulePath), mark!.group(1));
  });

  test("the anchors and what replaces them are the script's", () {
    const names = <String, String>{
      '_ATK_BEGIN_ANCHOR': 'begin_anchor',
      '_ATK_BEGIN_REPLACEMENT': 'begin_replacement',
      '_ATK_END_ANCHOR': 'end_anchor',
      '_ATK_END_REPLACEMENT': 'end_replacement',
    };
    for (final MapEntry<String, String> entry in names.entries) {
      expect(
        assigned(rule, entry.key, rulePath),
        assigned(script, entry.value, scriptPath),
        reason: entry.key,
      );
    }
    // Each replaced once, as the rule does.
    expect(script, contains('content.replace(begin_anchor, begin_replacement, 1)'));
    expect(script, contains('content.replace(end_anchor, end_replacement, 1)'));
    expect(rule, contains('content.replace(_ATK_BEGIN_ANCHOR, _ATK_BEGIN_REPLACEMENT, 1)'));
    expect(rule, contains('content.replace(_ATK_END_ANCHOR, _ATK_END_REPLACEMENT, 1)'));
  });
}
