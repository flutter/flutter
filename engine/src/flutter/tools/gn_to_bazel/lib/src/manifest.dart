// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The GN files whose `BUILD.bazel` the converter generates, with what each
/// one needs beyond the mechanical conversion.
///
/// `dart bin/gn_to_bazel.dart` with no arguments regenerates the checked-in
/// files ([convertedFiles]); `--check` verifies that they are what the
/// converter produces, which is the presubmit. The files of
/// [fetchTimeFiles] are generated into external repositories by Bazel
/// itself (`synced_repository` in build_defs/repositories/repositories.bzl) and are not
/// checked in; they are listed for what they need.
library;

import 'bazel_mapping.dart';
import 'gn_ast.dart';
import 'gn_eval.dart';
import 'mirrored_lists.dart';
import 'run_tests_lists.dart';

/// A manifest's condition -- a file's ([ConvertedFile.condition]) or a
/// target's (a value of [ConvertedFile.targetConditions]) -- as a
/// [Condition]: always for null, the variable, or the disjunction of the
/// variables around `||` (`is_ios || is_mac`).
Condition fileConditionOf(String? condition) {
  if (condition == null) {
    return Condition.always;
  }
  return Condition.disjunction(<Condition>[
    for (final String name in condition.split('||')) ConditionVariable(name.trim()),
  ]);
}

/// One generated file.
final class ConvertedFile {
  const ConvertedFile(
    this.gnPackage, {
    this.skip = const <String, String>{},
    this.appendix,
    this.appendixFrom,
    this.implicitDeps = const <String>[],
    this.condition,
    this.unconvertedDeps = const <String>[],
    this.filesGroups = const <String>{},
    this.linkedStaticLibraries = const <String>{},
    this.extraSources = const <String, List<String>>{},
    this.extraSourcesWhen = const <String, Map<String, List<String>>>{},
    this.interfaceDeps = const <String, List<String>>{},
    this.installNames = const <String, String>{},
    this.assume = const <String, GnValue>{},
    this.targetConditions = const <String, String>{},
    this.uncarriedDataDeps = const <String, String>{},
  });

  /// The GN directory (`//flutter/fml`); the input is its `BUILD.gn`.
  final String gnPackage;

  /// Targets not to convert, with the reason for each. These are the
  /// targets whose dependencies have no Bazel build yet, or which use a
  /// template the converter does not know; the list shrinks as the
  /// migration proceeds.
  final Map<String, String> skip;

  /// Starlark appended verbatim to the generated file: what the GN file has
  /// no way to express.
  final String? appendix;

  /// An appendix computed from the source tree when the file is generated
  /// (a list another file of the checkout keeps, say: run_tests_lists.dart),
  /// for a file with no literal [appendix].
  final String Function(GnSourceTree tree)? appendixFrom;

  /// Bazel labels added to the `deps` of every target of the file that
  /// compiles something: what GN leaves implicit. GN does not track the
  /// headers a compilation reads; Bazel requires every one of them to be
  /// declared by the target or its dependencies, so a tree whose GN lists
  /// do not carry its headers along its dependency edges (Skia's) gets them
  /// from one library of all its headers.
  final List<String> implicitDeps;

  /// The GN variable under which GN reaches the file at all, when no `if`
  /// of the file's own says so: impeller's Android toolkit, which only an
  /// `if (is_android)` dependency names. The file is evaluated as if inside
  /// that block, so its targets are incompatible elsewhere and a wildcard
  /// build of the tree skips them. A disjunction of variables, written
  /// `is_ios || is_mac`, for a file both Apple shells reach (darwin/common);
  /// [fileCondition] reads it.
  final String? condition;

  /// [condition] as a [Condition]: always for null, the variable, or the
  /// disjunction of the variables around `||`.
  Condition get fileCondition => fileConditionOf(condition);

  /// [targetConditions] as [Condition]s, each read as a file's condition is
  /// ([fileConditionOf]): what the file's evaluation takes.
  Map<String, Condition> get targetConditionsRead => <String, Condition>{
    for (final MapEntry<String, String> entry in targetConditions.entries)
      entry.key: fileConditionOf(entry.value),
  };

  /// GN labels (`//dir:name`) the file's groups depend on that have no Bazel
  /// counterpart yet -- targets of files not converted, or skipped in theirs
  /// -- left out of the generated groups and listed in the file's header. A
  /// group stands for what the build reaches, so a member missing is a gap
  /// on record, where a library's missing dependency would be a broken
  /// build; the converter rejects an entry nothing depends on, so the list
  /// shrinks with the migration.
  final List<String> unconvertedDeps;

  /// The file's groups that are groups of things to build, which nothing
  /// links against -- the root group `flutter` (GN's default target), the
  /// `unittests` group, and the groups between the root and the platform
  /// shells -- which become filegroups, and which a C++ target that lists
  /// one carries as data. Any other group is a cc_library forwarding its
  /// dependencies to link, as GN's groups do, with its actions and copies
  /// as sources and data.
  final Set<String> filesGroups;

  /// The file's complete static libraries (`static_library` with
  /// `complete_static_lib`) that other targets link rather than ship: a
  /// `cc_library` forwarding the dependencies, which links the same objects
  /// (OCMock's `ocmock`, linked by the Objective-C suites with -ObjC), where
  /// the default is Bazel's `cc_static_library`, the archive as an artifact
  /// (the Impeller SDK's libimpeller.a), which no cc rule can depend on.
  final Set<String> linkedStaticLibraries;

  /// Files a target's compiles read that GN's check does not have it list
  /// -- a header of a directory no target of the build owns, which GN's
  /// check passes over and a sandboxed compile must be given (the
  /// Objective-C suite of darwin/common includes the iOS embedding's
  /// flutter_task_queue_dispatch.h) -- by target name, as Bazel labels or
  /// package-relative paths: `srcs` of the rule (and `hdrs` of its
  /// Objective-C companion, as a binary's headers are). Listing such a file
  /// in GN's `sources` instead would make it the target's own in GN's
  /// check, and an error for every other target that includes it (the iOS
  /// build's check).
  final Map<String, List<String>> extraSources;

  /// [extraSources] that the compiles of one platform read only, by target
  /// name and then by the GN variable that holds there (`is_win`): listed
  /// under that condition, as GN's own conditional sources are -- fml's
  /// windows_shim.h, which fml's headers include on Windows and no GN
  /// target lists. The variable must be one the file's evaluation leaves
  /// open (see [windowsPort]).
  final Map<String, Map<String, List<String>>> extraSourcesWhen;

  /// What a shared library's dependents include beyond what GN hands them
  /// (its public_deps, public_configs and the all-dependent configs that
  /// reach it, which the converter renders as `interface_deps` of the
  /// library's `<name>_import`): headers found through an all-dependent
  /// config's include directory, which GN's check does not follow (OCMock's
  /// `<OCMock/OCMock.h>` under Source/, ocmock_src's), as a library of the
  /// headers written in the appendix. By the shared library's name, as
  /// Bazel labels.
  final Map<String, List<String>> interfaceDeps;

  /// The install name of a shared library on the Apple platforms, where the
  /// build's own targets link against the library and run with it: GN's mac
  /// toolchain names none, so the name is the path the link wrote
  /// (`./libvulkan.dylib`), which dyld finds for a test started in the build
  /// directory and for no Bazel test, started in its runfiles tree. With
  /// `@rpath/libvulkan.dylib` the dependents' rpaths find it (the Khronos
  /// loader, which a Mac's ANGLE links directly). By the shared library's
  /// name; the macro's `apple_install_name`. Not for a library whose GN
  /// target names one in its own link flags.
  final Map<String, String> installNames;

  /// Assumptions for this file over the generation's (gn_eval's
  /// Assumptions.withValues): what the file's GN reads that is not the same
  /// for every build of it -- the host's cases where its targets differ by
  /// host ([hostOsCases], [angleHosts]), or an argument fixed for the file.
  final Map<String, GnValue> assume;

  /// The GN variable under which a target of the file is reached at all --
  /// or the variables, around `||` -- when neither the file nor the
  /// target's block says so (as [condition] is for a whole file):
  /// shell/platform/common's accessibility bridge, defined outright but
  /// named only by the macOS and Windows shells and compiling for them
  /// alone. The target is evaluated as if inside `if (variable)`, so it is
  /// incompatible elsewhere.
  final Map<String, String> targetConditions;

  /// The file's groups whose `data_deps` are not carried, with the reason
  /// for each: run-time files the Bazel side places another way (ANGLE's
  /// groups over the Vulkan loader, which it opens from beside the
  /// executable, where a suite's flutter_gpu_test_backends puts it) or that
  /// nothing loads. A group that links (a cc_library of its dependencies)
  /// has no words for run-time files of its own, and the converter refuses
  /// to drop them unasked; the reason goes on the generated rule. A group
  /// of files (filesGroups) lists its data_deps as members.
  final Map<String, String> uncarriedDataDeps;
}

/// The Windows port's reach: the GN files whose `is_win` branches the
/// generated files carry, as select()s on `@platforms//os:windows`. Every
/// other file is generated as before the port began, with `is_win` false
/// ([generationAssumptions]): its Windows branches name targets, libraries
/// and outputs the Bazel build does not have yet.
///
/// A file enters when the converter reads it as GN's Windows build does
/// (tool/gn_desc_diff.dart over what a Windows bot recorded of its build)
/// and what it generates for Windows has been built there. When every file
/// has, `is_win` leaves the generation's assumptions, as `is_mac` and
/// `is_ios` did, and this set goes.
const Set<String> windowsPort = <String>{
  // The root file. Its groups are what the builders name: the Windows test
  // builder's ninja target is flutter:unittests, and GN's group has the
  // Windows shell's suites there and none of the Android embedding's. The
  // file is read as GN's Windows build reads it; what the groups name has
  // not all been built on a Windows machine, and is built there first on
  // trial (flutter/build/bazel/ci.md).
  '//flutter',
  '//flutter/assets',
  '//flutter/build/archives',
  '//flutter/common',
  '//flutter/common/graphics',
  '//flutter/display_list',
  '//flutter/display_list/testing',
  '//flutter/flow',
  '//flutter/flutter_vma',
  '//flutter/fml',
  '//flutter/impeller',
  '//flutter/impeller/base',
  '//flutter/impeller/compiler',
  '//flutter/impeller/compiler/shader_lib',
  '//flutter/impeller/compiler/shader_lib/flutter',
  '//flutter/impeller/compiler/shader_lib/impeller',
  '//flutter/impeller/core',
  '//flutter/impeller/display_list',
  '//flutter/impeller/entity',
  '//flutter/impeller/geometry',
  '//flutter/impeller/renderer',
  '//flutter/impeller/renderer/backend',
  '//flutter/impeller/renderer/backend/gles',
  '//flutter/impeller/renderer/backend/vulkan',
  '//flutter/impeller/renderer/testing',
  '//flutter/impeller/runtime_stage',
  '//flutter/impeller/shader_archive',
  '//flutter/impeller/shader_bundle',
  '//flutter/impeller/tessellator',
  '//flutter/impeller/toolkit/interop',
  '//flutter/impeller/typographer',
  '//flutter/impeller/typographer/backends/skia',
  '//flutter/lib/gpu',
  '//flutter/lib/io',
  '//flutter/lib/ui',
  '//flutter/runtime',
  '//flutter/shell/common',
  '//flutter/shell/geometry',
  '//flutter/shell/gpu',
  '//flutter/shell/platform/common',
  '//flutter/shell/platform/common/client_wrapper',
  '//flutter/shell/platform/embedder',
  '//flutter/shell/platform/glfw',
  '//flutter/shell/platform/glfw/client_wrapper',
  '//flutter/shell/platform/windows',
  '//flutter/shell/platform/windows/client_wrapper',
  '//flutter/shell/profiling',
  '//flutter/shell/testing',
  '//flutter/shell/version',
  '//flutter/testing',
  '//flutter/third_party/accessibility',
  '//flutter/third_party/accessibility/ax',
  '//flutter/third_party/accessibility/ax_build',
  '//flutter/third_party/accessibility/base',
  '//flutter/third_party/accessibility/base/numerics',
  '//flutter/third_party/accessibility/gfx',
  '//flutter/third_party/tonic',
  '//flutter/third_party/tonic/tests',
  '//flutter/tools/font_subset',
  '//flutter/txt',
  '//flutter/vulkan',
  '//flutter/vulkan/procs',
};

/// The synced trees the Windows port has reached, each by the GN directory
/// of its root: trees whose repositories are converted when they are
/// fetched (build_defs/repositories), so that no generated file of theirs
/// is checked in. Every GN file of such a tree is read with `is_win` a
/// condition, as the files of [windowsPort] are; a tree enters whole, and
/// on a file's terms.
const Set<String> windowsPortTrees = <String>{
  // Skia's GN files are the engine's (flutter/skia), over Skia's tree.
  '//flutter/skia',
  '//flutter/third_party/expat',
  '//flutter/third_party/flatbuffers',
  '//flutter/third_party/freetype2',
  // GLFW, which Impeller's playground and the interop examples open their
  // windows through: on a Windows host its Win32 backend, and the threads,
  // timer and modules of that host, which the common sources call. Without
  // them nothing that uses the library links there.
  '//flutter/third_party/glfw',
  '//flutter/third_party/harfbuzz',
  '//flutter/third_party/json',
  '//flutter/third_party/libjpeg-turbo',
  '//flutter/third_party/libpng',
  '//flutter/third_party/libwebp',
  '//flutter/third_party/re2',
  '//flutter/third_party/skia',
  // ANGLE, which a Windows suite that renders links statically, with three
  // backends there (Vulkan, the desktop's GL, Direct3D 11), and the Khronos
  // loader its Vulkan backend opens (vulkan-1.dll).
  '//flutter/third_party/angle',
  '//flutter/third_party/swiftshader',
  '//flutter/third_party/vulkan-deps/glslang/src',
  '//flutter/third_party/vulkan-deps/spirv-headers/src',
  '//flutter/third_party/vulkan-deps/spirv-tools/src',
  '//flutter/third_party/vulkan-deps/vulkan-headers/src',
  '//flutter/third_party/vulkan-deps/vulkan-loader/src',
  '//flutter/third_party/vulkan_memory_allocator',
  '//flutter/third_party/wuffs',
  '//third_party/inja',
  '//third_party/shaderc_flutter',
  '//third_party/spirv_cross_flutter',
};

/// Whether the Windows port has reached the GN directory [gnPackage]: a file
/// of [windowsPort], or a directory of a tree of [windowsPortTrees].
bool inWindowsPort(String gnPackage) =>
    windowsPort.contains(gnPackage) ||
    windowsPortTrees.any((String root) => gnPackage == root || gnPackage.startsWith('$root/'));

/// The assumptions the file of a GN directory is evaluated under: the
/// run's, with `is_win` a condition again where the Windows port has
/// reached ([inWindowsPort]), and the file's own ([ConvertedFile.assume]) on
/// top. The conversion of a file and the reading of it for what it hands
/// its dependents (dependency_resolver.dart) both evaluate it so.
Assumptions fileAssumptions(Assumptions assumptions, String gnPackage, ConvertedFile? manifest) {
  final Assumptions reached = inWindowsPort(gnPackage)
      ? assumptions.without(const <String>{'is_win'})
      : assumptions;
  return manifest == null || manifest.assume.isEmpty
      ? reached
      : reached.withValues(manifest.assume);
}

/// What ANGLE's files are evaluated under: ANGLE is the hosts' (the GPU
/// suites' GL implementation), Linux's, a Mac's and Windows' -- its Vulkan
/// backend on all three, the desktop GL backend on Linux and on Windows for
/// x64, the Metal one on a Mac and the Direct3D 11 one on Windows -- with
/// tools/gn's arguments for ANGLE.
const Map<String, GnValue> angleHosts = <String, GnValue>{
  'is_android': GnBoolValue(false),
  'is_ios': GnBoolValue(false),
  // BUILDCONFIG.gn's is_apple (`is_ios || is_mac`) with iOS ruled out.
  'is_apple': GnConditionValue(ConditionVariable('is_mac')),
  // angle.gni's own word for a Universal Windows Platform build
  // (`is_win && target_os == "winuwp"`, or the Windows App SDK): the engine
  // builds for Windows as `target_os = "win"` and no other.
  'angle_is_winuwp': GnBoolValue(false),
  // A host builds ANGLE for its own OS (a cross build that compiles it, the
  // Linux arm64 desktop's, is Linux's too): metal_backend.gni's `target_os
  // == host_os`, under which the Metal backend's shaders are compiled at
  // build time.
  targetOsIsHostOs: GnBoolValue(true),
  // tools/gn's arguments for ANGLE (to_gn_args): nothing beyond the
  // libraries, no X11 or Wayland, no validation layers, the Vulkan trees of
  // vulkan-deps; and no GL backend where the host is a Mac (OpenGL is
  // deprecated there) -- ANGLE being the host's, where the target is one --
  // nor where Windows is built for arm64 (angle.gni's is_win_arm64, `is_win
  // && target_cpu == "arm64"`, one of the terms of its angle_enable_gl:
  // "Currently Windows on Arm doesn't support OpenGL or Vulkan"). The
  // denied conjunction is written as the evaluator reads one in a GN file,
  // by its terms' denials: `!is_win || target_cpu != "arm64"`.
  'angle_enable_gl': GnConditionValue(
    ConditionAnd(<Condition>[
      ConditionNot(ConditionVariable('is_mac')),
      ConditionOr(<Condition>[
        ConditionNot(ConditionVariable('is_win')),
        ConditionComparison('target_cpu', false, 'arm64'),
      ]),
    ]),
  ),
  // ... and a context check on every call where the host is Windows
  // (tools/gn: against crashes there; the engine's ANGLE fork holds
  // ANGLE's global mutex in the EGL entry points under the same flag). The
  // per-context mutex is off with it.
  'angle_force_context_check_every_call': GnConditionValue(ConditionVariable('is_win')),
  'angle_build_all': GnBoolValue(false),
  'angle_enable_commit_id': GnBoolValue(false),
  'angle_enable_libdrm': GnBoolValue(false),
  'angle_enable_vulkan_validation_layers': GnBoolValue(false),
  'angle_has_astc_encoder': GnBoolValue(false),
  'angle_use_wayland': GnBoolValue(false),
  'angle_use_x11': GnBoolValue(false),
  'angle_vulkan_headers_dir': GnStringValue('//flutter/third_party/vulkan-deps/vulkan-headers/src'),
  'angle_vulkan_loader_dir': GnStringValue('//flutter/third_party/vulkan-deps/vulkan-loader/src'),
  'angle_vulkan_tools_dir': GnStringValue('//flutter/third_party/vulkan-deps/vulkan-tools/src'),
  'angle_lunarg_vulkantools_dir': GnStringValue(
    '//flutter/third_party/vulkan-deps/lunarg-vulkantools/src',
  ),
};

/// Why ANGLE's GLES 1 library and the group over its shared libraries are
/// not converted. (libEGL and libGLESv2 are: a Mac's Impeller golden suite
/// loads them.)
const String _angleSharedLibrary =
    'the GLES 1 shared library and the group of the shared libraries for '
    "ANGLE's own tests, which nothing the engine builds loads";

/// Why ANGLE's frame capture is not converted.
const String _angleFrameCapture =
    'frame capture, which the libraries the engine links are built without '
    '(angle_frame_capture_mock)';

/// Why ANGLE's second set of libraries is not converted.
const String _angleSecondaries =
    'the second set of libraries, which only tests of ANGLE itself load';

/// Why the data_deps of ANGLE's groups over the Vulkan loader are not
/// carried.
const String _angleLoaderAtRunTime =
    "the loader, which ANGLE opens from beside the executable: a suite's "
    'flutter_gpu_test_backends puts it there';

/// Why the copy of the Direct3D compiler is not converted.
const String _angleD3dCompiler =
    "a copy of the Windows SDK's d3dcompiler_47.dll into the build directory, where ANGLE's "
    'Direct3D backend opens it to compile a shader: a file of the Visual Studio package and '
    'not of the tree (its path is of visual_studio_version.gni, which runs a script of the '
    'checkout). Nothing lays it beside a binary yet: the suites that render ask ANGLE for '
    "Vulkan on SwiftShader, and the Windows shell's suite, the first to ask for Direct3D, is "
    'tried without it (Windows has a copy among its own files)';

const List<ConvertedFile> convertedFiles = <ConvertedFile>[
  // The root: GN's default target `flutter` (what `ninja` with no target
  // builds, and the builders' `flutter` ninja target) and the `unittests`,
  // `archives` and `dist` groups, over what is converted; the deps with no
  // Bazel counterpart yet are on record below. The configs and everything
  // else the hand-written file had are the appendix.
  ConvertedFile(
    '//flutter',
    skip: <String, String>{
      'config': 'hand-written in the appendix (an include root above the package)',
      'export_dynamic_symbols': 'hand-written in the appendix (linker inputs)',
      'export_dynamic_test_symbols': 'hand-written in the appendix (linker inputs)',
    },
    filesGroups: <String>{'flutter', 'unittests', 'archives', 'dist'},
    unconvertedDeps: <String>[
      // The Dart test fixtures (build/dart/test, a file not converted).
      '//flutter/build/dart/test:gen_dartcli_call',
      '//flutter/build/dart/test:gen_executable_call',
    ],
    appendix: r'''
load("@host_platform//:host.bzl", "ENGINE_PACKAGE_CONFIG")
load("@rules_cc//cc:defs.bzl", "cc_library")
load("//build_defs/testing:checkout_script_test.bzl", "checkout_script_test")
load("//build_defs/dist:everything.bzl", "everything_assemble", "everything_contents", "everything_files", "everything_trees")
load("//build_defs/dist:local_engine.bzl", "local_engine")
load("//build_defs/gn:gn_action.bzl", "gn_copy")

# config("config"), config("export_dynamic_symbols") and
# config("export_dynamic_test_symbols") of BUILD.gn, by hand: the first is the
# two include roots engine code is written against (engine/src and this
# directory), which the converter's `includes` cannot say for a directory
# above the package; the other two carry linker inputs that the converter's
# configs do not yet. Every engine library depends on :config.

# config("config") in BUILD.gn: the two include roots engine code is written
# against -- engine/src ("flutter/fml/...") and this directory
# ("impeller/...", "fml/..."). Every engine library depends on it; the
# accompanying -Wunreachable-code is in FLUTTER_COPTS (build_defs/cc/copts.bzl),
# since compiler flags do not propagate through dependencies.
cc_library(
    name = "config",
    includes = ["."],
    visibility = ["//visibility:public"],
    deps = ["//engine/src:include_root"],
)

# copy("gen_snapshot") in BUILD.gn, a Windows host's alone (`host_os ==
# "win"`, which this file's conversion reads as false): the host's
# gen_snapshot for the target, laid at gen_snapshot/gen_snapshot.exe of the
# build directory, where a Windows host's archives take it from
# (build/archives: windows_flutter and archive_win_gen_snapshot) and which
# the builders' `gen_snapshot` ninja target names. The program is the
# wrapped Dart build's.
gn_copy(
    name = "gen_snapshot",
    srcs = ["//engine/src/flutter/build/bazel/dart_wrap:gen_snapshot_host"],
    outputs = ["$root_out_dir/gen_snapshot/gen_snapshot.exe"],
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    visibility = ["//visibility:public"],
)

# The engine's Dart package configuration, which `gclient sync` writes (the
# pub_get_offline hook) and GN's Dart compiles read (--packages). What the
# frontend server resolves `package:` imports through; the fixtures compiled
# so far import none, so nothing it points at is declared. The checkout's
# .dart_tool/package_config.json, or, in a checkout that was never synced,
# the same resolution over fetched packages (@host_platform says which:
# build_defs/repositories/engine_packages.bzl).
filegroup(
    name = "package_config",
    srcs = [ENGINE_PACKAGE_CONFIG],
    visibility = ["//visibility:public"],
)

# config("export_dynamic_symbols") in BUILD.gn: the symbols a test binary
# keeps in its dynamic symbol table, for the Dart VM to resolve at runtime
# (the snapshot symbols, dart:ffi's lookups). GNU --dynamic-list where GN
# gives it, on Linux and Fuchsia; the macOS linker's exported symbols list
# on a Mac; nothing elsewhere, as in GN -- Windows' linker has no such
# argument and says so of every link that is given one. The files are
# //flutter/common's. Link flags alone: only a target that links depends on
# this library, where GN gives it the config (configEffects).
cc_library(
    name = "export_dynamic_symbols",
    additional_linker_inputs = select({
        "@platforms//os:fuchsia": ["//engine/src/flutter/common:exported_symbols.sym"],
        "@platforms//os:linux": ["//engine/src/flutter/common:exported_symbols.sym"],
        "@platforms//os:macos": ["//engine/src/flutter/common:exported_symbols_mac.sym"],
        "//conditions:default": [],
    }),
    linkopts = select({
        "@platforms//os:fuchsia": [
            "-Wl,--dynamic-list=$(execpath //engine/src/flutter/common:exported_symbols.sym)",
        ],
        "@platforms//os:linux": [
            "-Wl,--dynamic-list=$(execpath //engine/src/flutter/common:exported_symbols.sym)",
        ],
        "@platforms//os:macos": [
            "-Xlinker",
            "-exported_symbols_list",
            "-Xlinker",
            "$(execpath //engine/src/flutter/common:exported_symbols_mac.sym)",
        ],
        "//conditions:default": [],
    }),
    visibility = ["//visibility:public"],
)

# config("export_dynamic_test_symbols") in BUILD.gn: the list above plus the
# symbol flutter_tester exposes to its Dart tests.
cc_library(
    name = "export_dynamic_test_symbols",
    additional_linker_inputs = select({
        "@platforms//os:fuchsia": ["//engine/src/flutter/common:exported_test_symbols.sym"],
        "@platforms//os:linux": ["//engine/src/flutter/common:exported_test_symbols.sym"],
        "@platforms//os:macos": ["//engine/src/flutter/common:exported_test_symbols_mac.sym"],
        "//conditions:default": [],
    }),
    linkopts = select({
        "@platforms//os:fuchsia": [
            "-Wl,--dynamic-list=$(execpath //engine/src/flutter/common:exported_test_symbols.sym)",
        ],
        "@platforms//os:linux": [
            "-Wl,--dynamic-list=$(execpath //engine/src/flutter/common:exported_test_symbols.sym)",
        ],
        "@platforms//os:macos": [
            "-Xlinker",
            "-exported_symbols_list",
            "-Xlinker",
            "$(execpath //engine/src/flutter/common:exported_test_symbols_mac.sym)",
        ],
        "//conditions:default": [],
    }),
    visibility = ["//visibility:public"],
)

# What the tests of the engine's Dart tools read from directories of this
# package (testing/run_tests.py --type dart-host; the tests themselves are
# dart_package_test targets in the packages' own directories, see the suite
# below): .ci.yaml (engine_build_configs, engine_tool; the builder
# configurations are //engine/src/flutter/ci's) and bin/et (engine_tool's
# entry-point test). The web engine's sources are //engine/src/flutter/lib/web_ui's;
# its tests' Skia Gold client reads the release version file.
exports_files([
    ".ci.yaml",
    ".engine-release.version",
])

# The embedder examples' directory, which flutter_tools' create_test creates a
# project in (the SDK facsimile its tests run from needs the directory to
# exist; packages/flutter_tools/BUILD.bazel).
exports_files(["examples/glfw/README.md"])

filegroup(
    name = "et_entry_points",
    srcs = glob(["bin/et*"]),
    visibility = ["//visibility:public"],
)

# The scripts of tools/ that actions of other packages run (the Android
# embedding's: shell/platform/android/BUILD.gn's gen_android_build_config_java
# and check_imports). A script of a package's own directory needs no export.
exports_files([
    "tools/android_illegal_imports.py",
    "tools/androidx/files.json",
    "tools/androidx/generate_pom_file.py",
    "tools/gen_android_buildconfig.py",
    "tools/javadoc/android_reference",
    "tools/javadoc/gen_javadoc.py",
])

# ci/host_debug_unopt's "Tests of tools/gn" (linux_unopt.json): `python3
# flutter/tools/gn_test.py`, the unit tests of tools/gn -- its argument
# parsing and the GN arguments it writes -- run from tools/ as the step runs
# them (the script loads `gn` from its own directory). In the checkout
# itself: to_gn_args() asks git for the engine's, Skia's and Dart's
# revisions and runs the content-aware hash, which no view has. tools/ has
# no package of its own: the root package's files, a test of this file.
checkout_script_test(
    name = "gn_test",
    srcs = [
        "tools/gn",
        "tools/gn_test.py",
    ],
    # tools/gn looks the Apple SDKs up under prebuilts/SDKs unless it runs
    # on a LUCI bot, where the step runs; a Linux checkout has none.
    env = {"LUCI_CONTEXT": "bazel"},
    in_checkout = True,
    script = "tools/gn_test.py",
)

# run_tests.py --type dart-host: `dart test` in each Dart package of
# build_dart_host_test_list, as dart_package_test runs it
# (build_defs/dart/package_test.bzl). Thirteen packages there, eleven here:
# ci's tests format files they write into the checkout and add to the git
# index (format_test.dart), and clang_tidy's read a GN build directory's
# compile_commands.json; both run with `dart test` in the checkout, not from
# a build (ci/BUILD.bazel and tools/clang_tidy/BUILD.bazel say so).
test_suite(
    name = "dart_host_tests",
    tests = [
        "//engine/src/flutter/flutter_frontend_server:tests",
        "//engine/src/flutter/testing/skia_gold_client:tests",
        "//engine/src/flutter/tools/api_check:tests",
        "//engine/src/flutter/tools/bazel_tools:tests",
        "//engine/src/flutter/tools/build_bucket_golden_scraper:tests",
        "//engine/src/flutter/tools/engine_tool:tests",
        "//engine/src/flutter/tools/githooks:tests",
        "//engine/src/flutter/tools/header_guard_check:tests",
        "//engine/src/flutter/tools/pkg/engine_build_configs:tests",
        "//engine/src/flutter/tools/pkg/engine_repo_tools:tests",
        "//engine/src/flutter/tools/pkg/git_repo_tools:tests",
    ],
)

# run_tests.py --type benchmarks (run_engine_benchmarks; CI's host_release_test
# alone asks for it): the six benchmark executables it runs, each with ICU's
# data file (the converter's benchmarkRuns). They are tests tagged `manual`,
# as is this suite, so a wildcard run leaves them out as every other builder
# does; `bazel test //engine/src/flutter:benchmarks` is the type -- less its
# Dart test (run_benchmark_tests: testing/benchmark/test/parse_and_send_test
# .dart), which reads the checkout's git log and stays with `dart` there.
test_suite(
    name = "benchmarks",
    tags = ["manual"],
    tests = [
        "//engine/src/flutter/display_list:display_list_builder_benchmarks",
        "//engine/src/flutter/fml:fml_benchmarks",
        "//engine/src/flutter/impeller/geometry:geometry_benchmarks",
        "//engine/src/flutter/lib/ui:ui_benchmarks",
        "//engine/src/flutter/shell/common:shell_benchmarks",
        "//engine/src/flutter/txt:txt_benchmarks",
    ],
)

# The benchmark executables host_release_test builds (its target list): the
# six above and the four nobody runs. Through this filegroup a wildcard build
# compiles them all, as GN's does, manual tags notwithstanding.
filegroup(
    name = "benchmark_binaries",
    testonly = True,
    srcs = [
        "//engine/src/flutter/display_list:display_list_benchmarks",
        "//engine/src/flutter/display_list:display_list_builder_benchmarks",
        "//engine/src/flutter/display_list:display_list_region_benchmarks",
        "//engine/src/flutter/display_list:display_list_transform_benchmarks",
        "//engine/src/flutter/display_list:primitive_rendering_benchmarks",
        "//engine/src/flutter/fml:fml_benchmarks",
        "//engine/src/flutter/impeller/geometry:geometry_benchmarks",
        "//engine/src/flutter/lib/ui:ui_benchmarks",
        "//engine/src/flutter/shell/common:shell_benchmarks",
        "//engine/src/flutter/txt:txt_benchmarks",
    ],
)

# What the flutter tool reads from a developer's build, where Bazel built
# it: `local_engine` writes local_engine.json beside the files
# (build_defs/dist/local_engine.bzl), a map from each
# GN path the tool reads to Bazel's file, and `--local-engine` /
# `--local-engine-host` take the directory holding it -- the Gradle plugin
# and the desktop CMake re-entry included. For a Linux host build:
# flutter_tester, gen_snapshot, icudtl.dat, impellerc and its libraries,
# font-subset, the GTK library and headers, the Dart SDK, the patched SDK,
# the core snapshot under gen/flutter/lib/snapshot/, the frontend server
# under gen/, the sky_engine package under gen/dart-pkg/ (assembled as one
# directory, as package:sky_engine's root, and so is impellerc's
# shader_lib, which the tool passes whole as --include), the embedder
# library with its header. For an Android build (the developer's android_*
# configurations, whose GN build is ninja's default target -- the root group
# `flutter`, which engine/src's //:default depends on): what that group
# lays -- libflutter.so and its lib.stripped/ copy, the host gen_snapshot
# under clang_x64/, the embedding's jars and poms (which the Gradle plugin
# resolves through the manifest), the Android archives and the javadoc under
# zip_archives/, ICU's data file for the target. The Maven tree and the
# dist archives are the builders' targets, not the default's, as under GN.
# A build's directory is named after its platform and runtime mode
# (bazel-out/android_arm64_debug-opt/, linux_x64_debug-opt/; the root
# .bazelrc's --experimental_platform_in_output_dir over the per-mode
# platforms of build_defs/config/platforms.bzl), so that a cross build, the
# host build it pairs with, and the other modes of either are all on disk:
#
#   bazel build //engine/src/flutter:local_engine
#   flutter test --local-engine=$PWD/engine/src/out/bazel-bin/engine/src/flutter \
#       --local-engine-host=$PWD/engine/src/out/bazel-bin/engine/src/flutter
#   bazel build --config=android_debug_arm64 //engine/src/flutter:local_engine
#   bazel build --config=host_debug //engine/src/flutter:local_engine
#   flutter build apk --local-engine=$PWD/engine/src/out/bazel-out/android_arm64_debug-opt/bin/engine/src/flutter \
#       --local-engine-host=$PWD/engine/src/out/bazel-out/linux_x64_debug-opt/bin/engine/src/flutter
#   bazel build --config=host_debug_unopt_arm64 //engine/src/flutter:local_engine      (on a Mac)
#   bazel build --config=ios_debug_unopt_sim_arm64 //engine/src/flutter:local_engine
#   flutter build ios --simulator --debug \
#       --local-engine=$PWD/engine/src/out/bazel-out/ios_sim_arm64_debug-dbg/bin/engine/src/flutter \
#       --local-engine-host=$PWD/engine/src/out/bazel-out/macos_arm64_debug-dbg/bin/engine/src/flutter
#
# Not here: GN's own bookkeeping -- args.gn (nothing in the tree reads it:
# testing/run_tests.py defines an is_asan() over it that nothing calls; a
# GN marker in a Bazel tree would only mislead gn and ninja),
# compile_commands.json (tools/gn_to_bazel/tool/compile_commands.py writes
# it on demand, `et lint --backend bazel` runs that) and ninja's .d files.
# The web SDK is the wasm builds' (ci/builders:wasm_release and the rest),
# not the host build directory's, as under GN. The builders' own targets --
# what each CI build of ci/builders/{linux,mac}_*.json builds, into its
# --target-dir, under its `--config` (an `install` into GN's layout, which
# the recipes read) -- are generated into ci/builders/BUILD.bazel.
# What the directory holds is GN's default target, everything, as
# build_defs/dist/everything.bzl spells it by platform -- the same
# contents, files and trees an install of a CI build that names no ninja
# target lays out (ci/builders/BUILD.bazel) -- and the host build's
# directories assembled for the tool to read as directories.
local_engine(
    name = "local_engine",
    # The root group is testonly (GN's `testonly = true`).
    testonly = True,
    assemble = everything_assemble(),
    contents = everything_contents(),
    files = everything_files(),
    trees = everything_trees(),
)
''',
  ),
  // GN's config("flutter_config") is feature_defines_list, which copts.bzl
  // keeps as FLUTTER_FEATURE_DEFINES over the flags below: the Bazel side
  // of config.gni's arguments, which no GN file declares as targets.
  ConvertedFile(
    '//flutter/common',
    appendix: r'''
load("@bazel_skylib//lib:selects.bzl", "selects")
load("@bazel_skylib//rules:common_settings.bzl", "bool_flag", "string_flag")

# GN's `flutter_runtime_mode` argument. Orthogonal to Bazel's compilation
# mode, exactly as in GN: host_debug_unopt is `-c dbg`, host_debug is
# `-c opt`, and host_release is `-c opt --//engine/src/flutter/common:runtime_mode=release`.
string_flag(
    name = "runtime_mode",
    build_setting_default = "debug",
    values = [
        "debug",
        "profile",
        "release",
        "jit_release",
    ],
)

[
    config_setting(
        name = "runtime_mode_" + mode,
        flag_values = {":runtime_mode": mode},
    )
    for mode in [
        "debug",
        "profile",
        "release",
        "jit_release",
    ]
]

# The complements, for `flutter_runtime_mode != "<mode>"` inside a
# conjunction (the Android archives' directory, zip_bundle.gni's
# android_zip_archive_dir): any of the other three.
[
    selects.config_setting_group(
        name = "not_runtime_mode_" + mode,
        match_any = [
            ":runtime_mode_" + other
            for other in [
                "debug",
                "profile",
                "release",
                "jit_release",
            ]
            if other != mode
        ],
    )
    for mode in [
        "debug",
        "profile",
        "release",
        "jit_release",
    ]
]

# GN's `slimpeller` argument: build without the Skia-backed rendering paths.
# tools/gn sets it for every iOS build (`target_os == 'ios' or --slimpeller`),
# and turns Skia's Ganesh backend off with it (bazel_mapping.dart's
# skia_enable_ganesh): the setting holds on iOS whatever the flag says, and
# elsewhere where the flag is given.
bool_flag(
    name = "slimpeller",
    build_setting_default = False,
)

config_setting(
    name = "slimpeller_flag",
    flag_values = {":slimpeller": "True"},
)

selects.config_setting_group(
    name = "slimpeller_enabled",
    match_any = [
        ":slimpeller_flag",
        "@platforms//os:ios",
    ],
)

# Its complement, for the denied term of a conjunction (Skia's Vulkan
# sources under `skia_enable_ganesh && skia_use_vulkan`): the flag off, and
# not iOS.
config_setting(
    name = "slimpeller_flag_off",
    flag_values = {":slimpeller": "False"},
)

selects.config_setting_group(
    name = "slimpeller_disabled",
    match_all = [
        ":slimpeller_flag_off",
        "//engine/src/flutter/build/bazel:not_ios",
    ],
)

# GN's enable_backtrace, as tools/gn sets it (--backtrace, which every
# builder leaves on): the host's own build or a desktop target -- Linux,
# macOS, Windows -- and iOS in debug mode; off elsewhere, which is where
# fml compiles backtrace_stub.cc.
selects.config_setting_group(
    name = "backtrace_enabled",
    match_any = [
        "@platforms//os:linux",
        "@platforms//os:macos",
        "@platforms//os:windows",
        ":ios_debug",
    ],
)

selects.config_setting_group(
    name = "ios_debug",
    match_all = [
        "@platforms//os:ios",
        ":runtime_mode_debug",
    ],
)

# Its complement, for the denied term of a disjunction (fml's
# `!enable_backtrace || is_wasm`, the stub's branch).
selects.config_setting_group(
    name = "backtrace_disabled",
    match_any = [
        "@platforms//os:android",
        "@platforms//os:emscripten",
        "@platforms//os:fuchsia",
        "@platforms//os:qnx",
        ":ios_not_debug",
    ],
)

selects.config_setting_group(
    name = "ios_not_debug",
    match_all = [
        "@platforms//os:ios",
        ":runtime_mode_not_debug",
    ],
)

selects.config_setting_group(
    name = "runtime_mode_not_debug",
    match_any = [
        ":runtime_mode_jit_release",
        ":runtime_mode_profile",
        ":runtime_mode_release",
    ],
)

# GN's build_engine_artifacts (config.gni's formula over
# flutter_build_engine_artifacts, which tools/gn leaves true: the host's own
# build or a Linux, macOS or Windows target, never Android): where the
# host-side development artifacts -- the archives, font-subset -- are
# built. The formula's 32-bit Linux arm exclusion has no CPU constraint
# here yet.
selects.config_setting_group(
    name = "engine_artifacts",
    match_any = [
        "@platforms//os:linux",
        "@platforms//os:macos",
        "@platforms//os:windows",
    ],
)

# GN's full_target_platform_name (config.gni: `<target_platform_name>-<target_cpu>`,
# mac spelled darwin and win windows), the pairs tools/gn builds, each the
# group of its OS and CPU constraints: the archives' and font-subset's
# paths are spelled out per pair (one select() case each), so a string
# such as "$full_target_platform_name/font-subset.zip" needs no string
# arithmetic in Starlark.
_TARGET_PLATFORMS = {
    "android-arm": [
        "@platforms//os:android",
        "@platforms//cpu:armv7",
    ],
    "android-arm64": [
        "@platforms//os:android",
        "@platforms//cpu:aarch64",
    ],
    "android-riscv64": [
        "@platforms//os:android",
        "@platforms//cpu:riscv64",
    ],
    "android-x64": [
        "@platforms//os:android",
        "@platforms//cpu:x86_64",
    ],
    "android-x86": [
        "@platforms//os:android",
        "@platforms//cpu:x86_32",
    ],
    "darwin-arm64": [
        "@platforms//os:macos",
        "@platforms//cpu:aarch64",
    ],
    "darwin-x64": [
        "@platforms//os:macos",
        "@platforms//cpu:x86_64",
    ],
    "fuchsia-arm64": [
        "@platforms//os:fuchsia",
        "@platforms//cpu:aarch64",
    ],
    "fuchsia-x64": [
        "@platforms//os:fuchsia",
        "@platforms//cpu:x86_64",
    ],
    "ios-arm64": [
        "@platforms//os:ios",
        "@platforms//cpu:aarch64",
    ],
    "ios-x64": [
        "@platforms//os:ios",
        "@platforms//cpu:x86_64",
    ],
    "linux-arm64": [
        "@platforms//os:linux",
        "@platforms//cpu:aarch64",
    ],
    "linux-x64": [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
    "wasm-wasm": [
        "@platforms//os:emscripten",
        "@platforms//cpu:wasm32",
    ],
    "windows-arm64": [
        "@platforms//os:windows",
        "@platforms//cpu:aarch64",
    ],
    "windows-x64": [
        "@platforms//os:windows",
        "@platforms//cpu:x86_64",
    ],
}

[
    selects.config_setting_group(
        name = "platform_" + name.replace("-", "_"),
        match_all = constraints,
    )
    for name, constraints in _TARGET_PLATFORMS.items()
]

# config("export_dynamic_symbols") and config("export_dynamic_test_symbols")
# in //flutter/BUILD.gn read these.
exports_files([
    "exported_symbols.sym",
    "exported_symbols_mac.sym",
    "exported_test_symbols.sym",
    "exported_test_symbols_mac.sym",
])
''',
  ),
  // fml's trace_event.h includes the Dart timeline API's header. GN's web
  // build has no dependency for it (fml/BUILD.gn: the Dart runtime's build
  // files cannot be loaded for target_os == "wasm") and finds the header
  // through the source root; Bazel's headers-only @dart//:dart_api_headers
  // loads anywhere, so it is listed in every configuration.
  ConvertedFile(
    '//flutter/fml',
    implicitDeps: <String>['@dart//:dart_api_headers'],
    // On Windows, fml's headers (unique_fd.h, native_library.h,
    // memory/thread_checker.h, the message loop's) and two of its sources
    // include platform/win/windows_shim.h, which no GN target lists: GN's
    // check passes over a file nothing owns, a sandboxed compile must be
    // given it.
    extraSourcesWhen: <String, Map<String, List<String>>>{
      'fml': <String, List<String>>{
        'is_win': <String>['platform/win/windows_shim.h'],
      },
    },
    appendix: '''
# A Windows header the accessibility tests include on every platform
# (third_party/accessibility's accessibility_unittests lists it), which only
# the Windows build's string_conversion declares.
exports_files(["platform/win/wstring_conversion.h"])
''',
  ),
  // The web build's wasm toolchains as platforms carrying their arguments as
  // flags (skwasm's two, CanvasKit's three), and the copies that place each
  // module's outputs in the web SDK's directory (flutter_web_sdk/canvaskit),
  // each naming the toolchain its module is built in.
  ConvertedFile('//flutter/third_party/canvaskit'),
  // The client ICU's bidi library: a few of ICU's source/common files under
  // Skia's own library suffix, which skunicode links where
  // skia_use_client_icu holds (the skwasm and wimp variants).
  ConvertedFile('//flutter/third_party/canvaskit/icu_bidi'),
  // skwasm, the web engine's rendering module: three wasm_lib variants over
  // display_list, Skia's paragraph and unicode modules, and Skia or
  // Impeller -- wasm_module rules, each built for its toolchain's platform.
  ConvertedFile('//flutter/skwasm'),
  // The benchmark library (google/benchmark through @benchmark) and the
  // engine's wrapper of it, for the benchmark executables run_tests.py
  // --type benchmarks runs (benchmarkRuns).
  ConvertedFile('//flutter/benchmarking'),
  // path_ops, the SDK's path operations library (a shared library over
  // Skia that artifacts.zip ships).
  ConvertedFile('//flutter/tools/path_ops'),
  // The sky_engine package (the local engine's gen/dart-pkg/sky_engine,
  // which the flutter tool lists as a build input and the analyzer reads
  // dart:ui and the core libraries from): copies of the Dart SDK's library
  // sources and dart:ui's, dart:ui_web rewritten by web_sdk's sdk_rewriter,
  // the embedder specification, and the package assembled by dart_pkg.py.
  ConvertedFile(
    '//flutter/sky/packages/sky_engine',
    appendix: '''
load("//build_defs/dist:local_engine.bzl", "assembled_directory")

# The package as the SDK cache holds it (bin/cache/pkg/sky_engine): one
# directory of what the targets above place under gen/dart-pkg/sky_engine,
# for a test that runs the real pub or the analyzer on a project of its own
# (a dart_test's cache_files lays it there, where pub looks for the SDK's
# packages and the analyzer for dart:ui).
assembled_directory(
    name = "package",
    contents = [":sky_engine"],
    prefix = "gen/dart-pkg/sky_engine",
)
''',
  ),
  // The web SDK's Dart side (build_defs/web/web_sdk.bzl): the seven libraries
  // sdk_rewriter rewrites into flutter_web_sdk/lib, libraries.json beside
  // them, the three platform kernels and the two DDC compilations of the
  // SDK -- the file's own templates over the prebuilt SDK's kernel_worker
  // and dartdevc, mapped to rules reading the tree web_sdk_root stages
  // (the appendix), and the archive: zip_bundle_from_file over everything
  // the tree holds, the modules included, which is one build_directory_tree
  // over the bundle's deps.
  ConvertedFile(
    '//flutter/web_sdk',
    appendix: '''
load("//build_defs/config:configuration.bzl", "in_configuration")
load("//build_defs/dist:local_engine.bzl", "bundle_directory")
load("//build_defs/web:web_sdk.bzl", "WEB_ENGINE_LIBRARIES", "web_sdk_root")

exports_files(["sdk_rewriter.dart"])

# The flutter_web_sdk tree the compilers above read, staged beside the
# prebuilt SDK (BUILD.gn's web_engine_libraries; web_sdk.bzl).
web_sdk_root(
    name = "flutter_web_sdk_root",
    libraries = WEB_ENGINE_LIBRARIES,
)

# The web SDK as the flutter tool's cache lays it (bin/cache/flutter_web_sdk:
# flutter-web-sdk.zip unpacked), for the tests' SDK facsimile (a dart_test's
# cache_files): the archive built as the web builder builds it, under the
# release mode and the Emscripten platform (in_configuration).
in_configuration(
    name = "flutter_web_sdk_archive_release",
    platform = "//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten",
    runtime_mode = "release",
    target = ":flutter_web_sdk_archive",
)

bundle_directory(
    name = "web_sdk_directory",
    bundles = [":flutter_web_sdk_archive_release"],
)

# The two Dart packages of this directory the web engine's unit tests and
# felt reach (lib/web_ui's pubspec: web_engine_tester, the test harness's
# host page and golden matcher; web_test_utils, the image comparison), each
# as a pub package: its pubspec and library, for a pub_package_config.
filegroup(
    name = "web_engine_tester_package",
    srcs = ["web_engine_tester/pubspec.yaml"] + glob(["web_engine_tester/lib/**"]),
    visibility = ["//engine/src/flutter/lib/web_ui:__pkg__"],
)

filegroup(
    name = "web_test_utils_package",
    srcs = ["web_test_utils/pubspec.yaml"] + glob(["web_test_utils/lib/**"]),
    visibility = ["//engine/src/flutter/lib/web_ui:__pkg__"],
)

# The test harness's host page -- its static files, and host.dart for the
# dart2js compile the web engine's tests lay beside them (web_ui_tests.bzl).
filegroup(
    name = "web_engine_tester_host_files",
    srcs = [
        "web_engine_tester/lib/static/favicon.ico",
        "web_engine_tester/lib/static/host.css",
        "web_engine_tester/lib/static/index.html",
    ],
    visibility = ["//engine/src/flutter/lib/web_ui:__pkg__"],
)

exports_files(
    ["web_engine_tester/lib/static/host.dart"],
    visibility = ["//engine/src/flutter/lib/web_ui:__pkg__"],
)
''',
  ),
  // flutter.js, the web SDK's loader: its sources copied under
  // flutter_web_sdk/flutter_js and bundled by esbuild (build/esbuild).
  ConvertedFile('//flutter/lib/web_ui/flutter_js'),
  // The archives a host build uploads: artifacts.zip, the
  // patched SDK's, the prebuilt Dart SDK's, the embedder's. The
  // entitlement lists are the macOS signing step's.
  ConvertedFile(
    '//flutter/build/archives',
    // The macOS archives (darwin-<cpu>/artifacts.zip, dart-sdk-darwin-<cpu>.zip
    // with their entitlements lists -- generated_files over the tools'
    // metadata, walked at conversion time -- and the rest) are the Mac's
    // branches of this file; `host_os == "mac"` is the host's setting
    // (hostOsCases: the .dylib names of the host's libraries).
    assume: windowsHostOsCases,
    appendix: '''
load("@engine_version//:version.bzl", "ENGINE_REALM", "ENGINE_VERSION")
load("//build_defs/android:build_tools.bzl", "android_engine_artifacts")
load("//build_defs/config:configuration.bzl", "in_configuration")
load("//build_defs/dist:local_engine.bzl", "archive_checksum", "bundle_directory")
load("//build_defs/dist:universal.bzl", "apple_universal")
load("//build_defs/dist:zip_bundle.bzl", "zip_bundle")

# The GN file, for the wrapped GN builds that read //flutter/build
# (//engine/src/flutter/build:gn_files; a glob does not enter a package).
filegroup(
    name = "gn_files",
    srcs = ["BUILD.gn"],
    visibility = ["//engine/src/flutter/build:__pkg__"],
)

# The host's development artifacts unpacked as the flutter tool's cache lays
# them, for the tests' SDK facsimile (a dart_test's cache_files; what
# `flutter precache` downloads for the host): bin/cache/artifacts/engine/<host>
# is artifacts.zip and font-subset.zip unpacked together -- and the debug
# desktop embedding's archives, which `flutter precache --linux|--macos`
# adds: on Linux the GTK shell's, on a Mac the universal framework's and
# gen_snapshots' below -- <host>-profile and <host>-release the other
# modes' (gen_snapshot and the embedding, built under that mode's
# configuration: in_configuration), common/ the patched SDK's debug and
# product archives. The directories exist for the Linux and Mac hosts;
# elsewhere they are incompatible rather than failing the
# package's analysis.
bundle_directory(
    name = "host_engine_directory",
    bundles = [
        ":artifacts",
        "//engine/src/flutter/tools/font_subset:font_subset",
    ] + select({
        "@platforms//os:linux": ["//engine/src/flutter/shell/platform/linux:flutter_gtk"],
        "@platforms//os:macos": [
            ":macos_framework",
            ":macos_gen_snapshot",
        ],
        "//conditions:default": [],
    }),
    files = select({
        "@platforms//os:macos": {":macos_framework_checksum": "framework.zip.checksum.json"},
        "//conditions:default": {},
    }),
    target_compatible_with = select({
        "@platforms//os:linux": [],
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

# The recipe's other Mac archives, which the cache unpacks into the same
# darwin-x64* directories: framework.zip (FlutterMacOS.xcframework) and
# gen_snapshot.zip (gen_snapshot_arm64 and gen_snapshot_x64) are the Mac
# builders' generators, not GN targets (ci/builders/mac_host_engine.json:
# create_macos_framework.py lipos an arm64 and an x64 build's frameworks
# into one xcframework -- with its dSYM, stripped, in release --,
# create_macos_gen_snapshots.py gathers the two builds' universal
# gen_snapshots). Here each is one target over both builds
# (//build_defs/dist:universal.bzl: a split transition, in the current
# runtime mode, the recipe's script over them) and the archive the recipe
# uploads, under darwin-x64[-<mode>] -- the recipe's name for the universal
# artifacts whatever the Mac ("until darwin artifacts are universal and
# moved out of darwin-x64", artifacts.dart).
#
# In profile each build also lays VMService.framework, the VM service
# isolate's AOT dylib as a framework (the shells' vmservice targets), which
# the scripts take when the build directories have it:
# create_macos_framework.py lipos the two into one beside the xcframework,
# create_ios_framework.py copies the device build's; the archives ship it,
# and the cache unpacks it as darwin-x64-profile/ and ios-profile/
# VMService.framework (Artifact.vmserviceFramework).
_VM_SERVICE_FRAMEWORK = select({
    "//engine/src/flutter/common:runtime_mode_profile": ["VMService.framework"],
    "//conditions:default": [],
})

apple_universal(
    name = "universal_macos_framework",
    args = [
        "--dst",
        "{dst}",
        "--arm64-out-dir",
        "{build:arm64}",
        "--x64-out-dir",
        "{build:x64}",
    ] + select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "--dsym",
            "--strip",
        ],
        "//conditions:default": [],
    }),
    builds = {
        "arm64": "macos_arm64",
        "x64": "macos_x64",
    },
    directories = ["FlutterMacOS.xcframework"] + _VM_SERVICE_FRAMEWORK,
    script = "//engine/src/flutter/sky:tools/create_macos_framework.py",
    script_deps = [
        "//engine/src/flutter/sky:tools/create_xcframework.py",
        "//engine/src/flutter/sky:tools/sky_utils.py",
    ],
    stage = ["FlutterMacOS.framework"] + _VM_SERVICE_FRAMEWORK,
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    deps = ["//engine/src/flutter/shell/platform/darwin/macos:universal_flutter_framework"],
)

apple_universal(
    name = "universal_macos_gen_snapshots",
    args = [
        "--dst",
        "{dst}",
        "--arm64-path",
        "{build:arm64}/universal/gen_snapshot_arm64",
        "--x64-path",
        "{build:x64}/universal/gen_snapshot_x64",
    ],
    builds = {
        "arm64": "macos_arm64",
        "x64": "macos_x64",
    },
    files = [
        "gen_snapshot_arm64",
        "gen_snapshot_x64",
    ],
    script = "//engine/src/flutter/sky:tools/create_macos_gen_snapshots.py",
    stage = ["universal"],
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    deps = ["//engine/src/flutter/lib/snapshot:create_macos_gen_snapshots"],
)

_MAC_DIRECTORY = {
    "debug": "darwin-x64",
    "profile": "darwin-x64-profile",
    "release": "darwin-x64-release",
    "jit_release": "darwin-x64-jit_release",
}

zip_bundle(
    name = "macos_framework",
    files = {"FlutterMacOS.xcframework": ":universal_macos_framework"} | select({
        "//engine/src/flutter/common:runtime_mode_profile": {"VMService.framework": ":universal_macos_framework"},
        "//conditions:default": {},
    }),
    output = select({
        "//engine/src/flutter/common:runtime_mode_" + mode: directory + "/framework.zip"
        for mode, directory in _MAC_DIRECTORY.items()
    }),
    # In profile the target has two directories: each entry by its place.
    sources = select({
        "//engine/src/flutter/common:runtime_mode_profile": {
            "FlutterMacOS.xcframework": "universal_macos_framework/FlutterMacOS.xcframework",
            "VMService.framework": "universal_macos_framework/VMService.framework",
        },
        "//conditions:default": {},
    }),
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

zip_bundle(
    name = "macos_gen_snapshot",
    files = {
        "gen_snapshot_arm64": ":universal_macos_gen_snapshots",
        "gen_snapshot_x64": ":universal_macos_gen_snapshots",
    },
    output = select({
        "//engine/src/flutter/common:runtime_mode_" + mode: directory + "/gen_snapshot.zip"
        for mode, directory in _MAC_DIRECTORY.items()
    }),
    sources = {
        "gen_snapshot_arm64": "universal_macos_gen_snapshots/gen_snapshot_arm64",
        "gen_snapshot_x64": "universal_macos_gen_snapshots/gen_snapshot_x64",
    },
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

[
    in_configuration(
        name = "%s_%s" % (bundle, mode),
        runtime_mode = mode,
        target = ":" + bundle,
        target_compatible_with = ["@platforms//os:macos"],
    )
    for bundle in [
        "macos_framework",
        "macos_gen_snapshot",
    ]
    for mode in [
        "profile",
        "release",
    ]
]

# The iOS counterpart: ios[-<mode>]/artifacts.zip is the Mac iOS builders'
# generator (ci/builders/mac_ios_engine.json: create_ios_framework.py over
# the device build of the mode and the two simulator builds -- the debug
# ones whatever the mode --, the simulators' Flutter.framework lipo'd, the
# xcframework over the device's and the simulator's, the extension-safe pair
# the same (under Bazel the same builds: no GN file reads
# darwin_extension_safe, build/bazel/README.md), the device build's
# universal gen_snapshot_arm64; dSYM and stripped in release), unpacked by
# `flutter precache --ios` as artifacts/engine/ios[-<mode>]. One target
# over the three builds, and the archive; the directories for the
# facsimile on a Mac host (the apple shard).
apple_universal(
    name = "universal_ios_framework",
    aliases = {
        "arm64_extension_safe": "arm64",
        "sim_arm64_extension_safe": "sim_arm64",
        "sim_x64_extension_safe": "sim_x64",
    },
    args = [
        "--dst",
        "{dst}",
        "--arm64-out-dir",
        "{build:arm64}",
        "--simulator-x64-out-dir",
        "{build:sim_x64}",
        "--simulator-arm64-out-dir",
        "{build:sim_arm64}",
    ] + select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "--dsym",
            "--strip",
        ],
        "//conditions:default": [],
    }),
    builds = {
        "arm64": "ios_arm64",
        "sim_arm64": "ios_sim_arm64_debug",
        "sim_x64": "ios_sim_x64_debug",
    },
    directories = [
        "Flutter.xcframework",
        "extension_safe/Flutter.xcframework",
    ] + _VM_SERVICE_FRAMEWORK,
    files = ["gen_snapshot_arm64"],
    script = "//engine/src/flutter/sky:tools/create_ios_framework.py",
    script_deps = [
        "//engine/src/flutter/sky:tools/create_xcframework.py",
        "//engine/src/flutter/sky:tools/sky_utils.py",
    ],
    stage = [
        "Flutter.framework",
        "universal",
    ] + _VM_SERVICE_FRAMEWORK,
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    deps = [
        "//engine/src/flutter/lib/snapshot:create_macos_gen_snapshots",
        "//engine/src/flutter/shell/platform/darwin/ios:universal_flutter_framework",
    ],
)

_IOS_DIRECTORY = {
    "debug": "ios",
    "profile": "ios-profile",
    "release": "ios-release",
    "jit_release": "ios-jit_release",
}

zip_bundle(
    name = "ios_artifacts",
    files = {
        "Flutter.xcframework": ":universal_ios_framework",
        "extension_safe/Flutter.xcframework": ":universal_ios_framework",
        "gen_snapshot_arm64": ":universal_ios_framework",
    } | select({
        "//engine/src/flutter/common:runtime_mode_profile": {"VMService.framework": ":universal_ios_framework"},
        "//conditions:default": {},
    }),
    output = select({
        "//engine/src/flutter/common:runtime_mode_" + mode: directory + "/artifacts.zip"
        for mode, directory in _IOS_DIRECTORY.items()
    }),
    sources = {
        "Flutter.xcframework": "universal_ios_framework/Flutter.xcframework",
        "extension_safe/Flutter.xcframework": "universal_ios_framework/extension_safe/Flutter.xcframework",
        "gen_snapshot_arm64": "universal_ios_framework/gen_snapshot_arm64",
    } | select({
        "//engine/src/flutter/common:runtime_mode_profile": {"VMService.framework": "universal_ios_framework/VMService.framework"},
        "//conditions:default": {},
    }),
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

# The cache also records, on a Mac, the Swift package checksum of each
# Darwin archive it has unpacked: <archive>.checksum.json beside the
# archive's contents, with the URL it downloaded and what `swift package
# compute-checksum` prints for the file, its SHA-256 (flutter_cache.dart,
# SwiftPackageChecksumArtifact: framework.zip in darwin-x64*, artifacts.zip
# in ios*). The content validation tests look for the file after `flutter
# precache`. The facsimile lays it for the build's archive, with the URL the
# tool would have had: the cache's bucket, the realm and the engine revision
# the facsimile's stamps name (//bin/internal), the archive's path there.
_ARCHIVE_URL_BASE = "https://storage.googleapis.com/" + (ENGINE_REALM + "/" if ENGINE_REALM else "") + "flutter_infra_release/flutter/" + ENGINE_VERSION

[
    archive_checksum(
        name = archive + "_checksum",
        archive = ":" + archive,
        target_compatible_with = ["@platforms//os:macos"],
        url_base = _ARCHIVE_URL_BASE,
    )
    for archive in [
        "ios_artifacts",
        "ios_artifacts_profile",
        "ios_artifacts_release",
        "macos_framework",
        "macos_framework_profile",
        "macos_framework_release",
    ]
]

# The cache copies the repository's LICENSE into each iOS directory after
# unpacking (EngineCachedArtifact.updateInner over getLicenseDirs) and
# checks it is there before it trusts the directory (isUpToDateInner): the
# facsimile lays it too.
bundle_directory(
    name = "ios_engine_directory",
    bundles = [":ios_artifacts"],
    files = {
        "//:LICENSE": "LICENSE",
        ":ios_artifacts_checksum": "artifacts.zip.checksum.json",
    },
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

[
    in_configuration(
        name = "ios_artifacts_" + mode,
        runtime_mode = mode,
        target = ":ios_artifacts",
        target_compatible_with = ["@platforms//os:macos"],
    )
    for mode in [
        "profile",
        "release",
    ]
]

[
    bundle_directory(
        name = "ios_engine_%s_directory" % mode,
        bundles = [":ios_artifacts_" + mode],
        files = {
            "//:LICENSE": "LICENSE",
            ":ios_artifacts_%s_checksum" % mode: "artifacts.zip.checksum.json",
        },
        target_compatible_with = select({
            "@platforms//os:macos": [],
            "//conditions:default": ["@platforms//:incompatible"],
        }),
    )
    for mode in [
        "profile",
        "release",
    ]
]

in_configuration(
    name = "artifacts_profile",
    runtime_mode = "profile",
    target = ":artifacts",
)

in_configuration(
    name = "flutter_gtk_profile",
    runtime_mode = "profile",
    target = "//engine/src/flutter/shell/platform/linux:flutter_gtk",
    target_compatible_with = ["@platforms//os:linux"],
)

bundle_directory(
    name = "host_engine_profile_directory",
    bundles = [":artifacts_profile"] + select({
        "@platforms//os:linux": [":flutter_gtk_profile"],
        "@platforms//os:macos": [
            ":macos_framework_profile",
            ":macos_gen_snapshot_profile",
        ],
        "//conditions:default": [],
    }),
    files = select({
        "@platforms//os:macos": {":macos_framework_profile_checksum": "framework.zip.checksum.json"},
        "//conditions:default": {},
    }),
    target_compatible_with = select({
        "@platforms//os:linux": [],
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

in_configuration(
    name = "artifacts_release",
    runtime_mode = "release",
    target = ":artifacts",
)

in_configuration(
    name = "flutter_gtk_release",
    runtime_mode = "release",
    target = "//engine/src/flutter/shell/platform/linux:flutter_gtk",
    target_compatible_with = ["@platforms//os:linux"],
)

bundle_directory(
    name = "host_engine_release_directory",
    bundles = [":artifacts_release"] + select({
        "@platforms//os:linux": [":flutter_gtk_release"],
        "@platforms//os:macos": [
            ":macos_framework_release",
            ":macos_gen_snapshot_release",
        ],
        "//conditions:default": [],
    }),
    files = select({
        "@platforms//os:macos": {":macos_framework_release_checksum": "framework.zip.checksum.json"},
        "//conditions:default": {},
    }),
    target_compatible_with = select({
        "@platforms//os:linux": [],
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

in_configuration(
    name = "flutter_patched_sdk_release",
    runtime_mode = "release",
    target = ":flutter_patched_sdk",
)

bundle_directory(
    name = "common_engine_directory",
    bundles = [
        ":flutter_patched_sdk",
        ":flutter_patched_sdk_release",
    ],
)

# The Android artifacts the same way, for the tests that run `flutter
# build apk` (//build_defs/android:build_tools.bzl): gen_snapshot per CPU
# and AOT mode as android-<cpu>-<mode>/linux-x64, and the embedding's Maven
# artifacts as a repository (android_engine_maven) -- the engine built for
# arm, arm64 and x64 in debug, profile and release, the Android builders'
# configurations, through in_configuration.
# The Linux host's for now: the JDK overlay (@openjdk) lays out a Linux
# JDK, not a Mac's bundle (Contents/Home), so the jars' actions do not
# analyze on a Mac.
android_engine_artifacts(
    name = "android_engine",
    target_compatible_with = ["@platforms//os:linux"],
)
''',
  ),
  // build/dart: the Dart SDK the engine's artifacts carry, laid into the
  // build directory as dart-sdk/ where the artifacts are built
  // (build_engine_artifacts) -- GN's copy_tree of the prebuilt SDK, the
  // target's (directorySources maps it to the Dart wrap's selection by
  // target CPU). The build without the prebuilt SDK has create_sdk there,
  // the SDK compiled from the Dart tree, which the wrap exposes no whole of
  // (its AOT runtime and frontend server snapshots alone); the generated
  // file assumes the prebuilt, as the archives' does. The directory's other
  // files are the GN build's templates (dart.gni, rules.gni, internal/) and
  // the scripts they and the Bazel rules run (tools/).
  ConvertedFile(
    '//flutter/build/dart',
    appendix: '''
# dart_pkg.py, GN's dart_pkg action's script, which build_defs/dart's
# dart_pkg rule runs.
exports_files(["tools/dart_pkg.py"])

# What a wrapped GN build reads here: the templates, their scripts and the
# test file, for //engine/src/flutter/build:gn_files (a glob does not enter
# a package).
filegroup(
    name = "gn_files",
    srcs = glob(
        ["**"],
        exclude = [
            # Bazel's own files are not GN inputs.
            "**/BUILD.bazel",
            "**/__pycache__/**",
            "**/*.pyc",
        ],
    ),
    visibility = ["//engine/src/flutter/build:__pkg__"],
)
''',
  ),
  // font-subset, the SDK's font subsetting tool (run_tests.py --type
  // font-subset runs its test.py against the built binary and its
  // archive, GN's zip_bundle). The entitlements list is the macOS bundle's.
  ConvertedFile(
    '//flutter/tools/font_subset',
    // The macOS archive (darwin-<cpu>/font-subset.zip) carries the tool's
    // without-entitlements list, a generated_file over the tool's metadata
    // (walked at conversion time).
    appendix: '''
load("//build_defs/testing:checkout_script_test.bzl", "checkout_script_test")

# run_tests.py --type font-subset: `python3 test.py --variant <build
# directory>` from this directory (`--target-cpu arm64` when the directory's
# name says so), against the binary and the archive at their places in the
# build directory -- the archive under zip_archives/<platform>-<cpu>/, as
# test.py's platform_to_path spells the host and the CPU it is given.
checkout_script_test(
    name = "font_subset_test",
    build_directory = select({
        ":when_is_mac_and_target_cpu_arm64": {
            ":font-subset": "",
            ":font_subset": "zip_archives/darwin-arm64",
        },
        ":when_is_mac_and_target_cpu_x64": {
            ":font-subset": "",
            ":font_subset": "zip_archives/darwin-x64",
        },
        "//engine/src/flutter/common:platform_linux_arm64": {
            ":font-subset": "",
            ":font_subset": "zip_archives/linux-arm64",
        },
        "//engine/src/flutter/common:platform_windows_x64": {
            ":font-subset": "",
            ":font_subset": "zip_archives/windows-x64",
        },
        "//conditions:default": {
            ":font-subset": "",
            ":font_subset": "zip_archives/linux-x64",
        },
    }),
    script = "test.py",
    script_args = [
        "--variant",
        "{variant}",
    ] + select({
        "@platforms//cpu:aarch64": [
            "--target-cpu",
            "arm64",
        ],
        "//conditions:default": [],
    }),
)
''',
  ),
  // licenses_cpp, the license checker ci/licenses.sh runs over the
  // checkout (the host_release_licenses builder builds it and runs its
  // test runner from the build directory).
  ConvertedFile('//flutter/tools/licenses_cpp'),
  ConvertedFile(
    '//flutter/testing',
    // The fixtures macro in testing.bzl compiles this file into every
    // fixtures library, from whichever package declares one.
    //
    // GN's `enable_unittests` (testing.gni: `current_toolchain ==
    // host_toolchain || is_fuchsia || is_mac`, which no builder overrides)
    // read in Bazel terms: a configuration counts when its OS is one the
    // engine's tests run on. The exec configuration is the host's platform,
    // so tools see it enabled as GN's host toolchain does; an Android, iOS
    // or wasm target configuration does not.
    appendix: '''
load("@bazel_skylib//lib:selects.bzl", "selects")
load("//build_defs/testing:checkout_script_test.bzl", "checkout_script_test")

exports_files([
    # The display wrapper of flutter_display_test (testing.bzl).
    "xvfb_run.sh",
    # The gtest-parallel wrapper of flutter_cc_test (testing.bzl), and its
    # form for a Windows test.
    "gtest_parallel_run.sh",
    "gtest_parallel_run.py",
    # CI's sanitizer environment, which the test launchers source under the
    # asan flag (build_defs/cc/sanitizers.bzl).
    "sanitizer_suppressions.sh",
    "lsan_suppressions.txt",
    "tsan_suppressions.txt",
    "ubsan_suppressions.txt",
    # symbols/check_forbidden_native_symbols.gni's script, which
    # build_defs/testing's check_forbidden_native_symbols rule runs over the
    # engine's shared libraries.
    "symbols/check_forbidden_native_symbols.dart",
])

# testing.gni's enable_unittests: `current_toolchain == host_toolchain ||
# is_fuchsia || is_mac` -- the host's own build (its OS and its CPU:
# //engine/src/flutter/build/bazel:host_toolchain; the Linux arm64 cross
# build has no tests, as GN's clang_arm64 toolchain has none), Fuchsia, macOS.
selects.config_setting_group(
    name = "unittests_enabled",
    match_any = [
        "//engine/src/flutter/build/bazel:host_toolchain",
        "@platforms//os:fuchsia",
        "@platforms//os:macos",
    ],
)

# testing.gni's enable_ios_unittests: `is_ios && flutter_runtime_mode ==
# "debug"` -- the iOS embedding's XCTest suite (shell/platform/darwin/ios's
# ios_test_flutter), built in the debug runtime mode alone ("we compile
# with --enable-tests, which impacts exported symbols").
selects.config_setting_group(
    name = "ios_unittests_enabled",
    match_all = [
        "@platforms//os:ios",
        "//engine/src/flutter/common:runtime_mode_debug",
    ],
)

# testing/rules/runtime_mode.gni's is_aot: `flutter_runtime_mode == "profile"
# || flutter_runtime_mode == "release"`, the modes in which the Android and
# iOS test apps are AOT-compiled (flutter_snapshot); and its denial, the
# JIT modes.
selects.config_setting_group(
    name = "aot_enabled",
    match_any = [
        "//engine/src/flutter/common:runtime_mode_profile",
        "//engine/src/flutter/common:runtime_mode_release",
    ],
)

selects.config_setting_group(
    name = "aot_disabled",
    match_any = [
        "//engine/src/flutter/common:runtime_mode_debug",
        "//engine/src/flutter/common:runtime_mode_jit_release",
    ],
)

# The goldens and other resources testing/run_tests.py hands suites with
# --golden-dir (flow_unittests).
filegroup(
    name = "resources",
    srcs = glob(["resources/**"]),
)

# gtest_parallel_run.py's unit tests: what the wrapper of a Windows suite
# does to the runner's command line and environment, held to on every host.
checkout_script_test(
    name = "gtest_parallel_run_test",
    srcs = [
        "gtest_parallel_run.py",
        "gtest_parallel_run_test.py",
    ],
    script = "gtest_parallel_run_test.py",
)
''',
  ),
  // The iOS scenario app (the root group reaches it under `is_ios` in the
  // debug and profile modes; mac_unopt's ios_debug_unopt_sim_arm64 builders
  // name it): flutter_snapshot over lib/main.dart, the JIT snapshot files
  // copied into App.framework/flutter_assets, and the `ios` package --
  // App.framework's dylib (app_stub.c, or the AOT assembly), its Info.plist,
  // the Xcode project copied into the build directory (copy_tree) beside
  // Flutter.xcframework. The integration tests (run_ios_tests.sh:
  // xcodebuild over the copied project on a simulator) are the appendix's
  // two ios_xctests, the builders' "Scenario App Integration Tests" step
  // without and with --enable-embedder-api.
  ConvertedFile(
    '//flutter/testing/ios_scenario_app',
    condition: 'is_ios',
    filesGroups: <String>{'ios_scenario_app'},
    appendix: r'''
load("//build_defs/testing:ios_xctest.bzl", "ios_xctest")

# run_ios_tests.sh (bin/run_ios_tests.dart): `xcodebuild -project
# <build directory>/ios_scenario_app/Scenarios/Scenarios.xcodeproj -sdk
# iphonesimulator -scheme Scenarios -destination <an iPhone SE (3rd
# generation) simulator of the iOS 27.2 runtime> clean test
# FLUTTER_ENGINE=<variant>`, after `defaults write com.apple.iphonesimulator
# RotateWindowWhenSignaledByGuest -int 1` for the platform view rotation
# test; the project embeds ../../Flutter.xcframework and App.framework out of
# the build directory, which the view copies. The simulator's runtime and
# device type can be overridden through the environment
# (--test_env=IOS_SIMULATOR_RUNTIME=..., IOS_SIMULATOR_DEVICE_TYPE=...) where
# Xcode has other runtimes installed. With --enable-embedder-api the script
# tests the scheme ScenariosWithEmbedderAPI, which passes the flag on to the
# test runners: the second test.
#
#   bazel test --config=ios_debug_unopt_sim_arm64 //engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests
#   bazel test --config=ios_debug_unopt_sim_arm64 //engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api
[
    ios_xctest(
        name = name,
        actions = [
            "clean",
            "test",
        ],
        build_directory_project = "ios_scenario_app/Scenarios/Scenarios.xcodeproj",
        device_type = "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation",
        # The app's group reaches Flutter.xcframework through ios/BUILD.gn's.
        engine = [":ios_scenario_app"],
        result_bundle = "ios_scenario",
        runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-2",
        scheme = scheme,
        setup = ["defaults write com.apple.iphonesimulator RotateWindowWhenSignaledByGuest -int 1"],
        simulator_name = "iPhone SE (3rd generation)",
        target_compatible_with = select({
            "//engine/src/flutter/build/bazel:ios_simulator_enabled": [],
            "//conditions:default": ["@platforms//:incompatible"],
        }),
    )
    for name, scheme in [
        ("ios_scenario_tests", "Scenarios"),
        ("ios_scenario_tests_embedder_api", "ScenariosWithEmbedderAPI"),
    ]
]
''',
  ),
  ConvertedFile(
    '//flutter/testing/ios_scenario_app/ios',
    condition: 'is_ios',
    filesGroups: <String>{'ios'},
  ),
  // Impeller's group, its own suite (impeller_unittests, which links every
  // suite source_set below) and the Flutter GPU one.
  ConvertedFile(
    '//flutter/impeller',
    // The backends tools/gn's --use-glfw-swiftshader adds to the suite's
    // deps (SwiftShader, the loader, the validation layers; the generation
    // assumes the flag for GLFW's sake) are the suites' data here
    // (gpuBackendTests): the file keeps the argument's empty default.
    assume: <String, GnValue>{'glfw_vulkan_library': GnStringValue('')},
    // run_tests.py's Vulkan synchronization validation run of the suite,
    // with the script's own list of tests (run_tests_lists.dart).
    appendixFrom: impellerAppendix,
  ),
  // The per-component suites (base_unittests, geometry_unittests, ...) are
  // source_sets GN links into the one impeller_unittests binary above, and
  // shell/profiling's into shell_unittests; they ran as binaries of their
  // own here until those converted.
  ConvertedFile('//flutter/impeller/base'),
  ConvertedFile('//flutter/impeller/geometry'),
  ConvertedFile('//flutter/display_list'),
  // The shader compiler, impellerc, and what it needs of Impeller.
  ConvertedFile('//flutter/impeller/core'),
  ConvertedFile('//flutter/impeller/runtime_stage'),
  ConvertedFile('//flutter/impeller/shader_bundle'),
  ConvertedFile('//flutter/impeller/compiler'),
  // impellerc's shader library: GN copies the GLSL files beside the
  // compiler in the build directory, and artifacts.zip ships the source
  // directory whole (zip.py walks it, BUILD files and all), which is the
  // `all_files` filegroups: each package's files, the parent's gathering
  // its subpackages' (a glob stops at a package boundary).
  ConvertedFile(
    '//flutter/impeller/compiler/shader_lib',
    appendix: '''
# The directory as artifacts.zip ships it (directorySources in the
# converter's bazel_mapping.dart).
filegroup(
    name = "all_files",
    srcs = glob(["*"]) + [
        "//engine/src/flutter/impeller/compiler/shader_lib/flutter:all_files",
        "//engine/src/flutter/impeller/compiler/shader_lib/impeller:all_files",
    ],
)
''',
  ),
  ConvertedFile(
    '//flutter/impeller/compiler/shader_lib/flutter',
    appendix: '''
filegroup(
    name = "all_files",
    srcs = glob(["*"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/impeller/compiler/shader_lib/impeller',
    appendix: '''
filegroup(
    name = "all_files",
    srcs = glob(["*"]),
)
''',
  ),
  // The shader pipeline's users: impeller_shaders()
  // invocations become the macro in build_defs/impeller.
  ConvertedFile('//flutter/impeller/shader_archive'),
  ConvertedFile('//flutter/impeller/tessellator'),
  ConvertedFile('//flutter/impeller/renderer'),
  // The gmock doubles of the renderer's interfaces, which the core and
  // other suites test against.
  ConvertedFile('//flutter/impeller/renderer/testing'),
  // The playground (a GLFW window, or none, over each backend; Dear ImGui
  // widgets) and the test helpers on it; the screenshotter and golden
  // digests beside it.
  ConvertedFile('//flutter/impeller/testing'),
  // The golden-test helpers the renderer and display_list suites link (the
  // Metal screenshotter and the golden binary are macOS-only).
  ConvertedFile('//flutter/impeller/golden_tests'),
  // The interop toolkit (the Impeller SDK's C API) and its suite; the SDK
  // bundle is packaging, and the static library a GN artifact
  // (complete_static_lib) Bazel's cc_library does not stand for.
  ConvertedFile(
    // The Impeller SDK: its shared library is libimpeller.so or .dylib by
    // platform (flutter_shared_library), its archive darwin-<cpu>/
    // impeller_sdk.zip on a Mac, where the Metal example builds too.
    '//flutter/impeller/toolkit/interop',
  ),
  ConvertedFile('//flutter/impeller/toolkit/interop/backend'),
  ConvertedFile('//flutter/impeller/toolkit/interop/backend/gles'),
  // The Metal backends are reached under impeller_enable_metal (the Apple
  // platforms' default, args.gni): macOS's and iOS's alike.
  ConvertedFile(
    '//flutter/impeller/toolkit/interop/backend/metal',
    condition: 'impeller_enable_metal',
  ),
  ConvertedFile('//flutter/impeller/toolkit/interop/backend/vulkan'),
  // The EGL, GLES and GL-Vulkan interop toolkits, which the Android shell
  // links (EGL's library under is_android).
  // The platform shells, by OS: the Android group (its symbols archive; the
  // Java targets are skipped in its file) and the Linux one. What the root
  // group reaches through //flutter/sky.
  // The darwin packages the shell's Metal test fixtures and the embedder's
  // Mac build reach: the Metal/Impeller context, and
  // what the Flutter frameworks share -- the channels and codecs, the
  // tracing bindings, and the Swift module behind them
  // (InternalFlutterSwiftCommon, a flutter_swift_library), and their
  // tests: `test_config` (the Xcode platform's Developer directories
  // through mac_platform_path: compile flags on the listing targets, link
  // flags on the config's library), the Objective-C suite (gtest over
  // OCMock, @ocmock), and the Swift Testing suite -- swift_testing_main's
  // `@main` over the Testing framework (swift_testing_config: its search
  // path and an rpath to the platform's Frameworks directory, which the
  // emitter names outright where GN had it relative to the executable),
  // an executable of Swift sources, which is a flutter_swift_library the
  // cc_test links. Both files are the two Apple shells'
  // (`assert(is_mac || is_ios)`): under iOS as well as macOS,
  // where the test configs take the iPhone
  // platform's directories and the Swift triple of the device or the
  // simulator, and the suites stay macOS's (GN's enable_unittests).
  ConvertedFile('//flutter/shell/platform/darwin/graphics', condition: 'is_ios || is_mac'),
  // The iOS shell: Flutter.framework -- the dylib
  // (create_flutter_framework_dylib, app-extension-safe), its copies into
  // the bundle (the headers through install_framework_headers.py, the
  // Info.plist, the module map, the privacy manifest, icudtl.dat), the
  // umbrella-import check against the assembled bundle, the xcframework
  // over the one framework -- and the Swift module behind it
  // (InternalFlutterSwift). Device or simulator by the platform; the XCTest
  // suite (ios_test_flutter, under enable_ios_unittests) is here too, and
  // run_tests.py's objc type hands it to xcodebuild.
  ConvertedFile(
    '//flutter/shell/platform/darwin/ios',
    condition: 'is_ios',
    // universal_flutter_framework, and in profile vmservice_framework
    // (VMService.framework: the VM service isolate's AOT dylib and its
    // Info.plist): groups of things to build over the packaging copies.
    filesGroups: <String>{'universal_flutter_framework', 'vmservice_framework'},
    // Headers GN's check would not let the targets own: the embedding's
    // task queue header, which darwin/common's macOS suite includes (listed
    // in the framework's sources it is the framework's in GN's eyes, an
    // error for that suite on an iOS out directory), and the
    // XCTest project's AppDelegate.h (testing/ios, no GN file), which
    // FlutterViewControllerTest.mm includes. A sandboxed compile needs both.
    extraSources: <String, List<String>>{
      'flutter_framework_source': <String>['flutter_task_queue_dispatch.h'],
      'ios_test_flutter': <String>[
        '//engine/src/flutter/testing/ios:IosUnitTests/App/AppDelegate.h',
      ],
    },
    appendix: '''
# The embedding's AccessibilityFeatures, which api_check's tests read (the
# enum mirrors dart:ui's), and its task queue header, which darwin/common's
# Objective-C suite includes (the manifest's extraSources).
exports_files([
    "flutter_task_queue_dispatch.h",
    "framework/Source/AccessibilityFeatures.swift",
])
''',
    skip: <String, String>{
      'copy_asan_runtime_dylib':
          "clang's ASan runtime for iOS from the host's toolchain directory "
          r'($buildtools_path/mac-$host_cpu/clang/lib/clang/24/lib/darwin, a file of '
          '@clang_mac_<host cpu>), copied beside the framework in an is_asan build: a '
          'per-host label the converter has no mapping for yet.',
    },
  ),
  // The iOS embedding's spring animation (and its macOS unit test): under
  // the file's own `is_ios || is_mac`.
  ConvertedFile('//flutter/third_party/spring_animation'),
  ConvertedFile(
    '//flutter/shell/platform/darwin/common',
    condition: 'is_ios || is_mac',
    // The Objective-C suite includes the iOS embedding's task queue header,
    // a file no target of a macOS build owns: GN's check passes over it, a
    // sandboxed compile needs it. (Listed in GN's sources it would be the
    // suite's own in the check, an error for the iOS targets that include
    // it.)
    extraSources: <String, List<String>>{
      'framework_common_unittests': <String>[
        '//engine/src/flutter/shell/platform/darwin/ios:flutter_task_queue_dispatch.h',
      ],
    },
    appendix: '''
# The iOS embedding's XCTest project (testing/ios/IosUnitTests, which
# xcodebuild builds: run_tests.py --type objc) compiles FlutterChannelsTest.m
# -- a source no GN target lists -- out of the tree, with the framework's
# headers directory as a header search path.
exports_files(["framework/Source/FlutterChannelsTest.m"])

# The symbols the frameworks' dylibs keep out of their dynamic symbol tables
# (the Swift ones: the frameworks have no Swift API). The iOS and the macOS
# shell's shared_library() each name the file as a linker input (`inputs`,
# and `-unexported_symbols_list` in ldflags) from their own packages.
exports_files(["unexported_symbols.sym"])

filegroup(
    name = "framework_headers",
    srcs = glob(["framework/Headers/*.h"]),
)
''',
  ),
  // The macOS shell: FlutterMacOS.framework (the Objective-C++ sources, the
  // Swift run loop and resize synchronizer, the dylib, the copies into the
  // bundle, package_framework.py's symlinks, the xcframework, the archive and
  // its without-entitlements list). `macos` (what the root reaches through
  // shell/platform:platform and darwin) and `universal_flutter_framework`
  // are groups of things to build over the packaging actions, which nothing
  // links. Its Objective-C suite (gtest over OCMock and the fixtures' Dart
  // entry point) and its Swift Testing suite convert, and so does the
  // umbrella-import check, which links against the bundle assembled in the
  // build directory (`-F$root_out_dir`): framework_module_check assembles
  // the bundle for its own compile and link.
  ConvertedFile(
    '//flutter/shell/platform/darwin/macos',
    condition: 'is_mac',
    filesGroups: <String>{'macos', 'universal_flutter_framework'},
    // The file is a Mac's alone: host_os is mac, and the archive's name
    // (`$full_platform_name-$flutter_runtime_mode/FlutterMacOS.framework.zip`,
    // the host's platform name) is the target's, darwin-<cpu>, since the
    // macOS shell is built for the Mac that builds it (tools/gn's --mac-cpu
    // is the bot's own CPU on every builder of mac_host_engine.json).
    assume: macHostAssumptions,
  ),
  // The darwin platforms' group: `macos` on a Mac (under
  // enable_desktop_embeddings), the iOS framework on iOS; what
  // shell/platform:platform reaches on an Apple host. A group of things to
  // build (the root's family).
  ConvertedFile(
    '//flutter/shell/platform/darwin',
    condition: 'is_ios || is_mac',
    filesGroups: <String>{'darwin'},
  ),
  ConvertedFile('//flutter/shell/platform', filesGroups: <String>{'platform'}),
  ConvertedFile(
    '//flutter/sky',
    filesGroups: <String>{'sky'},
    appendix: '''
# The scripts of other packages' actions: sky/dist's copy of the assembled
# sky_engine package for release, the macOS shell's framework headers and
# its xcframework (shell/platform/darwin/macos), lib/snapshot's universal
# gen_snapshot (lipo), and the recipe's generators over several builds with
# the module they import (build/archives' universal artifacts,
# //build_defs/dist:universal.bzl).
exports_files([
    "tools/create_ios_framework.py",
    "tools/create_macos_binary.py",
    "tools/create_macos_framework.py",
    "tools/create_macos_gen_snapshots.py",
    "tools/create_xcframework.py",
    "tools/dist_dart_pkg.py",
    "tools/install_framework_headers.py",
    "tools/sky_utils.py",
])
''',
  ),
  ConvertedFile('//flutter/sky/packages', filesGroups: <String>{'packages'}),
  // The EGL and GLES toolkits include the system's <EGL/egl.h> and
  // <GLES3/gl3.h>, and only the Android shell and the GL-over-Vulkan
  // trampoline below reach them in GN (both under is_android): the Debian
  // sysroot happens to have the headers, the macOS SDK has not, and GN
  // builds neither on either host.
  ConvertedFile('//flutter/impeller/toolkit/egl', condition: 'is_android'),
  ConvertedFile('//flutter/impeller/toolkit/gles', condition: 'is_android'),
  // The GL-over-Vulkan trampoline: its header includes the Vulkan backend's
  // hardware-buffer texture source, a file that exists under is_android only,
  // and only the Android shell depends on it. The header of its shaders and
  // their suite compile anywhere: impeller_unittests takes the suite on
  // every platform that has both backends.
  ConvertedFile(
    '//flutter/impeller/toolkit/glvk',
    targetConditions: <String, String>{'glvk': 'is_android'},
  ),
  // The Android toolkit (NDK surface control, hardware buffers, the
  // choreographer), which the Vulkan backend and the Android shell reach
  // under is_android; its suite is an Android executable and an APK.
  ConvertedFile('//flutter/impeller/toolkit/android', condition: 'is_android'),
  // The NativeActivity glue the Android suites' APKs are built around
  // (native_activity_apk: the two APK invocations above and in the Vulkan
  // backend): the activity's main loop over the NDK and a gtest runner
  // reporting through logcat. The template's inputs -- the manifest
  // template, the debug keystore and the packaging script -- are exported
  // for build_defs/android's rule.
  ConvertedFile(
    '//flutter/testing/android/native_activity',
    condition: 'is_android',
    appendix: '''
# The native_activity_apk template's inputs (native_activity.gni), which
# //build_defs/android:native_activity_apk.bzl reads from this package.
exports_files([
    "AndroidManifest.xml.template",
    "debug.keystore",
    "native_activity_apk.py",
])
''',
  ),
  ConvertedFile('//flutter/impeller/playground/image'),
  ConvertedFile('//flutter/impeller/playground/imgui'),
  ConvertedFile('//flutter/impeller/playground'),
  // The test fixtures: two shader libraries, the runtime stages and shader
  // bundles (impellerc invoked directly) and the files, with the Dart entry
  // point of the Flutter GPU tests.
  ConvertedFile(
    '//flutter/impeller/fixtures',
    // The file fixtures take a Mac's emoji font (`host_os == "mac"`): the
    // host's setting selects it (hostOsCases; the font from @host_files).
    assume: hostOsCases,
    // lib/ui's shader fixtures compile shaders of this directory
    // (`//flutter/impeller/fixtures/ink_sparkle.frag`, the Flutter GPU ones,
    // its compute shaders among them).
    appendix: '''
exports_files(glob([
    "*.comp",
    "*.frag",
    "*.vert",
    "ordering/*.frag",
]))
''',
  ),
  ConvertedFile('//flutter/impeller/typographer'),
  ConvertedFile('//flutter/impeller/entity'),
  // The display_list_unittests chain: the text stack
  // and Impeller's display list.
  ConvertedFile('//flutter/impeller/typographer/backends/skia'),
  ConvertedFile('//flutter/impeller/display_list'),
  // The desktop embeddings' shared code: the public headers, the input
  // model, the isolate scope, the engine switches, the core (path
  // utilities, windowing) with its tests -- the first converted test to
  // link the Dart VM from the wrap -- and, on the embedder and the client
  // wrapper, common_cpp (the JSON codecs, the message dispatcher) with its
  // suite. The accessibility bridge (common_cpp_accessibility) and the tree
  // it builds on, //flutter/third_party/accessibility, are the Windows and
  // macOS embedders': on a Linux host neither compiles under GN either
  // (gfx::NativeWindow is defined for those two alone; the bridge fails on
  // a deprecation warning), and nothing CI builds there reaches them --
  // both convert under is_mac (the tree's files below, the bridge through
  // targetConditions) for the macOS shell.
  ConvertedFile('//flutter/shell/geometry'),
  ConvertedFile(
    '//flutter/shell/platform/common',
    // The accessibility bridge is defined outright but compiles for the
    // macOS and Windows shells alone (gfx::NativeWindow is theirs; GN
    // never builds it on Linux): a Mac's for now, as its tree is.
    targetConditions: <String, String>{'common_cpp_accessibility': 'is_mac || is_win'},
  ),
  // The C++ client wrapper (plugin API) the desktop embeddings build on,
  // with its suite; its file lists come from core_wrapper_files.gni. The
  // GLFW wrapper's headers include the core wrapper's as siblings (the
  // merged layout clients see), through a config whose include directory
  // is this package's include/flutter: the library below carries it
  // (includeDirLibraries).
  ConvertedFile(
    '//flutter/shell/platform/common/client_wrapper',
    appendix: '''
# The include/flutter directory as an include path, for the platform
# wrappers' configs (//flutter/shell/platform/glfw/client_wrapper:
# relative_core_wrapper_headers).
cc_library(
    name = "relative_core_wrapper_headers",
    includes = ["include/flutter"],
)

# This directory as an include path, for the Windows wrapper's config
# (//flutter/shell/platform/windows/client_wrapper:
# relative_core_wrapper_headers), whose sources include the internal headers
# by their bare names.
cc_library(
    name = "core_wrapper_directory",
    includes = ["."],
)

# What publish_client_wrapper_core (publish.gni) copies from here into the
# platform wrappers' cpp_client_wrapper_<platform>: core_wrapper_files.gni's
# lists -- the public headers, the internal headers, the sources and the
# shim -- and the README; the glob is exactly those.
exports_files(["README"] + glob(
    [
        "*.cc",
        "*.h",
        "include/flutter/*.h",
    ],
    exclude = ["*_unittests.cc"],
))
''',
  ),
  // The GLFW shell (the desktop embedding's reference implementation on
  // Linux hosts) and its client wrapper, with their suites; the X11 config
  // it lists is //flutter/shell/platform/linux/config's (hand-written).
  // GN reaches the shell itself, its suite and its published headers under
  // build_glfw_shell (config.gni: is_linux on the host toolchain by
  // default), so they are a Linux build's here -- a Mac compiles the shell
  // only with the flag, and its text_input_plugin.cc does not compile
  // there as it stands -- while the headers and their
  // config serve the client wrapper on every desktop host.
  ConvertedFile(
    '//flutter/shell/platform/glfw',
    targetConditions: <String, String>{
      'flutter_glfw': 'is_linux',
      'flutter_glfw_fixtures': 'is_linux',
      'flutter_glfw_unittests': 'is_linux',
      'publish_headers_glfw': 'is_linux',
    },
  ),
  ConvertedFile('//flutter/shell/platform/glfw/client_wrapper'),
  // The Windows shell: its public headers (flutter_windows.h and the
  // internal header beside it) with the config that puts them on the
  // include path, which the client wrapper builds against; its sources,
  // over ANGLE linked statically and the accessibility bridge; and its
  // suite with the suite's fixtures. The shell's DLL waits for the archives.
  // The file asserts is_win.
  // Three headers of the directory are in no GN list: one that the engine's
  // header includes, two that the suite's sources include. GN's check passes
  // over a file nothing owns; a compile that is given its inputs and no
  // more must be given them ([extraSources]).
  ConvertedFile(
    '//flutter/shell/platform/windows',
    condition: 'is_win',
    skip: <String, String>{
      'flutter_windows_glfw':
          'the GLFW shell as a DLL; GN reaches it under build_glfw_shell, which is false '
          'for a Windows build (config.gni)',
      'windows_glfw': 'the group of flutter_windows_glfw',
    },
    extraSources: <String, List<String>>{
      'flutter_windows_source': <String>['flutter_desktop_messenger.h'],
      'flutter_windows_unittests': <String>[
        'testing/mock_window_binding_handler_delegate.h',
        'testing/test_binary_messenger.h',
      ],
    },
  ),
  // The Windows client wrapper (the C++ classes an application builds
  // against flutter_windows.h) with its suite, which links the wrapper
  // over stubs of the shell's API. GN reaches the file in a Windows build
  // alone: from the Windows shell, and from the root file's tests under
  // is_win.
  ConvertedFile('//flutter/shell/platform/windows/client_wrapper', condition: 'is_win'),
  // The GTK shell (the Linux embedding) with its suite, which runs under a
  // display with GLib's criticals fatal as run_tests.py runs it; its
  // system libraries are //flutter/shell/platform/linux/config's.
  // The file asserts is_linux: a Linux build's alone, as the darwin files
  // are the Apple builds' (a Mac host build, or an Apple cross build from
  // a Linux host, must not reach the GTK embedding or its sysroot's
  // libraries).
  ConvertedFile('//flutter/shell/platform/linux', condition: 'is_linux'),
  // The Android embedding's host-testable pieces (the JNI facade with its
  // mock, the native window, the context, the surfaces, the external view
  // embedder, the platform view delegate) with the three suites
  // run_tests.py runs on every non-Windows host.
  // android_rendering_selector.h, an enum of the parent directory that no
  // GN target lists (the shell's source set could not carry it for them:
  // its visibility excludes these packages), comes from the hand-written
  // parent package.
  // The Android shell itself: libflutter.so (flutter_shell_native, under
  // GN's output_name "flutter", with its export list), its sources, the
  // symbols archive. GN reaches the file under is_android alone. The Java
  // half is here too -- the embedding's sources through javac and d8
  // (build/android/gyp), flutter.jar and the ABI jars, the Maven tree, the
  // javadoc -- with the host tools' archives for the AOT builders
  // (gen_snapshot, analyze_snapshot: get_label_info over the host
  // toolchain) and the `android` group that gathers them. The header the
  // sub-packages share and the Java enums tools/api_check reads are in the
  // appendix.
  // The host's branches -- the gen_snapshot archive's name (linux-x64.zip,
  // darwin-x64.zip), a Mac host's universal gen_snapshot as its source
  // with the entitlements file beside it, analyze_snapshot's archive a
  // Linux host's -- are select()s on the host's setting (hostOsCases): the
  // Mac's Android AOT builders build this file too.
  ConvertedFile(
    '//flutter/shell/platform/android',
    condition: 'is_android',
    filesGroups: <String>{'android'},
    assume: hostOsCases,
    appendix: '''
load("//build_defs/java:robolectric.bzl", "android_test_apk", "java_classes", "robolectric_tests")

# android_rendering_selector.h, an enum the shell and its sub-packages share,
# which no GN target lists (the shell's source set could not carry it for
# them: its visibility excludes the sub-packages that include it) and which
# the sub-packages converted for the host suites take as an implicit
# dependency (the manifest).
cc_library(
    name = "rendering_selector",
    hdrs = ["android_rendering_selector.h"],
)

# The Java enums that mirror dart:ui's, which tools/api_check's tests parse
# (run_tests.py --type dart-host).
exports_files([
    "io/flutter/embedding/engine/systemchannels/LifecycleChannel.java",
    "io/flutter/view/AccessibilityBridge.java",
])

# The embedding's Java tests (test/; run_tests.py --type java runs them
# through Gradle in test_runner/): compiled against this build's flutter.jar,
# android.jar and the pinned Maven test dependencies, and run one class per
# target under Robolectric on the engine's JDK (build_defs/java/robolectric.bzl).
# Under an Android configuration, as flutter.jar is --
# and incompatible with any other outright, so that a wildcard build on a
# host of another OS analyzes nothing of theirs (the Maven test
# dependencies are a 1.9 GB fetch).
java_classes(
    name = "java_tests_classes",
    # The tests and their helpers, as Gradle's source set takes the directory.
    srcs = glob(["test/**/*.java"]),  # buildifier: disable=bad-recursive-glob
    bootclasspath = "@android_tools//:sdk/platforms/android-37.0/android.jar",
    classpath = [
        ":android_jar",
        "@android_tools//:sdk/build-tools/37.0.0/core-lambda-stubs.jar",
        "@maven_android_tests//:jars",
    ],
    target_compatible_with = select({
        "@platforms//os:android": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

# What AGP's unit tests hand Robolectric (includeAndroidResources): the
# test module's manifest merged (its namespace, the SDK levels), linked with
# the androidx libraries' resources into a resource APK by aapt2, and the R
# classes over its ids.
android_test_apk(
    name = "java_tests_apk",
    aapt2 = "@android_tools//:sdk/build-tools/37.0.0/aapt2",
    android_jar = "@android_tools//:sdk/platforms/android-37.0/android.jar",
    library_manifests = ["@maven_android_tests//:aar_manifests"],
    library_resources = ["@maven_android_tests//:aar_resources"],
    manifest = "test_runner/src/main/AndroidManifest.xml",
    namespace = "io.flutter.app.test",
    target_compatible_with = select({
        "@platforms//os:android": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

robolectric_tests(
    name = "java_tests",
    android_all = "@maven_android_tests//:android_all",
    apk = ":java_tests_apk",
    classes = ":java_tests_classes",
    javaagent = "@maven_android_tests//:org_mockito_mockito_core",
    robolectric_properties = "test_runner/src/main/resources/robolectric.properties",
    # android.jar last, as AGP's mockable android jar: the runner's own
    # classes name framework types (Config's Application default) before
    # Robolectric's sandbox loads the real framework from android-all.
    runtime_classpath = [
        ":android_jar",
        "@maven_android_tests//:jars",
        "@android_tools//:sdk/platforms/android-37.0/android.jar",
    ],
    target_compatible_with = select({
        "@platforms//os:android": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    tests = glob(["test/**/*Test.java"]),  # buildifier: disable=bad-recursive-glob
)
''',
  ),
  ConvertedFile('//flutter/shell/platform/android/jni'),
  ConvertedFile(
    '//flutter/shell/platform/android/context',
    implicitDeps: <String>['//engine/src/flutter/shell/platform/android:rendering_selector'],
  ),
  ConvertedFile(
    '//flutter/shell/platform/android/surface',
    // android_external_view_embedder_unittests' source, which
    // ../external_view_embedder/BUILD.gn lists across the package boundary.
    appendix: '''
exports_files(["deferred_root_surface_unittests.cc"])
''',
  ),
  ConvertedFile(
    '//flutter/shell/platform/android/external_view_embedder',
    implicitDeps: <String>['//engine/src/flutter/shell/platform/android:rendering_selector'],
  ),
  ConvertedFile('//flutter/shell/platform/android/platform_view_android_delegate'),
  // flutter_tester, the host runner of the engine's Dart tests
  // (testing/dart through run_tests.py), and its OpenGL ES variant.
  ConvertedFile('//flutter/shell/testing'),
  // txt_unittests' embedded test font. The rest of the file is the Dart
  // runtime glue, which needs tonic, lib/snapshot and the shell.
  ConvertedFile('//flutter/runtime'),
  ConvertedFile(
    '//flutter/txt',
    // txt_fixtures take a Mac's emoji font (`host_os == "mac"`): the host's
    // setting selects it (hostOsCases; the font from @host_files).
    assume: hostOsCases,
    // The fonts are fixtures of other packages' tests (display_list's).
    // GN's flutter_use_fontconfig (declared here) and Skia's
    // skia_use_fontconfig, which tools/gn sets together from
    // --enable-fontconfig: one flag, off by default as both arguments are,
    // and the setting the generated files select() on (conditionSettings).
    appendix: '''
load("@bazel_skylib//rules:common_settings.bzl", "bool_flag")

exports_files(glob(["third_party/fonts/*"]))

# tools/gn's --enable-fontconfig: flutter_use_fontconfig (this file's
# argument) and skia_use_fontconfig at once. Off, as in every host build; the
# Linux desktop builders turn it on (ci/builders/configs.bazelrc), and with
# it txt's Linux font manager is Skia's fontconfig one (SkFontMgr_fontconfig,
# SK_FONTMGR_FONTCONFIG_AVAILABLE) over the sysroot's libfontconfig.
bool_flag(
    name = "use_fontconfig",
    build_setting_default = False,
)

config_setting(
    name = "fontconfig",
    flag_values = {":use_fontconfig": "True"},
)
''',
  ),
  ConvertedFile(
    '//flutter/display_list/testing',
    // display_list_rendertests' source, which //flutter/display_list/BUILD.gn
    // lists across the package boundary.
    appendix: '''
exports_files(["dl_rendering_unittests.cc"])
''',
  ),
  ConvertedFile('//flutter/assets'),
  // The four defines take their values from @engine_version//:version.bzl
  // (referenceConstants), the Bazel side of what tools/gn computes.
  ConvertedFile('//flutter/shell/version'),
  ConvertedFile('//flutter/common/graphics'),
  ConvertedFile('//flutter/vulkan/procs'),
  // flutter_vma/config.gni's disable_vma_stl_shared_mutex: tools/gn sets it
  // where the C++ library has no std::shared_mutex (iOS; Windows hosts),
  // read in Bazel terms as those target platforms.
  ConvertedFile(
    '//flutter/flutter_vma',
    appendix: '''
load("@bazel_skylib//lib:selects.bzl", "selects")

selects.config_setting_group(
    name = "without_stl_shared_mutex",
    match_any = [
        "@platforms//os:ios",
        "@platforms//os:windows",
    ],
)
''',
  ),
  // Impeller's rendering backends (what //flutter/impeller's group and
  // //flutter/flow need) and their test suites, on the playground. The
  // Metal backend is the Apple platforms' alone (impeller_enable_metal, the
  // condition //flutter/impeller/renderer/backend reaches it under):
  // Objective-C++ over Metal.framework, its shaders by Xcode's metal
  // compiler (build_defs/impeller/shaders.bzl's mtl backend).
  ConvertedFile('//flutter/impeller/renderer/backend/gles'),
  ConvertedFile('//flutter/impeller/renderer/backend/metal', condition: 'impeller_enable_metal'),
  ConvertedFile('//flutter/impeller/renderer/backend/vulkan'),
  ConvertedFile('//flutter/impeller/renderer/backend'),
  ConvertedFile('//flutter/flow'),
  // The Dart bindings library (engine-owned third_party), on the way to
  // lib/ui and runtime; its tests need the Dart snapshot and libdart.
  // tonic's suite lists one source of the parent package.
  ConvertedFile(
    '//flutter/third_party/tonic',
    appendix: '''
exports_files(["file_loader/file_loader_unittests.cc"])
''',
  ),
  ConvertedFile('//flutter/third_party/tonic/tests'),
  // dart:ui's bindings and their suite (on the Dart snapshot, libdart, the
  // shell's test fixtures and the shader fixtures below).
  ConvertedFile(
    '//flutter/lib/ui',
    // dart_ui.gni's dart_ui_files: the dart:ui sources, which the platform
    // compile in lib/snapshot reads through lib/snapshot/libraries.json.
    // The fixture files themselves, which the Dart tests of testing/dart
    // read from the source root (flutter/lib/ui/fixtures/...), besides the
    // copies in assets/.
    appendix: '''
filegroup(
    name = "dart_ui",
    srcs = glob(["*.dart"]),
)

filegroup(
    name = "fixture_sources",
    srcs = glob(["fixtures/*"]),
)

# The same sources and the fix data by name, for the copies
# sky/packages/sky_engine makes into the sky_engine package.
exports_files(glob(["*.dart"]) + ["fix_dart_ui.yaml"])
''',
  ),
  // The shader fixtures of lib/ui: impellerc() invoked directly, with each
  // directory's test_fixtures destined for lib/ui's assets (`dest`).
  ConvertedFile(
    '//flutter/lib/ui/fixtures/shaders',
    // The compiled shaders at their build paths (each package's fixtures,
    // and the two targets GN's fixtures depend on without listing their
    // outputs, besides the copies in lib/ui's assets): fragment_shader_test
    // lists the directories under $FLUTTER_BUILD_DIRECTORY/gen as GN lays
    // them out, and reads ink_sparkle_web's JSON from iplr-json/.
    appendix: '''
filegroup(
    name = "compiled",
    testonly = True,
    srcs = [
        ":fixtures",
        ":ink_sparkle_web",
        ":sampler_order_fixture",
        "//engine/src/flutter/lib/ui/fixtures/shaders/general_shaders:fixtures",
        "//engine/src/flutter/lib/ui/fixtures/shaders/supported_glsl_op_shaders:fixtures",
        "//engine/src/flutter/lib/ui/fixtures/shaders/supported_op_shaders:fixtures",
        "//engine/src/flutter/lib/ui/fixtures/shaders/uniforms:fixtures",
    ],
)
''',
  ),
  ConvertedFile('//flutter/lib/ui/fixtures/shaders/general_shaders'),
  ConvertedFile('//flutter/lib/ui/fixtures/shaders/supported_glsl_op_shaders'),
  ConvertedFile('//flutter/lib/ui/fixtures/shaders/supported_op_shaders'),
  ConvertedFile('//flutter/lib/ui/fixtures/shaders/uniforms'),
  ConvertedFile('//flutter/lib/io'),
  ConvertedFile('//flutter/vulkan'),
  // The GPU surfaces and their suite (on SwiftShader's static library and
  // the Impeller fixtures).
  ConvertedFile('//flutter/shell/gpu'),
  // The sampling profiler; GN links its suite into shell_unittests.
  ConvertedFile('//flutter/shell/profiling'),
  ConvertedFile(
    '//flutter/lib/gpu',
    // The Flutter GPU Dart library, which impeller/fixtures' entry point
    // imports by relative path (templateAttributeOverrides).
    appendix: '''
filegroup(
    name = "dart_sources",
    srcs = glob(["lib/**/*.dart"]),
)

# The package directory as flutter_gpu.zip ships it (lib/gpu/dist; the
# converter's directorySources names it): every file of this package and of
# its dist subpackage, as zip.py's walk of //flutter/lib/gpu takes them.
filegroup(
    name = "all_files",
    srcs = glob(["**"]) + ["//engine/src/flutter/lib/gpu/dist:all_files"],
    visibility = ["//engine/src/flutter/lib/gpu/dist:__pkg__"],
)
''',
  ),
  // The Flutter GPU package's release archives (flutter_gpu.zip at the
  // Android archive directory and at the root of zip_archives, the old
  // location the tool still reads): zip_bundles over the package directory,
  // which only the Android builders build.
  ConvertedFile(
    '//flutter/lib/gpu/dist',
    condition: 'is_android',
    filesGroups: <String>{'dist'},
    appendix: '''
# This package's own files, for //engine/src/flutter/lib/gpu:all_files (the
# archive walks the whole of lib/gpu, this directory included).
filegroup(
    name = "all_files",
    srcs = glob(["**"]),
    visibility = ["//engine/src/flutter/lib/gpu:__pkg__"],
)
''',
  ),
  // The sky_engine package's release archives (sky_engine.zip, likewise at
  // two locations): dist_dart_pkg.py copies the assembled package
  // (gen/dart-pkg/sky_engine, a dart_pkg's directory) to
  // dist/packages/sky_engine, a directory output under the build directory
  // (actionDirectoryOutputs), which the zip_bundles walk.
  ConvertedFile('//flutter/sky/dist', condition: 'is_android', filesGroups: <String>{'dist'}),
  // The shell proper needs the Dart runtime glue (lib/ui, runtime, tonic)
  // and the GPU surfaces; what converts now is what //flutter/common/graphics
  // and the shell's own small libraries need.
  // The shell's directory: its one group gathers the platform shells
  // (//flutter/shell/platform); the file is also here for shell/config.gni's
  // arguments, which the appendix defines as the settings their formulas
  // and tools/gn give.
  ConvertedFile(
    '//flutter/shell',
    filesGroups: <String>{'shell'},
    appendix: '''
load("@bazel_skylib//lib:selects.bzl", "selects")

# GN's shell_enable_gl, shell_enable_metal, shell_enable_vulkan,
# shell_enable_software and the test_enable_* beside them
# (shell/config.gni): which rendering backends the shell and its tests are
# built with, by platform, as config.gni's defaults and tools/gn decide
# them. OpenGL: config.gni's `!is_fuchsia && !is_mac`, and tools/gn turns it
# off on iOS. Metal: tools/gn, on iOS and for macOS targets (built on a
# macOS host). Vulkan: tools/gn, everywhere but iOS and macOS. Software:
# everywhere. The tests follow the shell's (test_enable_vulkan: on Fuchsia
# or wherever the GL ones run, the same set as the shell's Vulkan). The
# complements serve conjunctions (`shell_enable_vulkan && !is_wasm`).
_ALL_PLATFORMS = [
    "@platforms//os:android",
    "@platforms//os:emscripten",
    "@platforms//os:fuchsia",
    "@platforms//os:ios",
    "@platforms//os:linux",
    "@platforms//os:macos",
    "@platforms//os:qnx",
    "@platforms//os:windows",
]

_BACKEND_PLATFORMS = {
    "gl": [
        "@platforms//os:android",
        "@platforms//os:emscripten",
        "@platforms//os:linux",
        "@platforms//os:qnx",
        "@platforms//os:windows",
    ],
    "metal": [
        "@platforms//os:ios",
        "@platforms//os:macos",
    ],
    "software": _ALL_PLATFORMS,
    "vulkan": [
        "@platforms//os:android",
        "@platforms//os:emscripten",
        "@platforms//os:fuchsia",
        "@platforms//os:linux",
        "@platforms//os:qnx",
        "@platforms//os:windows",
    ],
}

[
    selects.config_setting_group(
        name = "enable_" + backend,
        match_any = platforms,
    )
    for backend, platforms in _BACKEND_PLATFORMS.items()
]

[
    selects.config_setting_group(
        name = "not_enable_" + backend,
        match_any = [
            os
            for os in _ALL_PLATFORMS
            if os not in platforms
        ],
    )
    for backend, platforms in _BACKEND_PLATFORMS.items()
    if len(platforms) < len(_ALL_PLATFORMS)
]

# The tests' arguments are the shell's (test_enable_vulkan's formula,
# `is_fuchsia || shell_enable_gl`, names the Vulkan set).
[
    alias(
        name = "test_enable_" + backend,
        actual = ":enable_" + backend,
    )
    for backend in _BACKEND_PLATFORMS.keys()
]

''',
  ),
  ConvertedFile('//flutter/shell/common'),
  // The embedder API: its libraries, its shared library and its three suites,
  // and its artifact side -- the header copied into the build root, the
  // group over it and the library, the CI archive (linux-x64-embedder.zip).
  // On a Mac the dylib is packaged as FlutterEmbedder.framework: the group
  // over the packaging action is a group of files to build, nothing links it.
  ConvertedFile(
    '//flutter/shell/platform/embedder',
    filesGroups: <String>{'flutter_embedder_framework'},
    // The framework's archive is named by the host's platform
    // (`$full_platform_name/FlutterEmbedder.framework.zip`): darwin-<cpu>
    // on the Mac that builds it (hostPlatformNameCases). The library's
    // archive holds the host's file: libflutter_engine.so from a Linux
    // host, flutter_engine.dll and its import library from a Windows one
    // (windowsHostOsCases).
    assume: <String, GnValue>{'full_platform_name': hostPlatformNameCases, ...windowsHostOsCases},
  ),
  // The accessibility tree the desktop embeddings' bridge builds on
  // (Chromium's ui/accessibility, trimmed): the macOS and Windows shells'
  // alone -- on Linux it neither compiles nor is reached (see
  // shell/platform/common above) -- so a Mac's and Windows'. Its include
  // directory is the tree's root, which the root's config carries
  // (includeDirLibraries) -- and with the directory, on Windows, the
  // config's one define, to the tree's libraries that GN gives the directory
  // alone (base, gfx): it silences a deprecation of the C++ library's and
  // changes no code.
  // The root file's accessibility_unittests lists the subpackages' test
  // sources (`ax/ax_tree_unittest.cc`, ...), which no target of theirs
  // names: a file another package's target lists must be exported by the
  // package that owns it, so each subpackage's appendix exports its test
  // files.
  // Four headers of the tree are in no GN target's lists and are included
  // where Windows is built for: two by the suite's Windows sources, two by
  // the base library's Windows headers and, through them, by everything
  // that reads gfx's native types. One of the suite's two includes a fifth,
  // the build root's build_config.h, by its path under the source root. GN's
  // check passes over a file nothing owns; a compile that is given its
  // inputs and no more -- on a remote worker, in a sandbox -- must be given
  // them ([extraSourcesWhen]).
  ConvertedFile(
    '//flutter/third_party/accessibility',
    condition: 'is_mac || is_win',
    extraSourcesWhen: <String, Map<String, List<String>>>{
      'accessibility_unittests': <String, List<String>>{
        'is_win': <String>[
          '//engine/src/build:build_config.h',
          '//engine/src/flutter/third_party/accessibility/ax:platform/ax_platform_node_win_unittest.h',
          '//engine/src/flutter/third_party/accessibility/base:test/gtest_util.h',
        ],
      },
    },
  ),
  ConvertedFile(
    '//flutter/third_party/accessibility/ax',
    condition: 'is_mac || is_win',
    appendix: '''
# The tests' sources, which the root package's accessibility_unittests lists.
exports_files([
    "ax_enum_util_unittest.cc",
    "ax_event_generator_unittest.cc",
    "ax_node_data_unittest.cc",
    "ax_node_position_unittest.cc",
    "ax_range_unittest.cc",
    "ax_role_properties_unittest.cc",
    "ax_table_info_unittest.cc",
    "ax_tree_unittest.cc",
    "platform/ax_fragment_root_win_unittest.cc",
    "platform/ax_platform_node_base_unittest.cc",
    "platform/ax_platform_node_mac_unittest.h",
    "platform/ax_platform_node_mac_unittest.mm",
    "platform/ax_platform_node_textprovider_win_unittest.cc",
    "platform/ax_platform_node_textrangeprovider_win_unittest.cc",
    "platform/ax_platform_node_unittest.cc",
    "platform/ax_platform_node_unittest.h",
    "platform/ax_platform_node_win_unittest.cc",
    "platform/ax_platform_node_win_unittest.h",
    "platform/ax_unique_id_unittest.cc",
    "platform/test_ax_node_wrapper.cc",
    "platform/test_ax_node_wrapper.h",
    "test_ax_node_helper.cc",
    "test_ax_node_helper.h",
    "test_ax_tree_manager.cc",
    "test_ax_tree_manager.h",
])
''',
  ),
  ConvertedFile('//flutter/third_party/accessibility/ax_build', condition: 'is_mac || is_win'),
  ConvertedFile(
    '//flutter/third_party/accessibility/base',
    condition: 'is_mac || is_win',
    extraSourcesWhen: <String, Map<String, List<String>>>{
      'base': <String, List<String>>{
        'is_win': <String>['base_export.h', 'win/windows_types.h'],
      },
    },
    appendix: '''
# The tests' sources, which the root package's accessibility_unittests lists.
exports_files([
    "logging_unittests.cc",
    "string_utils_unittest.cc",
    "test/gtest_util.h",
    "win/dispatch_stub.cc",
    "win/dispatch_stub.h",
    "win/display_unittest.cc",
    "win/scoped_bstr_unittest.cc",
    "win/scoped_safearray_unittest.cc",
    "win/scoped_variant_unittest.cc",
])
''',
  ),
  ConvertedFile('//flutter/third_party/accessibility/base/numerics', condition: 'is_mac || is_win'),
  ConvertedFile(
    '//flutter/third_party/accessibility/gfx',
    condition: 'is_mac || is_win',
    appendix: '''
# The tests' sources, which the root package's accessibility_unittests lists.
exports_files([
    "geometry/insets_unittest.cc",
    "geometry/point_unittest.cc",
    "geometry/rect_unittest.cc",
    "geometry/size_unittest.cc",
    "geometry/vector2d_unittest.cc",
    "range/range_unittest.cc",
    "test/gfx_util.cc",
    "test/gfx_util.h",
])
''',
  ),
];

/// The files generated into `@skia` at fetch time: the engine's GN for Skia
/// (`//flutter/skia`, a fork of Skia's BUILD.gn over Skia's `gn/*.gni`
/// source lists) laid out over Skia's synced tree.
const List<ConvertedFile> fetchTimeFiles = <ConvertedFile>[
  ConvertedFile(
    '//flutter/skia',
    implicitDeps: <String>['@skia//:skia_headers'],
    // Skia's generated source lists carry each target's own headers, but a
    // target reads the headers of targets that depend on it (an opts
    // library includes src/core/SkOpts.h), which GN never minds and Bazel's
    // sandbox cannot see. Every target in the repository gets all of
    // Skia's headers (implicitDeps above); the engine includes them as
    // `third_party/skia/...`, hence the prefix. Files Skia includes
    // textually (.inc, the generated SkSL modules) are textual headers.
    // A glob stops at a package boundary, so the packages below export
    // their own headers.
    //
    // Engine code also includes Skia as `flutter/third_party/skia/...`,
    // its path under the engine's source root, which GN's `-I//` resolves
    // on disk. That root is @flutter//engine/src:include_root, which
    // carries the same headers under the second prefix; this way Skia's
    // own compiles do not stage the symlinks only the engine uses.
    appendix: '''
filegroup(
    name = "headers",
    srcs = glob([
        "include/**/*.h",
        "modules/**/*.h",
        "src/**/*.h",
    ]),
)

cc_library(
    name = "skia_headers",
    hdrs = [":headers"],
    include_prefix = "third_party/skia",
    textual_hdrs = glob([
        "src/**/*.inc",
        "src/sksl/generated/*.sksl",
    ]),
    deps = ["//modules/skcms:skcms_headers"],
)

cc_library(
    name = "engine_root_headers",
    hdrs = [":headers"],
    include_prefix = "flutter/third_party/skia",
    visibility = ["@flutter//engine/src:__pkg__"],
    deps = ["//modules/skparagraph:engine_root_headers"],
)

# tools/Resources.h, which modules/skparagraph/utils/TestFontCollection.cpp
# (test-only, check_includes off; txt_benchmarks links it) includes and does
# not use; for that package alone, not the headers above (which every
# compile in the tree stages).
cc_library(
    name = "tools_resources_header",
    hdrs = ["tools/Resources.h"],
    visibility = ["//modules/skparagraph:__pkg__"],
)

# Skia's test images, which the engine's Dart tests read from the source
# root (flutter/third_party/skia/resources/images/...; see
# @flutter//engine/src/flutter/third_party:skia_resources).
filegroup(
    name = "resources_images",
    srcs = glob(["resources/images/*"]),
)

# The same tree whole (its pngsuite/ and orientation/ too), which the web
# engine's unit tests read as /test_images/ (felt's copy_artifacts_step;
# @flutter//build_defs/web:web_ui_tests.bzl).
filegroup(
    name = "resources_images_tree",
    srcs = glob(["resources/images/**"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/skia/modules/skcms',
    implicitDeps: <String>['@skia//:skia_headers'],
    // Transform_inl.h is in none of skcms's source lists (Skia's Bazel
    // build has it as a textual header, which the lists leave out). The
    // prefix is the engine's path for the module (include_prefix replaces
    // the package's own path).
    appendix: '''
cc_library(
    name = "skcms_headers",
    hdrs = glob(["**/*.h"]),
    include_prefix = "third_party/skia/modules/skcms",
)
''',
  ),
  // Skia's text modules: the engine's GN over Skia's
  // module source lists, like //flutter/skia itself. Each is a package, so
  // the root's glob stops at it: each exports its own headers under the
  // path engine code includes them by, as skcms does.
  ConvertedFile(
    '//flutter/skia/modules/skunicode',
    implicitDeps: <String>['@skia//:skia_headers', '@skia//modules/skunicode:skunicode_headers'],
    appendix: '''
cc_library(
    name = "skunicode_headers",
    hdrs = glob(["**/*.h"]),
    include_prefix = "third_party/skia/modules/skunicode",
)
''',
  ),
  ConvertedFile(
    '//flutter/skia/modules/skshaper',
    implicitDeps: <String>['@skia//:skia_headers', '@skia//modules/skshaper:skshaper_headers'],
    appendix: '''
cc_library(
    name = "skshaper_headers",
    hdrs = glob(["**/*.h"]),
    include_prefix = "third_party/skia/modules/skshaper",
)
''',
  ),
  ConvertedFile(
    '//flutter/skia/modules/skparagraph',
    implicitDeps: <String>[
      '@skia//:skia_headers',
      '@skia//:tools_resources_header',
      '@skia//modules/skparagraph:skparagraph_headers',
    ],
    appendix: '''
cc_library(
    name = "skparagraph_headers",
    hdrs = glob(["**/*.h"]),
    include_prefix = "third_party/skia/modules/skparagraph",
)

# The engine-root spelling (`flutter/third_party/skia/modules/skparagraph/
# include/Paragraph.h`, the interop toolkit's), for the root's
# engine_root_headers; the root's glob stops at this package.
cc_library(
    name = "engine_root_headers",
    hdrs = glob(["include/*.h"]),
    include_prefix = "flutter/third_party/skia/modules/skparagraph",
    visibility = ["//:__pkg__"],
)
''',
  ),
  // CanvasKit, the web SDK's other rendering module: the engine's GN over
  // Skia's modules/canvaskit sources, an executable in a wasm toolchain
  // (output_extension = "js", the toolchain's .js/.wasm/.js.symbols link) --
  // a wasm_executable here -- and the group the web SDK's copies name in
  // each of its three toolchains (third_party/canvaskit). Its sources are
  // the package's own (modules/canvaskit of the Skia tree); Skia's headers
  // come as for the other modules.
  ConvertedFile('//flutter/skia/modules/canvaskit', implicitDeps: <String>['@skia//:skia_headers']),
  // Skia's own GN for the config that hides ICU's C++ API from skunicode.
  ConvertedFile('//flutter/third_party/skia/third_party/icu/config'),
  ConvertedFile(
    '//flutter/third_party/skia/src/partition_alloc',
    implicitDeps: <String>['@skia//:skia_headers'],
  ),
  // Skia's codec and font dependencies: small GN files (in the synced tree,
  // in the engine's secondary source tree, or in the engine itself over a
  // synced `src/`), each over a tree whose headers GN never declares.
  ConvertedFile(
    '//flutter/third_party/libpng',
    implicitDeps: <String>['@libpng//:libpng_headers'],
    appendix: '''
cc_library(
    name = "libpng_headers",
    hdrs = glob(["**/*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/libwebp',
    implicitDeps: <String>['@libwebp//:libwebp_headers'],
    appendix: '''
cc_library(
    name = "libwebp_headers",
    hdrs = glob(["**/*.h"]),
    # sharpyuv_cpu.c includes the CPU detection source.
    textual_hdrs = ["src/dsp/cpu.c"],
)
''',
  ),
  // OCMock, the Objective-C suites' mocks (framework_common_unittests,
  // flutter_desktop_darwin_unittests, and iOS's ios_test_flutter, which
  // links the dylib): `ocmock_src` an
  // Objective-C source_set with the `Source` directory as an all-dependent
  // config and the visibility config removed, `ocmock` the complete archive
  // of it that the suites link -- a cc_library of its dependencies here
  // (linkedStaticLibraries) --, `ocmock_shared` its dylib.
  ConvertedFile(
    '//flutter/third_party/ocmock',
    condition: 'is_ios || is_mac',
    linkedStaticLibraries: <String>{'ocmock'},
    // A dependent of the dylib (ios_test_flutter) includes `<OCMock/OCMock.h>`
    // through ocmock_src's all-dependent config (the Source include
    // directory), which reaches it as `interface_deps` of ocmock_shared's
    // cc_import; the header files themselves are ocmock_src's, a private
    // dependency of the dylib, so the headers library below joins the
    // interface.
    interfaceDeps: <String, List<String>>{
      'ocmock_shared': <String>['@ocmock//:ocmock_headers'],
    },
    appendix: '''
# The headers as the iOS embedding's XCTest project reads them out of the
# checkout (testing/ios/IosUnitTests: `<OCMock/OCMock.h>` under the Source
# directory as a system header path).
filegroup(
    name = "headers",
    srcs = glob(["Source/OCMock/*.h"]),
)

# The headers as a dependent of the dylib includes them (ios_test_flutter:
# `<OCMock/OCMock.h>` under the Source include directory of ocmock_src's
# all-dependent config), for ocmock_shared's interface.
cc_library(
    name = "ocmock_headers",
    hdrs = glob(["Source/OCMock/*.h"]),
    includes = ["Source"],
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/wuffs',
    implicitDeps: <String>['@wuffs//:wuffs_headers'],
    // Wuffs is a single-file library: its .c is the header its users
    // include, and what the `wuffs` target compiles with WUFFS_IMPLEMENTATION.
    appendix: '''
cc_library(
    name = "wuffs_headers",
    textual_hdrs = ["release/c/wuffs-v0.3.c"],
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/expat',
    implicitDeps: <String>['@expat//:expat_headers'],
    // expat_config comes from the secondary source tree, mirrored into the
    // repository beside the GN file; xmltok.c includes two .c files.
    appendix: '''
cc_library(
    name = "expat_headers",
    hdrs = glob([
        "expat/lib/*.h",
        "expat_config/*.h",
    ]),
    textual_hdrs = [
        "expat/lib/xmltok_impl.c",
        "expat/lib/xmltok_ns.c",
    ],
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/freetype2',
    implicitDeps: <String>['@freetype2//:freetype2_headers'],
    // FreeType's amalgamated sources (ftbase.c, sfnt.c, ...) include the
    // other .c files of their directories.
    appendix: '''
cc_library(
    name = "freetype2_headers",
    hdrs = glob(["include/**/*.h"]),
    textual_hdrs = glob([
        "src/**/*.c",
        "src/**/*.h",
    ]),
)
''',
  ),
  // Google's cpu_features (the src/ subtree is the synced repository, the
  // GN file the engine's): the NDK-compatible cpu-features.c that libwebp
  // reads on Android. Its public headers sit under src/include, the
  // compatibility header under src/ndk_compat, and the .inl files the
  // implementations include beside them.
  ConvertedFile(
    '//flutter/third_party/cpu_features',
    implicitDeps: <String>['@cpu_features//:cpu_features_headers'],
    appendix: '''
cc_library(
    name = "cpu_features_headers",
    hdrs = glob([
        "src/include/**/*.h",
        "src/ndk_compat/*.h",
    ]),
    textual_hdrs = glob(["src/src/*.inl"]),
)

# What a GN build reads of this tree (the Dart wrap's zlib, under Android).
filegroup(
    name = "build_tree",
    srcs = ["BUILD.gn"] + glob(
        ["src/**"],
        exclude = [
            "**/.git/**",
            "**/BUILD.bazel",
        ],
    ),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/libjpeg-turbo',
    implicitDeps: <String>['@libjpeg-turbo//:libjpeg_headers'],
    // jdcolor.c, jdhuff.c and friends include the .c files that hold their
    // colour-space and Huffman table variants.
    appendix: '''
cc_library(
    name = "libjpeg_headers",
    hdrs = glob(["src/**/*.h"]),
    textual_hdrs = glob(["src/*.c"]),
)
''',
  ),
  // The shader compiler's dependencies: the engine's
  // GN in the secondary source tree over synced trees it names by absolute
  // path (`$source_root/...`), and SPIRV-Headers' own GN.
  ConvertedFile('//third_party/inja'),
  // Brotli's decoder (FreeType's WOFF2 support, the web build's
  // flutter_use_freetype_woff2), over a tree whose headers GN never
  // declares: the public ones under c/include, the decoder's own beside its
  // sources.
  ConvertedFile(
    '//third_party/brotli',
    implicitDeps: <String>['@brotli//:brotli_headers'],
    appendix: '''
cc_library(
    name = "brotli_headers",
    hdrs = glob(["c/**/*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/json',
    implicitDeps: <String>['@json//:flutter_root_headers'],
    // Engine code includes json by its path under //flutter
    // ("third_party/json/include/nlohmann/json.hpp"), which GN's
    // //flutter:config resolves on disk. The view under that path travels
    // with the dependency: a target that includes it depends on json, as
    // `gn check` asks.
    appendix: '''
cc_library(
    name = "flutter_root_headers",
    hdrs = glob(["include/**/*.hpp"]),
    include_prefix = "third_party/json",
)
''',
  ),
  ConvertedFile('//third_party/spirv_cross_flutter'),
  ConvertedFile(
    '//flutter/third_party/flatbuffers',
    implicitDeps: <String>['@flatbuffers//:flatbuffers_headers'],
    // The GN lists leave out headers the sources include (src/idl_gen_text.h
    // and friends).
    appendix: '''
cc_library(
    name = "flatbuffers_headers",
    hdrs = glob([
        "grpc/src/compiler/*.h",
        "include/**/*.h",
        "src/*.h",
    ]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/spirv-headers/src',
    implicitDeps: <String>['@spirv-headers//:headers'],
    // The GN target lists eleven headers; SPIRV-Tools and glslang include
    // others (spirv.hpp11, the extended instruction set headers). The
    // actions of SPIRV-Tools read the grammars and the registry from here.
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
    ]),
    includes = ["include"],
    textual_hdrs = glob(["include/**/*.hpp11"]),
)

exports_files(glob(["include/**"]))
''',
  ),
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/vulkan-headers/src',
    implicitDeps: <String>['@vulkan-headers//:headers'],
    // The GN target lists nineteen headers; vulkan.h includes the platform
    // headers the config's defines select (vulkan_xcb.h, vulkan_wayland.h)
    // and vulkan.hpp its generated companions, none of them listed.
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
    ]),
    includes = ["include"],
)
''',
  ),
  // The two Khronos trees whose GN runs scripts (tables and headers
  // generated from SPIRV-Headers' grammars; glslang's build info): their
  // action() targets become gn_action rules.
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/spirv-tools/src',
    implicitDeps: <String>['@spirv-tools//:headers'],
    // Eight headers under source/ (val/instruction.h, the precompiled
    // header stubs, diff/) are in no GN list. The tree's root as an
    // include directory (root_include) is what the Vulkan validation
    // layer's GN lists (vvl_glslang_dir; includeDirLibraries).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
        "source/**/*.h",
    ]),
)

cc_library(
    name = "root_include",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
        "source/**/*.h",
    ]),
    includes = ["."],
)
''',
  ),
  // The Vulkan validation layer (VkLayer_khronos_validation: the engine's
  // GN in the secondary tree over the synced tree) and the layer-settings
  // library of vulkan-utility-libraries it links. The Android embedding's
  // debug jar packs the layer for arm64, built at API level 26.
  ConvertedFile(
    '//third_party/vulkan_validation_layers',
    // The group over the layer (its data_deps): a group of files, which the
    // Android embedding's jar action depends on.
    filesGroups: <String>{'vulkan_validation_layers'},
    skip: <String, String>{
      'vulkan_stateless_validation_config':
          'a config of compiler flags that no target lists (a remnant of the upstream file)',
    },
    implicitDeps: <String>['@vulkan_validation_layers//:headers'],
    // The headers the layer's sources include beyond GN's list (the
    // generated ones under layers/vulkan/generated, the externals).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["layers/**/*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/vulkan-utility-libraries/src',
    implicitDeps: <String>['@vulkan-utility-libraries//:headers'],
    // GN lists some of the public headers; the sources include others
    // (vk_small_containers.hpp).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
        "src/**/*.hpp",
    ]),
)
''',
  ),
  // SwiftShader (Vulkan on the CPU): the GPU suites' driver
  // (libvk_swiftshader.so and its ICD manifest) and the static one
  // flutter_tester and the Vulkan surface's suite link, from the tree's own
  // GN -- the driver, its pipeline and device, the Reactor JIT on Subzero
  // (x64) or LLVM (arm64), marl, and its own SPIRV-Tools and SPIRV-Headers.
  // The engine's labels for it are gl_wrap's facades, which take these
  // targets on Linux, on a Mac and on Windows (where the driver is
  // vk_swiftshader.dll, linked with the module definition file that is
  // among its sources there).
  ConvertedFile(
    '//flutter/third_party/swiftshader',
    // The root group's data_deps, the driver and its manifest: a group of
    // files.
    filesGroups: <String>{'swiftshader'},
    skip: <String, String>{
      'swiftshader_config':
          'a config of compiler flags, and on Windows one define, which every SwiftShader target '
          "lists through swiftshader.gni's templates: the tables carry it (configEffects)",
    },
    // The include roots the packages below name from under them (Bazel's
    // `includes` is package-relative; includeDirLibraries), and the trees
    // that have no GN file of their own -- Subzero and the LLVM subset under
    // it, which src/Reactor compiles, and the ASTC codec, which src/Device
    // does -- as files and include roots. src/ as an include root is every
    // header under it ("System/Debug.hpp", "Vulkan/VkImage.hpp"), whichever
    // GN target lists the header or none: the packages' headers libraries.
    appendix: '''
cc_library(
    name = "src_include",
    includes = ["src"],
    deps = [
        "//src/Device:headers",
        "//src/Pipeline:headers",
        "//src/Reactor:headers",
        "//src/System:headers",
        "//src/Vulkan:headers",
        "//src/WSI:headers",
    ],
)

cc_library(
    name = "include",
    hdrs = glob(["include/**"]),
    includes = ["include"],
)

exports_files(glob([
    "third_party/astc-encoder/Source/**",
    "third_party/llvm-subzero/**",
    "third_party/subzero/**",
]))

cc_library(
    name = "subzero_include",
    hdrs = glob([
        "third_party/llvm-subzero/include/**",
        "third_party/llvm-subzero/lib/**/*.h",
        "third_party/llvm-subzero/lib/**/*.inc",
        "third_party/subzero/pnacl-llvm/include/**",
        "third_party/subzero/src/**/*.def",
        "third_party/subzero/src/**/*.h",
    ]),
    includes = [
        # do not sort
        "third_party/subzero",
        "third_party/subzero/pnacl-llvm/include",
        "third_party/llvm-subzero/include",
    ],
)

cc_library(
    name = "llvm_subzero_linux_include",
    hdrs = glob(["third_party/llvm-subzero/build/Linux/include/**"]),
    includes = ["third_party/llvm-subzero/build/Linux/include"],
)

cc_library(
    name = "llvm_subzero_macos_include",
    hdrs = glob(["third_party/llvm-subzero/build/MacOS/include/**"]),
    includes = ["third_party/llvm-subzero/build/MacOS/include"],
)

cc_library(
    name = "llvm_subzero_windows_include",
    hdrs = glob(["third_party/llvm-subzero/build/Windows/include/**"]),
    includes = ["third_party/llvm-subzero/build/Windows/include"],
)

cc_library(
    name = "astc_encoder_include",
    hdrs = glob(["third_party/astc-encoder/Source/*.h"]),
    includes = ["third_party/astc-encoder/Source"],
)
''',
  ),
  // The packages under src/: GN lists some of their headers and names
  // none of the dependencies the includes cross (Reactor lists no header at
  // all), so each package has a library of its headers, which its own
  // targets depend on and the src/ include root carries (the root's
  // appendix).
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/Device',
    implicitDeps: <String>['@swiftshader//src/Device:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.hpp"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/Pipeline',
    implicitDeps: <String>['@swiftshader//src/Pipeline:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.hpp"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/Reactor',
    implicitDeps: <String>['@swiftshader//src/Reactor:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "*.hpp",
        "*.inl",
    ]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/System',
    implicitDeps: <String>['@swiftshader//src/System:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["**/*.hpp"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/Vulkan',
    implicitDeps: <String>['@swiftshader//src/Vulkan:headers'],
    // The driver as a complete static library, which flutter_tester and the
    // Vulkan surface's suite link (through gl_wrap's facade): a library of
    // the same objects.
    linkedStaticLibraries: <String>{'swiftshader_libvulkan_static'},
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "**/*.h",
        "**/*.hpp",
    ]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/src/WSI',
    implicitDeps: <String>['@swiftshader//src/WSI:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.hpp"]),
)
''',
  ),
  // SwiftShader's own copies of marl, SPIRV-Headers and SPIRV-Tools (the
  // engine's are @spirv-headers and @spirv-tools, at other revisions), and
  // the LLVM its Reactor JIT is built on where Subzero has no backend
  // (arm64): the headers GN leaves out, and the include roots other
  // packages name (includeDirLibraries).
  ConvertedFile(
    '//flutter/third_party/swiftshader/third_party/marl',
    implicitDeps: <String>['@swiftshader//third_party/marl:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "include/marl/*.h",
        "src/*.h",
    ]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/third_party/SPIRV-Headers',
    // The GN target lists eleven headers; SPIRV-Tools includes others
    // (spirv.hpp11, the extended instruction set headers), and its actions
    // read the grammars and the registry from here.
    appendix: '''
cc_library(
    name = "include",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
    ]),
    includes = ["include"],
    textual_hdrs = glob(["include/**/*.hpp11"]),
)

exports_files(glob(["include/**"]))
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/third_party/SPIRV-Tools',
    implicitDeps: <String>['@swiftshader//third_party/SPIRV-Tools:headers'],
    appendix: '''
cc_library(
    name = "include",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
    ]),
    includes = ["include"],
)

cc_library(
    name = "headers",
    hdrs = glob([
        "include/**/*.h",
        "include/**/*.hpp",
        "source/**/*.h",
    ]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/swiftshader/third_party/llvm-16.0',
    implicitDeps: <String>['@swiftshader//third_party/llvm-16.0:headers'],
    // GN lists LLVM's sources alone: the headers, and the tables its build
    // would generate (configs/), are these libraries -- one of everything
    // for the package's own compiles, and one per include root for the
    // Reactor's (src/Reactor names them as include directories).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "configs/**",
        "llvm/include/**/*.def",
        "llvm/include/**/*.h",
        "llvm/include/**/*.inc",
        "llvm/lib/**/*.def",
        "llvm/lib/**/*.h",
        "llvm/lib/**/*.inc",
    ]),
)

cc_library(
    name = "llvm_include",
    hdrs = glob([
        "llvm/include/**/*.def",
        "llvm/include/**/*.h",
        "llvm/include/**/*.inc",
    ]),
    includes = ["llvm/include"],
)

cc_library(
    name = "configs_common_include",
    hdrs = glob(["configs/common/include/**"]),
    includes = ["configs/common/include"],
)

cc_library(
    name = "configs_linux_include",
    hdrs = glob(["configs/linux/include/**"]),
    includes = ["configs/linux/include"],
)

cc_library(
    name = "configs_android_include",
    hdrs = glob(["configs/android/include/**"]),
    includes = ["configs/android/include"],
)

cc_library(
    name = "configs_darwin_include",
    hdrs = glob(["configs/darwin/include/**"]),
    includes = ["configs/darwin/include"],
)

cc_library(
    name = "configs_windows_include",
    hdrs = glob(["configs/windows/include/**"]),
    includes = ["configs/windows/include"],
)
''',
  ),
  // ANGLE (OpenGL ES over Vulkan, over the desktop's GL, over Metal and
  // over Direct3D 11): libEGL_static and libGLESv2_static, which the GPU
  // suites and flutter_tester link, and the shared libEGL and libGLESv2,
  // which a Mac's golden suite opens by name -- from the tree's own GN: the
  // libraries, the translator and the preprocessor, and the backends of the
  // three hosts that build it (Vulkan on all, the desktop's GL on Linux and
  // Windows, Metal on a Mac, where tools/gn turns the GL one off, Direct3D
  // 11 on Windows). The files are evaluated for those hosts alone
  // (angleHosts). The engine's labels for the libraries are gl_wrap's
  // facades, which take these targets.
  ConvertedFile(
    '//flutter/third_party/angle',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    // The shared libraries are defined on every platform, and the engine
    // reaches them on a Mac alone (its golden suite): a Mac's, so that no
    // target stands where nothing builds it.
    targetConditions: <String, String>{
      'libEGL': 'is_mac',
      'libEGL_egl_loader': 'is_mac',
      'libGLESv2': 'is_mac',
    },
    skip: <String, String>{
      'xxhash_fuzzer': 'a fuzzer (fuzzer_test(), which no engine build has)',
      'translator_fuzzer': 'a fuzzer (which no engine build has)',
      'copy_compiler_dll': _angleD3dCompiler,
      'angle': _angleSharedLibrary,
      'libGLESv1_CM': _angleSharedLibrary,
      'libANGLE_with_capture': _angleFrameCapture,
      'angle_capture_common': _angleFrameCapture,
      'angle_frame_capture_shared': _angleFrameCapture,
      'angle_json_serializer': _angleFrameCapture,
      'libGLESv2_capture_complement': _angleFrameCapture,
      'libANGLE_vulkan_secondaries': _angleSecondaries,
      'libANGLE_vulkan_secondaries_with_capture': _angleSecondaries,
      'libEGL_vulkan_secondaries': _angleSecondaries,
      'libGLESv2_vulkan_secondaries': _angleSecondaries,
      'angle_shader_translator':
          "the translator's command-line tool, which nothing of the engine's runs",
      'libfeature_support':
          'the feature-support library (a shared library over jsoncpp), which nothing the '
          'engine builds reaches',
      'opencl_no_pragma_messages':
          'a config of compiler flags for the OpenCL front end, which is off (angle_enable_cl): '
          'no target lists it',
      'angle_translator_ir':
          'the config of the IR translator, which is off (angle_ir): its include directories '
          "are of Chromium's generated tree",
    },
    // What the overlay that stood here before the conversion had (the
    // Khronos headers ANGLE ships, which Impeller's GLES backend compiles
    // against on every platform), and the include roots the packages below
    // name from under them (Bazel's `includes` is package-relative;
    // includeDirLibraries). GN's lists do not carry every header along the
    // dependency edges the includes cross (angle_common includes the
    // translator's <GLSLANG/ShaderLang.h> and depends on nothing that lists
    // it), so every target takes the tree's headers from one library:
    // include/ and src/ here, and the packages' headers libraries.
    appendix: '''
# gles_config's include directory, as a library for its dependents; also
# config("external_config") for dependents outside this repository, the same
# directory with its headers.
cc_library(
    name = "headers",
    hdrs = glob(["include/**/*.h"]),
    includes = ["include"],
)

# For the GN targets that list ANGLE's headers among their sources.
exports_files(glob(["include/**/*.h"]))

cc_library(
    name = "all_headers",
    hdrs = glob([
        "include/**/*.h",
        "src/**/*.h",
        "src/**/*.inc",
    ]),
    deps = [
        "//src/common/linux:headers",
        "//src/common/spirv:headers",
        "//src/common/vulkan:headers",
        "//src/libANGLE/renderer/d3d:headers",
        "//src/libANGLE/renderer/gl:headers",
        "//src/libANGLE/renderer/metal:headers",
        "//src/libANGLE/renderer/vulkan:headers",
        "//src/third_party/volk:headers",
    ],
)

cc_library(
    name = "src_include",
    includes = ["src"],
    deps = [":all_headers"],
)

cc_library(
    name = "khronos_include",
    includes = ["src/third_party/khronos"],
    deps = [":all_headers"],
)
''',
  ),
  // The packages under src/: each with a library of its headers, which the
  // src/ include root carries (the root's appendix), and with the sources
  // exported that the root file's targets list from here (the libraries'
  // platform sources; the program version's hash, which reads every source
  // that shapes a program binary).
  ConvertedFile(
    '//flutter/third_party/angle/src/common/vulkan',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    uncarriedDataDeps: <String, String>{
      'angle_libvulkan': _angleLoaderAtRunTime,
      'angle_vulkan_entry_points': _angleLoaderAtRunTime,
      'lunarg_vulkantools':
          "the API dump layer of a debug build, which no suite of the engine's loads",
    },
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/angle/src/common/spirv',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/angle/src/libANGLE/renderer/vulkan',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "**/*.h",
        "**/*.inc",
    ]),
)

exports_files(glob([
    "**/*.cpp",
    "**/*.h",
]))
''',
  ),
  ConvertedFile(
    '//flutter/third_party/angle/src/libANGLE/renderer/gl',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["**/*.h"]),
)

exports_files(glob([
    "**/*.cpp",
    "**/*.h",
]))
''',
  ),
  // The Metal backend, a Mac's (GN reaches the file under
  // angle_enable_metal): its sources are Objective-C++, and three actions
  // compile its internal shaders with the Metal toolchain of the host's
  // Xcode (`xcrun metal`, `xcrun metallib`) into a header. The root file's
  // program version hashes its sources, which it therefore exports.
  ConvertedFile(
    '//flutter/third_party/angle/src/libANGLE/renderer/metal',
    assume: angleHosts,
    condition: 'is_mac',
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["**/*.h"]),
)

exports_files(glob([
    "**/*.cpp",
    "**/*.h",
    "**/*.mm",
]))
''',
  ),
  // The Direct3D backends, Windows' (GN reaches the file under
  // angle_enable_d3d9 or angle_enable_d3d11; the engine's build has the
  // second): the code both share and the Direct3D 11 renderer, whose
  // shaders are the tree's own compiled headers.
  ConvertedFile(
    '//flutter/third_party/angle/src/libANGLE/renderer/d3d',
    assume: angleHosts,
    condition: 'is_win',
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "**/*.h",
        "**/*.inc",
    ]),
)

exports_files(glob([
    "**/*.cpp",
    "**/*.h",
]))
''',
  ),
  ConvertedFile(
    '//flutter/third_party/angle/src/third_party/volk',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.h"]),
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/angle/src/common/linux',
    assume: angleHosts,
    implicitDeps: <String>['@angle//:all_headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["*.h"]),
)

exports_files(glob([
    "*.cpp",
    "*.h",
]))
''',
  ),
  // The Khronos Vulkan loader (libvulkan.so.1 on Linux, libvulkan.dylib on a
  // Mac, which ANGLE and GLFW open in the GPU suites: gl_wrap's product),
  // from the tree's own GN.
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/vulkan-loader/src',
    implicitDeps: <String>['@vulkan-loader//:headers'],
    // A Mac's ANGLE links the loader directly (angle.gni's
    // angle_shared_libvulkan is false there), so its users load the dylib by
    // the name the dylib gives itself: GN's `./libvulkan.dylib`, the path of
    // its link, which dyld resolves against the working directory -- GN's
    // build directory, where run_tests.py runs the suites. Bazel runs a test
    // from its runfiles tree with the loader beside the binary, which
    // `@rpath/libvulkan.dylib` finds through the binary's @loader_path rpath
    // (without it: `Library not loaded: ./libvulkan.dylib`).
    installNames: <String, String>{'libvulkan': '@rpath/libvulkan.dylib'},
    // loader.c includes generated/vk_loader_extensions.c, a source no GN
    // list names (ninja finds it through the depfile; a sandboxed compile
    // has to be given it).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["loader/**/*.h"]),
    textual_hdrs = ["loader/generated/vk_loader_extensions.c"],
)
''',
  ),
  ConvertedFile(
    '//flutter/third_party/vulkan-deps/glslang/src',
    implicitDeps: <String>['@glslang//:headers'],
    // The GN lists leave out headers the sources include
    // (MachineIndependent/span.h, StandAlone/Worklist.h).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "SPIRV/*.h",
        "StandAlone/*.h",
        "glslang/**/*.h",
    ]),
    textual_hdrs = glob(["SPIRV/*.hpp11"]),
)
''',
  ),
  // re2 as the engine builds it (secondary tree); the util/ headers its
  // sources include are in no list. Engine code includes re2 by its path
  // under the engine's source root ("flutter/third_party/re2/re2/re2.h"),
  // which GN's `-I//` resolves on disk; that view travels with the
  // dependency, as for json.
  ConvertedFile(
    '//flutter/third_party/re2',
    implicitDeps: <String>['@re2//:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "re2/*.h",
        "util/*.h",
    ]),
    deps = [":engine_root_headers"],
)

cc_library(
    name = "engine_root_headers",
    hdrs = glob(["re2/*.h"]),
    include_prefix = "flutter/third_party/re2",
)
''',
  ),
  // shaderc as the engine builds it: the secondary tree's GN over the synced
  // tree, on glslang and SPIRV-Tools.
  ConvertedFile(
    '//third_party/shaderc_flutter',
    implicitDeps: <String>['@shaderc//:headers'],
    // The engine's lists leave out headers the sources include
    // (libshaderc_util/shader_stage.h).
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "libshaderc/include/**/*.h",
        "libshaderc/include/**/*.hpp",
        "libshaderc/src/*.h",
        "libshaderc_util/include/**/*.h",
        "libshaderc_util/src/*.h",
    ]),
    textual_hdrs = glob(["libshaderc_util/include/**/*.inc"]),
)
''',
  ),
  // harfbuzz as the engine builds it (secondary tree); its sources include
  // the .hh headers beside them, which no list names, and some include other
  // .cc files (hb-common.cc includes hb-static.cc; the amalgamation
  // harfbuzz.cc includes them all).
  ConvertedFile(
    '//flutter/third_party/harfbuzz',
    implicitDeps: <String>['@harfbuzz//:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "src/**/*.h",
        "src/**/*.hh",
    ]),
    textual_hdrs = glob(["src/**/*.cc"]),
)
''',
  ),
  // google/benchmark as the engine builds it (secondary tree): the GN list
  // names src/ alone; the public headers under include/benchmark, which the
  // config's include directory serves, ride the dependency -- under their
  // path from the engine's source root too ("third_party/benchmark/include/
  // benchmark/benchmark.h", txt's benchmark runner's spelling), as for
  // libtess2.
  ConvertedFile(
    '//flutter/third_party/benchmark',
    implicitDeps: <String>['@benchmark//:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["include/benchmark/*.h"]),
    deps = [":flutter_root_headers"],
)

cc_library(
    name = "flutter_root_headers",
    hdrs = glob(["include/benchmark/*.h"]),
    include_prefix = "third_party/benchmark",
)
''',
  ),
  // libtess2 as the engine builds it (secondary tree). Engine code includes
  // it by its path under //flutter ("third_party/libtess2/Include/
  // tesselator.h"); the view travels with the dependency, as for json.
  ConvertedFile(
    '//third_party/libtess2',
    implicitDeps: <String>['@libtess2//:flutter_root_headers'],
    appendix: '''
cc_library(
    name = "flutter_root_headers",
    hdrs = ["Include/tesselator.h"],
    include_prefix = "third_party/libtess2",
)
''',
  ),
  // VulkanMemoryAllocator: one header, listed by the secondary tree's GN;
  // its config's include directory and defines ride the dependency.
  ConvertedFile('//flutter/third_party/vulkan_memory_allocator'),
  // GLFW as the engine builds it (secondary tree): the platform sources
  // include internal headers no list names (internal.h, platform.h,
  // mappings.h, ...); the playground's GLES backend includes the public
  // header by its path under //flutter ("third_party/glfw/include/GLFW/
  // glfw3.h"), which rides the dependency as for libtess2.
  ConvertedFile(
    '//flutter/third_party/glfw',
    implicitDeps: <String>['@glfw//:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob(["src/*.h"]),
    deps = [":flutter_root_headers"],
)

cc_library(
    name = "flutter_root_headers",
    hdrs = glob(["include/GLFW/*.h"]),
    include_prefix = "third_party/glfw",
)
''',
  ),
  // Dear ImGui as the engine builds it (secondary tree); the playground
  // includes it by its path under //flutter ("third_party/imgui/imgui.h",
  // "third_party/imgui/backends/imgui_impl_glfw.h"), and imgui.cpp includes
  // imconfig.h, which no list names.
  ConvertedFile(
    '//flutter/third_party/imgui',
    implicitDeps: <String>['@imgui//:headers'],
    appendix: '''
cc_library(
    name = "headers",
    hdrs = glob([
        "*.h",
        "backends/imgui_impl_glfw.h",
    ]),
    deps = [":flutter_root_headers"],
)

cc_library(
    name = "flutter_root_headers",
    hdrs = glob([
        "*.h",
        "backends/imgui_impl_glfw.h",
    ]),
    include_prefix = "third_party/imgui",
)
''',
  ),
];

/// The manifest entry for a GN directory, from either list.
ConvertedFile? manifestEntry(String gnPackage) {
  for (final file in <ConvertedFile>[...convertedFiles, ...fetchTimeFiles]) {
    if (file.gnPackage == gnPackage) {
      return file;
    }
  }
  return null;
}

/// The hand-written packages of the main repository whose files a generated
/// file may name (the generated packages are [convertedFiles]).
/// Hand-written files that repeat a list of their GN file: the Dart test
/// packages' `tests` (GN's `foreach` over it, which the evaluator does not
/// unroll). The converter checks that the two lists agree in every run
/// (mirroredListMismatches), so that a test added to GN's list is missed by
/// no one. GN package to the list's name.
const Map<String, MirroredList> mirroredLists = <String, MirroredList>{
  '//flutter/testing/dart': MirroredList('tests'),
  '//flutter/testing/dart/vm_service': MirroredList('tests'),
  '//flutter/testing/smoke_test_failure': MirroredList('tests'),
};

const Set<String> handWrittenPackages = <String>{
  'engine/src',
  // GN's //build: its files are inputs of the wrapped GN builds, and
  // build/android/gyp's scripts the Android embedding's actions.
  'engine/src/build',
  'engine/src/flutter',
  // //flutter/build: the engine's GN additions (wrapped builds' inputs),
  // zip_bundle.gni's script, and android_artifacts.py.
  'engine/src/flutter/build',
  'engine/src/flutter/impeller/tools',
  'engine/src/flutter/lib/snapshot',
  // The web engine's sources (web_sdk/BUILD.gn's sdk_rewriter inputs and API
  // files) and its unit tests.
  'engine/src/flutter/lib/web_ui',
  'engine/src/flutter/shell/vmservice',
  // The Dart tests under flutter_tester: GN's foreach over the test list and
  // run_tests.py's run matrix, which GN does not have.
  'engine/src/flutter/testing/dart',
  'engine/src/flutter/testing/dart/vm_service',
  // run_tests.py's smoke test (fail_test.dart), the same shape.
  'engine/src/flutter/testing/smoke_test_failure',
  // The iOS embedding's XCTest project, which xcodebuild builds and runs on
  // a simulator (run_tests.py --type objc): a directory with no GN file.
  'engine/src/flutter/testing/ios',
  // The Linux embeddings' system libraries: GN's foreach over pkg_config()
  // templates, each an exec_script of pkg-config against the sysroot, whose
  // answers the file holds.
  'engine/src/flutter/shell/platform/linux/config',
  'engine/src/flutter/third_party',
};

/// The main repository's layout: its packages are the generated ones and
/// [handWrittenPackages], so that a file of another package (a font under
/// //flutter/txt as a fixture of display_list) is labelled through it.
final OutputLayout mainRepositoryLayout = OutputLayout.main(
  packages: <String>{
    for (final ConvertedFile file in convertedFiles) 'engine/src/${file.gnPackage.substring(2)}',
    ...handWrittenPackages,
  },
);
