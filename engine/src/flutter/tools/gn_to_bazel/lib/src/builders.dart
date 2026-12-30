// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The Linux, Mac and Windows builds of `ci/builders/*.json` -- the Linux
/// x64 host's own, the web's, the Linux arm64 cross builds', Android's, the
/// Mac's (its host builds for either CPU and its `--mac` builds) and a
/// Windows x64 host's own -- as Bazel configurations and install targets.
///
/// Each builder file describes builds: a `tools/gn` flag list, the ninja
/// targets to build, the archives to upload, the tests to run. The Bazel
/// build has settings for some of what the flags set (the runtime mode, the
/// compilation mode, the target platform) and assumptions for the rest;
/// this module turns each build into a `--config=<name>` of a
/// generated bazelrc (`ci/builders/configs.bazelrc`, which the root
/// `.bazelrc` imports) when every flag maps, and into an `install` target
/// of a generated BUILD file (`ci/builders/BUILD.bazel`) over the Bazel
/// counterparts of its ninja targets, installing into GN's build directory
/// (`--target-dir`, or the directory tools/gn names for the flags). A flag
/// the Bazel build cannot express yet costs the build its configuration,
/// with the reason on record in the generated file; a ninja target with no
/// Bazel counterpart is listed the same way.
///
/// The Mac's builds (the `mac_*.json` files and local_engine.json's `macos/`
/// builds) are always a platform of the Bazel build: GN's `--mac-cpu` names
/// the CPU a Mac builds for, x64 unless given, rather than the Mac's own --
/// a Mac's `host_debug` is an x64 build on an arm64 bot -- so each gets
/// `--platforms` for its CPU, where a Linux host build gets none. A Mac
/// build with a Linux build's name is the same configuration when its
/// flags, ninja targets and tests are the same (the web's `wasm_release`,
/// the developer's Android builds) and keeps its OS otherwise:
/// `mac_host_debug`, the configuration, the install and the suite alike.
///
/// A Windows machine's builds (the `windows_*.json` files and
/// local_engine.json's `windows/` builds) are the Windows platform of
/// `--windows-cpu`, x64 unless given, and are named the same way:
/// `windows_host_debug`. The Bazel build has that machine's own builds, for
/// x64 and for arm64; the Android builders' host tools are listed without a
/// configuration.
library;

import 'dart:convert';

import 'package:engine_build_configs/engine_build_configs.dart';
import 'package:path/path.dart' as p;

import 'bazel_mapping.dart';
import 'gn_eval.dart';
import 'manifest.dart';
import 'starlark_emitter.dart';

/// What a `tools/gn` flag amounts to under Bazel.
enum GnFlagEffect {
  /// `--runtime-mode <mode>`: the runtime mode setting.
  runtimeMode,

  /// `--unoptimized`: `-c dbg`, GN's `is_debug` build (`-O0 -g2`); its
  /// absence is `-c opt`. (Bazel's default mode, fastbuild, is -O0 with line
  /// tables only, which no GN build is: a configuration names dbg so that
  /// a developer's host_debug_unopt debugs as GN's does.)
  unoptimized,

  /// `--target-dir <dir>`: the build directory under engine/src/out.
  buildDirectory,

  /// `--web`: a target platform the Bazel build has, which the
  /// configuration's `--platforms` names ([GnFlag.bazelFlag]).
  platform,

  /// `--target-os <os>`, `--linux-cpu <cpu>`, `--android`,
  /// `--android-cpu <cpu>`, `--mac`, `--mac-cpu <cpu>`: the target, from
  /// which [BuilderBuild.of] decides the platform (the Linux arm64 cross
  /// build, the Android CPUs of [androidPlatforms] and the Mac's CPUs of
  /// [macosPlatforms] are platforms; an Android CPU without one is a flag
  /// the build cannot express; another OS is out of scope; Linux on the
  /// host's CPU is the host's own build; a Mac's host build is the
  /// platform of its `--mac-cpu`, x64 unless given).
  target,

  /// `--lto`/`--no-lto`: whether the optimized build compiles and links
  /// with LTO: the `lto` setting for the clang toolchains (Linux, Android,
  /// macOS and iOS, where [appleLtoObjectFlag] goes with it); the wasm
  /// platform's optimized build always has it.
  lto,

  /// `--thin-lto`/`--no-thin-lto`: which LTO a build with LTO has, ThinLTO
  /// or full: the `thin_lto` setting beside `lto`. Nothing in a build
  /// without LTO (tools/gn passes use_thin_lto under enable_lto alone), and
  /// nothing for the wasm platform (tools/gn reads no LTO flag for the web).
  thinLto,

  /// `--stripped`/`--no-stripped`: tools/gn's stripped_symbols, whether the
  /// shared libraries a build ships are stripped (executables always are);
  /// the `stripped` setting for the Linux and Android platforms (tools/gn's
  /// default is on, except for Android), nothing for the wasm platform,
  /// whose toolchain strips nothing.
  stripped,

  /// A flag the Bazel build has a setting for ([GnFlag.bazelFlag]).
  setting,

  /// `--gn-args=<name>=<value>`: a setting when [gnArguments] has the
  /// argument, unsupported otherwise.
  gnArgument,

  /// What the generated files assume already (the prebuilt Dart SDK).
  assumed,

  /// Infrastructure, or something a configuration cannot carry (targets).
  ignored,

  /// Something the Bazel build has no setting for yet.
  unsupported,

  /// `--enable-vulkan-validation-layers`: impeller_enable_vulkan_validation_layers
  /// forced on, which GN's default formula (impeller/tools/args.gni) has on
  /// for the debug runtime mode on arm64 already -- the Bazel build follows
  /// the formula (a select() in the Android shell's file) and has no setting
  /// to force it elsewhere: supported where the formula agrees, unsupported
  /// otherwise. (vulkan/config.gni's enable_vulkan_validation_layers, which
  /// the flag sets too, is read by Fuchsia's files alone.)
  validationLayers,

  /// A platform the Bazel build has none for yet (Fuchsia, iOS, Windows):
  /// the build is out of scope.
  otherPlatform,
}

/// One `tools/gn` flag.
final class GnFlag {
  const GnFlag(
    this.effect, {
    this.takesValue = false,
    this.note,
    this.bazelFlag,
    this.alongside = const <String>[],
  });

  final GnFlagEffect effect;

  /// Whether the flag takes the next argument (or `=value`) as its value.
  final bool takesValue;

  /// Why it is assumed, ignored or unsupported.
  final String? note;

  /// The Bazel flag a [GnFlagEffect.setting] flag amounts to, or the
  /// `--platforms` of a [GnFlagEffect.platform] one.
  final String? bazelFlag;

  /// Bazel options the configuration carries besides [bazelFlag]: what the
  /// setting implies for the run that `tools/gn` has no flag for.
  final List<String> alongside;
}

/// The Bazel platforms a build's flags select: `--web` the wasm platform
/// (build/bazel/toolchains/emscripten), `--target-os=linux --linux-cpu=arm64`
/// the Linux arm64 cross build (build/bazel/toolchains), and the Linux
/// host's own for a host build on Linux. Each is the base of its runtime
/// modes' platforms (`<platform>_<mode>`, build_defs/config/platforms.bzl:
/// the mode as a platform flag, so that every mode's outputs have a
/// directory of their own, as GN's build directories are per mode); a
/// configuration names the mode's platform ([runtimeModePlatform]).
const String wasmPlatform =
    '//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten';
const String linuxArm64Platform = '//engine/src/flutter/build/bazel/toolchains:linux_arm64';
const String linuxX64Platform = '//engine/src/flutter/build/bazel/toolchains:linux_x64';

/// The platform of [platform]'s runtime [mode]: `<platform>_<mode>`
/// (platforms.bzl's runtime_mode_platforms).
String runtimeModePlatform(String platform, String mode) => '${platform}_$mode';

/// The Android platforms by tools/gn's `--android-cpu` (all but x86, which
/// has none yet).
const Map<String, String> androidPlatforms = <String, String>{
  'arm': '//engine/src/flutter/build/bazel/toolchains:android_arm',
  'arm64': '//engine/src/flutter/build/bazel/toolchains:android_arm64',
  'riscv64': '//engine/src/flutter/build/bazel/toolchains:android_riscv64',
  'x64': '//engine/src/flutter/build/bazel/toolchains:android_x64',
};

/// The macOS platforms by tools/gn's `--mac-cpu` (build/bazel/toolchains:
/// the macOS toolchains): a Mac's `--mac` builds and its host
/// builds alike, since tools/gn's target CPU for a Mac host build is
/// `--mac-cpu` (x64 unless given), not the Mac's own.
const Map<String, String> macosPlatforms = <String, String>{
  'arm64': '//engine/src/flutter/build/bazel/toolchains:macos_arm64',
  'x64': '//engine/src/flutter/build/bazel/toolchains:macos_x64',
};

/// tools/gn's `--mac-cpu` default.
const String defaultMacCpu = 'x64';

/// The Windows platforms by tools/gn's `--windows-cpu` (build/bazel/toolchains:
/// the Windows toolchains): a Windows host's own builds, and the arm64 ones
/// that an x64 machine makes.
const Map<String, String> windowsPlatforms = <String, String>{
  'x64': '//engine/src/flutter/build/bazel/toolchains:windows_x64',
  'arm64': '//engine/src/flutter/build/bazel/toolchains:windows_arm64',
};

/// tools/gn's `--windows-cpu` default.
const String defaultWindowsCpu = 'x64';

/// The ninja targets of an Android build that a Windows machine builds under
/// Bazel: the archive of the gen_snapshot.exe an application is compiled
/// with there (build/archives' `host_os == "win"` branch). The program is
/// the host's and takes nothing of the Android toolchain or of the NDK,
/// which no Windows checkout has (the wrapped Dart build's
/// `android_from_windows`).
const Set<String> windowsHostAndroidTargets = <String>{
  'flutter/build/archives:archive_win_gen_snapshot',
};

/// The iOS platforms (build/bazel/toolchains: the iOS toolchains):
/// a device's, and the simulator's by tools/gn's
/// `--simulator-cpu` (x64 unless given).
const String iosDevicePlatform = '//engine/src/flutter/build/bazel/toolchains:ios_arm64';
const Map<String, String> iosSimulatorPlatforms = <String, String>{
  'arm64': '//engine/src/flutter/build/bazel/toolchains:ios_sim_arm64',
  'x64': '//engine/src/flutter/build/bazel/toolchains:ios_sim_x64',
};

/// tools/gn's `--simulator-cpu` default.
const String defaultSimulatorCpu = 'x64';

/// tools/gn's `--android-cpu` choices, and its default.
const List<String> androidCpus = <String>['arm', 'x64', 'x86', 'arm64', 'riscv64'];
const String defaultAndroidCpu = 'arm';

/// The `tools/gn` flags of the Linux builder files, as far as they appear.
const Map<String, GnFlag> gnFlags = <String, GnFlag>{
  '--runtime-mode': GnFlag(GnFlagEffect.runtimeMode, takesValue: true),
  '--unoptimized': GnFlag(GnFlagEffect.unoptimized),
  // argparse takes a flag's unambiguous prefix; local_engine.json writes this one.
  '--unopt': GnFlag(GnFlagEffect.unoptimized),
  // tools/gn: stripped_symbols is on unless --no-stripped (local_engine.json's
  // developer builds), and off for Android. GN's Linux toolchains strip every
  // executable regardless and shared libraries under it (gcc_toolchain.gni);
  // the wasm toolchain strips nothing.
  '--stripped': GnFlag(GnFlagEffect.stripped),
  '--no-stripped': GnFlag(GnFlagEffect.stripped),
  '--xcode-symlinks': GnFlag(GnFlagEffect.ignored, note: 'a macOS build directory matter'),
  '--target-dir': GnFlag(GnFlagEffect.buildDirectory, takesValue: true),
  '--prebuilt-dart-sdk': GnFlag(
    GnFlagEffect.assumed,
    note: "the default: the Dart wrap's flutter_prebuilt_dart_sdk setting is on",
  ),
  // common/config.gni's flutter_prebuilt_dart_sdk off: the Dart wrap's
  // setting (build/bazel/dart_wrap), under which the host's own build
  // compiles the Dart SDK from the synced tree and runs the kernel compiles
  // with its frontend server (ci/host_debug_no_prebuilt_dart_sdk).
  '--no-prebuilt-dart-sdk': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/build/bazel/dart_wrap:flutter_prebuilt_dart_sdk=false',
  ),
  // tools/gn: LTO is on unless --no-lto, and off in unoptimized builds.
  // Whether the Bazel build can follow is the platform's (BuilderBuild.of).
  '--no-lto': GnFlag(GnFlagEffect.lto),
  '--lto': GnFlag(GnFlagEffect.lto),
  // tools/gn: use_thin_lto, ThinLTO in place of full LTO, in a build with
  // LTO alone (the Linux profile and release builders' flag).
  '--thin-lto': GnFlag(GnFlagEffect.thinLto),
  '--no-thin-lto': GnFlag(GnFlagEffect.thinLto),
  '--rbe': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  '--no-rbe': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  '--goma': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  '--no-goma': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  // tools/gn --bazel: the build runs under Bazel through the unchanged recipe
  // (build/bazel/ci.md); the configuration is the one the other flags name.
  '--bazel': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  // tools/gn --bazel's own: whether the build's actions run on Flutter's RBE
  // instance (bazel_ci.py's rbe_options; a Linux bot's default), which a
  // builder file may say per build for a comparison of the two.
  '--bazel-rbe': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  '--no-bazel-rbe': GnFlag(GnFlagEffect.ignored, note: 'where the build runs'),
  '--build-embedder-examples': GnFlag(
    GnFlagEffect.ignored,
    note: 'adds targets to the build, which a configuration cannot name',
  ),
  // flutter_use_fontconfig and skia_use_fontconfig at once: the flag in
  // //flutter/txt's appendix (conditionSettings).
  '--enable-fontconfig': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/txt:use_fontconfig',
  ),
  // build/config/sanitizers' is_asan: the build-wide flag, which the
  // toolchain's asan feature and the wrapped GN builds select() on, and
  // under which the test launchers export CI's sanitizer environment. An
  // instrumented build's tests, on a Debug VM, run several times slower
  // than the sizes the test targets declare allow for; run_tests.py has no
  // per-test timeout, so the configuration gives each size four times
  // Bazel's default (measured: the suites that overran their 60 s and 300 s
  // in a loaded run pass in 59 s, 180 s and 254 s alone).
  '--asan': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/build/bazel:asan',
    alongside: <String>['--test_timeout=240,1200,3600,14400'],
  ),
  // runtime_args.gni's dart_debug: the wrap's flag (build/bazel/dart_wrap),
  // which @dart//:dart_config follows for the engine's own file under it.
  '--dart-debug': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/build/bazel/dart_wrap:dart_debug',
  ),
  // GN: glfw_vulkan_library, which puts SwiftShader, the Vulkan loader and
  // the validation layers beside impeller_unittests; the Bazel suites always
  // carry the wrapped backends (gpuBackendTests).
  '--use-glfw-swiftshader': GnFlag(
    GnFlagEffect.assumed,
    note: 'the Impeller suites always run on the wrapped SwiftShader and loader here',
  ),
  // BUILDCONFIG.gn's is_minimal_linux (the licenses builder, on a bot
  // without the desktop's development packages): GN skips its pkg-config
  // lookups for the Linux embedding's libraries (build/config/linux,
  // shell/platform/linux/config). The Bazel build runs no pkg-config -- the
  // Linux embedding's libraries come from its sysroot -- so the flag asks
  // for what it has already.
  '--enable-minimal-linux': GnFlag(
    GnFlagEffect.assumed,
    note: 'the Bazel build runs no pkg-config: the Linux libraries come from the sysroot',
  ),
  // runtime_args.gni's dart_disable_secure_socket (the size-experiment
  // builders): the Dart wrap's flag, which the archives' names read too
  // (`-size-exp`).
  '--no-dart-secure-socket': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/build/bazel/dart_wrap:dart_disable_secure_socket',
  ),
  '--enable-vulkan-validation-layers': GnFlag(GnFlagEffect.validationLayers),
  // An arbitrary GN argument; the ones the builders pass are in gnArguments.
  '--gn-args': GnFlag(GnFlagEffect.gnArgument, takesValue: true, note: 'an arbitrary GN argument'),
  '--android': GnFlag(GnFlagEffect.target),
  '--android-cpu': GnFlag(GnFlagEffect.target, takesValue: true),
  '--fuchsia': GnFlag(GnFlagEffect.otherPlatform),
  '--fuchsia-cpu': GnFlag(GnFlagEffect.otherPlatform, takesValue: true),
  // iOS: --ios is target_os ios (a device, arm64), --simulator the
  // simulator (--simulator-cpu its CPU, x64 unless given): the iOS
  // platforms.
  '--ios': GnFlag(GnFlagEffect.target),
  '--simulator': GnFlag(GnFlagEffect.target),
  '--simulator-cpu': GnFlag(GnFlagEffect.target, takesValue: true),
  // darwin_extension_safe: tools/gn names the build directory
  // `_extension_safe` and passes the argument, which no GN file reads (the
  // iOS framework is built app-extension-safe always:
  // //build/config/ios:ios_application_extension); the build is its
  // counterpart's, under another configuration name.
  '--darwin-extension-safe': GnFlag(
    GnFlagEffect.assumed,
    note: 'the iOS framework is app-extension-safe in every build; the same build under this name',
  ),
  // The Mac: --mac is target_os mac, --mac-cpu the CPU of a --mac build and
  // of a Mac's host build (tools/gn's get_target_cpu).
  '--mac': GnFlag(GnFlagEffect.target),
  '--mac-cpu': GnFlag(GnFlagEffect.target, takesValue: true),
  // tools/gn's --web: target_os wasm, the web build's GN arguments
  // (to_gn_wasm_args), which the wasm platform's flags carry.
  '--web': GnFlag(GnFlagEffect.platform, bazelFlag: '--platforms=$wasmPlatform'),
  '--windows': GnFlag(GnFlagEffect.otherPlatform),
  // The CPU of a Windows host's own build (tools/gn's get_target_cpu).
  '--windows-cpu': GnFlag(GnFlagEffect.target, takesValue: true),
  '--target-os': GnFlag(GnFlagEffect.target, takesValue: true),
  '--linux-cpu': GnFlag(GnFlagEffect.target, takesValue: true),
  // The embedder API's library for the target too (embedder.gni's
  // embedder_for_target), a setting; ci/android_embedder_debug_unopt's flag.
  '--embedder-for-target': GnFlag(
    GnFlagEffect.setting,
    bazelFlag: '--//engine/src/flutter/build/bazel:embedder_for_target',
  ),
};

/// The `--gn-args=<name>=<value>` arguments the builder files pass, as the
/// Bazel flags they amount to; any other is unsupported.
const Map<String, String> gnArguments = <String, String>{
  // runtime_args.gni's dart_dynamic_modules: the Dart wrap's flag, which the
  // archives' names read too (the `_ddm` builders).
  'dart_dynamic_modules=true': '--//engine/src/flutter/build/bazel/dart_wrap:dart_dynamic_modules',
};

/// The runtime mode setting of the Bazel build.
const String runtimeModeSetting = '//engine/src/flutter/common:runtime_mode';

/// The stripped setting of the Bazel build (build/bazel/BUILD.bazel): whether
/// the shared libraries an install or an archive ships are stripped.
const String strippedSetting = '//engine/src/flutter/build/bazel:stripped';

/// The LTO setting of the Bazel build (build/bazel/BUILD.bazel): -flto on
/// the compiles and links of an optimized build.
const String ltoSetting = '//engine/src/flutter/build/bazel:lto';

/// The ThinLTO setting of the Bazel build (build/bazel/BUILD.bazel):
/// -flto=thin in place of -flto, under [ltoSetting].
const String thinLtoSetting = '//engine/src/flutter/build/bazel:thin_lto';

/// What a build with LTO for macOS or iOS passes beside [ltoSetting]: under
/// it `cc_binary` declares a directory beside each binary (Bazel's place
/// for a dSYM), where a shared library's link keeps the object LTO compiles
/// (cc_toolchain_config.bzl's `_APPLE_LTO_OBJECT_LINK_FLAGS`). A dSYM of
/// the library takes the linked code's debug information from that object.
const String appleLtoObjectFlag = '--apple_generate_dsym';

/// testing/run_tests.py's test types, as the Bazel suites that run the same
/// tests: `dart` is the Dart tests under flutter_tester with the VM
/// service's and the smoke test (gather_dart_smoke_test, gather_dart_tests),
/// `dart-host` the Dart packages' own tests (build_dart_host_test_list),
/// `benchmarks` the engine benchmarks (run_engine_benchmarks),
/// `font-subset` font-subset's test, `impeller` the Impeller suite alone,
/// `impeller-vulkan-sync-validation` its hand-picked tests under the
/// layers' synchronization validation (run_tests_lists.dart's variant),
/// `java` the Android embedding's Robolectric tests (run_java_tests: Gradle in
/// shell/platform/android/test_runner over the build's flutter.jar; the
/// Bazel suite runs the same classes under an Android configuration,
/// build_defs/java/robolectric.bzl), `objc` the iOS embedding's XCTest run
/// (run_objc_tests: xcodebuild over testing/ios/IosUnitTests on a simulator,
/// against the build's libios_test_flutter.dylib and Flutter.framework;
/// build_defs/testing/ios_xctest.bzl), `impeller-golden` the golden suite as
/// run_impeller_golden_tests runs it (a Mac's: `--working_dir` into the
/// test's own directory, the Metal and Vulkan validation environments, ANGLE
/// and SwiftShader beside it -- testRuns; the Skia Gold comparison that
/// follows is CI's step, which no Bazel test makes), `android` the three
/// suites run_android_tests pushes to the connected device and runs there
/// (the Android emulator builder's; bazel_mapping.dart's androidDeviceTests,
/// each a flutter_android_device_test of its output name). `engine` is
/// [runTestsEngineSuites], resolved among the converted targets.
const Map<String, List<String>> runTestsTypeSuites = <String, List<String>>{
  'dart': <String>[
    '//engine/src/flutter/testing/dart:dart',
    '//engine/src/flutter/testing/dart/vm_service:vm_service',
    '//engine/src/flutter/testing/smoke_test_failure:smoke_test_failure',
  ],
  'dart-host': <String>['//engine/src/flutter:dart_host_tests'],
  'benchmarks': <String>['//engine/src/flutter:benchmarks'],
  'font-subset': <String>['//engine/src/flutter/tools/font_subset:font_subset_test'],
  'impeller': <String>['//engine/src/flutter/impeller:impeller_unittests'],
  'impeller-vulkan-sync-validation': <String>[
    '//engine/src/flutter/impeller:impeller_vulkan_sync_validation_unittests',
  ],
  'impeller-golden': <String>['//engine/src/flutter/impeller/golden_tests:impeller_golden_tests'],
  'java': <String>['//engine/src/flutter/shell/platform/android:java_tests'],
  'objc': <String>['//engine/src/flutter/testing/ios:ios_unit_tests'],
  'android': <String>[
    '//engine/src/flutter/shell/platform/android:flutter_shell_native_unittests',
    '//engine/src/flutter/impeller/toolkit/android:impeller_toolkit_android_unittests',
    '//engine/src/flutter/impeller/renderer/backend/vulkan:impeller_vulkan_android_unittests',
  ],
};

/// The test steps that run a script of the checkout (not run_tests.py, not
/// an executable of the build directory), by the step's script path as the
/// builder file writes it, each as the Bazel test that runs the same thing:
/// tools/gn's unit tests, the GeneratedPluginRegistrant.java ban and its
/// test, the builder files' check, the VM service protocol test over
/// flutter_tester. A step whose script is not here is listed in the
/// generated file as a step the Bazel build has no test for -- unless the
/// step is itself a run of Bazel tests (bazelCiTestLabels).
const Map<String, String> checkoutScriptTests = <String, String>{
  'flutter/tools/gn_test.py': '//engine/src/flutter:gn_test',
  'flutter/ci/ban_generated_plugin_registrant_java.sh':
      '//engine/src/flutter/ci:ban_generated_plugin_registrant_java',
  'flutter/ci/test/ban_generated_plugin_registrant_java_test.sh':
      '//engine/src/flutter/ci:ban_generated_plugin_registrant_java_test',
  'flutter/ci/check_build_configs.sh':
      '//engine/src/flutter/tools/pkg/engine_build_configs:check_build_configs',
  'flutter/shell/testing/vm_service/test.dart':
      '//engine/src/flutter/shell/testing/vm_service:service_protocol_test',
  // The iOS scenario app's integration tests (xcodebuild over the project
  // the build copies into the build directory, on a simulator).
  'flutter/testing/ios_scenario_app/run_ios_tests.sh':
      '//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests',
};

/// The script of a step that runs Bazel tests of no build directory, as a
/// builder file writes it: build/bazel/bazel_ci.py's `test`.
const String bazelCiScript = 'flutter/build/bazel/bazel_ci.py';

/// The labels a test step runs when it is `bazel_ci.py test [options]
/// <labels>` -- the step is those Bazel tests, whatever the build -- or null
/// for any other step, and for one that names no label.
List<String>? bazelCiTestLabels(String script, List<String> parameters) {
  if (script != bazelCiScript || parameters.isEmpty || parameters.first != 'test') {
    return null;
  }
  final labels = <String>[
    for (final String parameter in parameters.skip(1))
      if (parameter.startsWith('//')) parameter,
  ];
  return labels.isEmpty ? null : labels;
}

/// A call of a rule or a macro in a BUILD.bazel file with the name it gives
/// its target: the first attribute, as buildifier writes it, after any
/// comment.
final RegExp _namedCall = RegExp(
  r'^([A-Za-z_][A-Za-z_0-9]*)\(\s*(?:#[^\n]*\n\s*)*name = "([^"]+)"',
  multiLine: true,
);

/// The names of the tests a BUILD.bazel file declares, by its text: the
/// targets of what is named as a test rule has to be (`cc_test`,
/// `flutter_cc_test`, `checkout_script_test`) and the suites (`test_suite`,
/// and a macro `*_test_suite`, whose name is its suite's). A step that is a
/// run of Bazel tests names what it only builds beside them
/// ([BuilderBuild.stepLabels]), and this is how the two are told apart.
Set<String> bazelTestNames(String buildFile) => <String>{
  for (final RegExpMatch match in _namedCall.allMatches(buildFile))
    if (match.group(1) == 'test_suite' ||
        match.group(1)!.endsWith('_test') ||
        match.group(1)!.endsWith('_test_suite'))
      match.group(2)!,
};

/// The parameter of a test step that asks for the iOS embedder API. With
/// it `testing/run_tests.py --type objc` and
/// `testing/ios_scenario_app/run_ios_tests.sh` run another scheme of their
/// Xcode project (IosUnitTestsWithEmbedderAPI, ScenariosWithEmbedderAPI),
/// which passes the flag on to the test host app. Each has a Bazel test of
/// that scheme beside the one without ([runTestsEmbedderApiTypeSuites],
/// [checkoutScriptEmbedderApiTests]); a step with the flag that neither
/// names has no Bazel test ([BuilderBuild.embedderApiTests]).
const String embedderApiFlag = '--enable-embedder-api';

/// run_tests.py's types under [embedderApiFlag], each as the Bazel suites
/// that run it so: `objc` is the XCTest run over the scheme
/// IosUnitTestsWithEmbedderAPI. A type that is not here has no run with
/// the flag.
const Map<String, List<String>> runTestsEmbedderApiTypeSuites = <String, List<String>>{
  'objc': <String>['//engine/src/flutter/testing/ios:ios_unit_tests_embedder_api'],
};

/// [checkoutScriptTests] under [embedderApiFlag]: the scenario app's tests
/// over the scheme ScenariosWithEmbedderAPI.
const Map<String, String> checkoutScriptEmbedderApiTests = <String, String>{
  'flutter/testing/ios_scenario_app/run_ios_tests.sh':
      '//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api',
};

/// The executables run_tests.py's `engine` type runs on Linux
/// (run_cc_tests: the common list, the non-Windows additions, the Linux
/// ones), by the executable's name, which is the GN target's; each is the
/// converted test of that name. The test suite checks the list against the
/// script. [runTestsEngineSuitesMac] is the Mac's,
/// [runTestsEngineSuitesWindows] a Windows host's.
const List<String> runTestsEngineSuites = <String>[
  'assets_unittests',
  'client_wrapper_glfw_unittests',
  'client_wrapper_unittests',
  'common_cpp_core_unittests',
  'common_cpp_unittests',
  'dart_plugin_registrant_unittests',
  'display_list_rendertests',
  'display_list_unittests',
  'embedder_a11y_unittests',
  'embedder_proctable_unittests',
  'embedder_unittests',
  'fml_unittests',
  'geometry_unittests',
  'gpu_surface_unittests',
  'gpu_unittests',
  'no_dart_plugin_registrant_unittests',
  'runtime_unittests',
  'testing_unittests',
  'tonic_unittests',
  'ui_unittests',
  'android_external_view_embedder_unittests',
  'jni_unittests',
  'platform_view_android_delegate_unittests',
  'shell_unittests',
  'flow_unittests',
  'flutter_glfw_unittests',
  'flutter_linux_unittests',
  'txt_unittests',
];

/// The executables run_tests.py's `engine` type runs on a Mac (run_cc_tests:
/// the common list, the non-Windows additions, the Objective-C ones,
/// flow_unittests without the golden test, then the Swift and Darwin desktop
/// suites and the Impeller suites run by name -- impeller_unittests twice,
/// with the Metal validation environment, and the Flutter GPU suite).
const List<String> runTestsEngineSuitesMac = <String>[
  'assets_unittests',
  'client_wrapper_glfw_unittests',
  'client_wrapper_unittests',
  'common_cpp_core_unittests',
  'common_cpp_unittests',
  'dart_plugin_registrant_unittests',
  'display_list_rendertests',
  'display_list_unittests',
  'embedder_a11y_unittests',
  'embedder_proctable_unittests',
  'embedder_unittests',
  'fml_unittests',
  'geometry_unittests',
  'gpu_surface_unittests',
  'gpu_unittests',
  'no_dart_plugin_registrant_unittests',
  'runtime_unittests',
  'testing_unittests',
  'tonic_unittests',
  'ui_unittests',
  'android_external_view_embedder_unittests',
  'jni_unittests',
  'platform_view_android_delegate_unittests',
  'shell_unittests',
  'accessibility_unittests',
  'availability_version_check_unittests',
  'framework_common_swift_unittests',
  'framework_common_unittests',
  'spring_animation_unittests',
  'flow_unittests',
  'flutter_desktop_darwin_swift_unittests',
  'flutter_desktop_darwin_unittests',
  'impeller_unittests',
  'impeller_dart_unittests',
];

/// The executables run_tests.py's `engine` type runs on a Windows host
/// (run_cc_tests: the common list, the three of its Windows branch --
/// the accessibility library's suite, the Windows client wrapper's and the
/// Windows shell's -- then flow_unittests without the golden test, as on
/// every host but Linux), in the script's order.
const List<String> runTestsEngineSuitesWindows = <String>[
  'assets_unittests',
  'client_wrapper_glfw_unittests',
  'client_wrapper_unittests',
  'common_cpp_core_unittests',
  'common_cpp_unittests',
  'dart_plugin_registrant_unittests',
  'display_list_rendertests',
  'display_list_unittests',
  'embedder_a11y_unittests',
  'embedder_proctable_unittests',
  'embedder_unittests',
  'fml_unittests',
  'geometry_unittests',
  'gpu_surface_unittests',
  'gpu_unittests',
  'no_dart_plugin_registrant_unittests',
  'runtime_unittests',
  'testing_unittests',
  'tonic_unittests',
  'ui_unittests',
  'accessibility_unittests',
  'client_wrapper_windows_unittests',
  'flutter_windows_unittests',
  'flow_unittests',
];

/// The flags naming a platform the Bazel build has none for, as against
/// their qualifiers.
const Set<String> _otherPlatformOsFlags = <String>{'--fuchsia', '--ios', '--windows'};

/// The host a builder file's builds run on: `linux_*.json` and
/// local_engine.json's `linux/` builds on Linux, `mac_*.json` and `macos/`
/// on a Mac, `windows_*.json` and `windows/` on a Windows machine.
enum BuilderHost { linux, mac, windows }

/// One build of a builder file, read for Bazel.
final class BuilderBuild {
  BuilderBuild._({
    required this.file,
    required this.host,
    required this.name,
    required this.gn,
    required this.ninjaTargets,
    required this.archives,
    required this.bazelFlags,
    required this.buildDirectory,
    required this.platform,
    required this.unsupported,
    required this.otherPlatform,
    required this.testTypes,
    required this.embedderApiTypes,
    required this.binaryTests,
    required this.scriptTests,
    required this.stepLabels,
    required this.embedderApiTests,
    required this.otherTests,
  }) : configName = bareName(name);

  /// Reads [build] of the builder file [file] (`linux_host_engine.json`,
  /// `mac_host_engine.json`, `windows_host_engine.json`; local_engine.json's
  /// builds say their host by their `linux/`, `macos/` or `windows/` prefix).
  factory BuilderBuild.of(String file, Build build) {
    final BuilderHost host = file.startsWith('mac_') || build.name.startsWith('macos/')
        ? BuilderHost.mac
        : file.startsWith('windows_') || build.name.startsWith('windows/')
        ? BuilderHost.windows
        : BuilderHost.linux;
    final flags = <String>[];
    final settings = <String>[];
    final unsupported = <String>[];
    String? otherPlatform;
    var unoptimized = false;
    var lto = true;
    var thinLto = false;
    bool? stripped;
    String? runtimeMode;
    String? buildDirectory;
    String? platform;
    String? targetOs;
    String? linuxCpu;
    String? androidCpu;
    String? macCpu;
    String? windowsCpu;
    var simulator = false;
    String? simulatorCpu;
    var validationLayers = false;
    final List<String> gn = build.gn;
    for (var i = 0; i < gn.length; i++) {
      String flag = gn[i];
      String? value;
      final int equals = flag.indexOf('=');
      if (equals > 0) {
        value = flag.substring(equals + 1);
        flag = flag.substring(0, equals);
      }
      final GnFlag? known = gnFlags[flag];
      if (known != null && known.takesValue && value == null) {
        if (i + 1 >= gn.length) {
          unsupported.add('$flag (no value)');
          continue;
        }
        value = gn[++i];
      }
      if (known == null) {
        unsupported.add("$flag (not in the converter's table of tools/gn flags)");
        continue;
      }
      switch (known.effect) {
        case GnFlagEffect.runtimeMode:
          runtimeMode = value;
        case GnFlagEffect.unoptimized:
          unoptimized = true;
        case GnFlagEffect.buildDirectory:
          buildDirectory = value;
        case GnFlagEffect.platform:
          platform = known.bazelFlag;
        case GnFlagEffect.target:
          switch (flag) {
            case '--target-os':
              targetOs = value;
            case '--android':
              targetOs = 'android';
            case '--android-cpu':
              androidCpu = value;
            case '--mac':
              targetOs = 'mac';
            case '--mac-cpu':
              macCpu = value;
            case '--windows-cpu':
              windowsCpu = value;
            case '--ios':
              targetOs = 'ios';
            case '--simulator':
              simulator = true;
            case '--simulator-cpu':
              simulatorCpu = value;
            default:
              linuxCpu = value;
          }
        case GnFlagEffect.lto:
          lto = flag == '--lto';
        case GnFlagEffect.thinLto:
          thinLto = flag == '--thin-lto';
        case GnFlagEffect.stripped:
          stripped = flag == '--stripped';
        case GnFlagEffect.setting:
          final String setting = known.bazelFlag! + (value == null ? '' : '=$value');
          for (final option in <String>[setting, ...known.alongside]) {
            if (!settings.contains(option)) {
              settings.add(option);
            }
          }
        case GnFlagEffect.gnArgument:
          final String? argument = gnArguments[value];
          if (argument == null) {
            unsupported.add('$flag=$value (${known.note})');
          } else if (!settings.contains(argument)) {
            settings.add(argument);
          }
        case GnFlagEffect.assumed:
        case GnFlagEffect.ignored:
          break;
        case GnFlagEffect.unsupported:
          unsupported.add('$flag${value == null ? '' : '=$value'} (${known.note})');
        case GnFlagEffect.validationLayers:
          validationLayers = true;
        case GnFlagEffect.otherPlatform:
          // The OS flag names the platform; its qualifiers (--fuchsia-cpu,
          // --simulator) do not displace it.
          if (otherPlatform == null ||
              (!_otherPlatformOsFlags.contains(otherPlatform) &&
                  _otherPlatformOsFlags.contains(flag))) {
            otherPlatform = flag;
          }
      }
    }
    // --enable-vulkan-validation-layers: where GN's default formula has the
    // layer already (the debug runtime mode on Android arm64), the flag
    // changes nothing the Bazel build reads; elsewhere it would force a
    // value the build cannot (GnFlagEffect.validationLayers).
    if (validationLayers &&
        !(targetOs == 'android' &&
            (androidCpu ?? defaultAndroidCpu) == 'arm64' &&
            (runtimeMode ?? 'debug') == 'debug')) {
      unsupported.add(
        "--enable-vulkan-validation-layers (the Bazel build packs the layer where GN's default "
        'formula has it, the debug runtime mode on arm64, and has no setting to force it elsewhere)',
      );
    }
    // The target: --target-os=linux --linux-cpu=arm64 is the Linux arm64
    // cross build, a platform of the Bazel build (tools/gn counts it a host
    // build: the prebuilt Dart SDK is the target's); --target-os=linux on
    // the host's CPU is the host's own build; --android --android-cpu=arm64
    // is the Android arm64 platform, and another Android CPU (tools/gn's
    // default is arm) a platform the Bazel build has not got yet, which
    // costs the build its configuration; --mac --mac-cpu=<cpu>, and a Mac's
    // host build (its CPU is --mac-cpu too, x64 unless given, whatever the
    // Mac), is the macOS platform of that CPU; a Windows machine's host
    // build is the Windows platform of --windows-cpu (x64 unless given);
    // any other OS, or Linux CPU, is out of scope.
    if (targetOs == 'android') {
      final String cpu = androidCpu ?? defaultAndroidCpu;
      final String? androidPlatform = androidPlatforms[cpu];
      if (androidPlatform != null) {
        platform = '--platforms=$androidPlatform';
      } else {
        unsupported.add(
          '--android-cpu=$cpu${androidCpu == null ? " (tools/gn's default)" : ''} '
          '(the Bazel build has Android ${androidPlatforms.keys.join(' and ')} platforms only)',
        );
      }
    } else if (targetOs == 'mac' ||
        (targetOs == null && platform == null && host == BuilderHost.mac)) {
      final String cpu = macCpu ?? defaultMacCpu;
      final String? macosPlatform = macosPlatforms[cpu];
      if (macosPlatform != null) {
        platform = '--platforms=$macosPlatform';
      } else {
        unsupported.add(
          '--mac-cpu=$cpu (the Bazel build has macOS ${macosPlatforms.keys.join(' and ')} '
          'platforms only)',
        );
      }
    } else if (targetOs == null && platform == null && host == BuilderHost.windows) {
      final String cpu = windowsCpu ?? defaultWindowsCpu;
      final String? windowsPlatform = windowsPlatforms[cpu];
      if (windowsPlatform != null) {
        platform = '--platforms=$windowsPlatform';
      } else {
        unsupported.add(
          '--windows-cpu=$cpu (the Bazel build has Windows ${windowsPlatforms.keys.join(' and ')} '
          'platforms only)',
        );
      }
    } else if (targetOs == 'ios') {
      // --ios: a device (arm64); --simulator the simulator of
      // --simulator-cpu (x64 unless given).
      if (simulator) {
        final String cpu = simulatorCpu ?? defaultSimulatorCpu;
        final String? simulatorPlatform = iosSimulatorPlatforms[cpu];
        if (simulatorPlatform != null) {
          platform = '--platforms=$simulatorPlatform';
        } else {
          unsupported.add(
            '--simulator-cpu=$cpu (the Bazel build has iOS simulator '
            '${iosSimulatorPlatforms.keys.join(' and ')} platforms only)',
          );
        }
      } else {
        platform = '--platforms=$iosDevicePlatform';
      }
    } else if (targetOs != null && targetOs != 'linux') {
      otherPlatform = '--target-os=$targetOs';
    } else if (linuxCpu == 'arm64') {
      platform = '--platforms=$linuxArm64Platform';
    } else if (linuxCpu != null && linuxCpu != 'x64') {
      otherPlatform ??= '--linux-cpu=$linuxCpu';
    }
    // tools/gn: LTO is on unless --no-lto, and off in unoptimized builds.
    // An optimized build with it (the Android AOT builders) sets the `lto`
    // setting of the clang toolchains, and `thin_lto` beside it under
    // --thin-lto (the Linux profile and release builders), which tools/gn
    // reads in a build with LTO alone; the wasm platform links the
    // optimized build with LTO, as GN's web build does, and has no setting
    // that turns it off. A build with LTO for macOS or iOS (the iOS device
    // builders) also passes the flag under which its shared libraries'
    // links keep the object LTO compiles ([appleLtoObjectFlag]).
    final wasm = platform == '--platforms=$wasmPlatform';
    // A Windows target takes the two settings like the others. Its LTO is
    // ThinLTO or nothing, as GN's is (//build/config/compiler:win_thin_lto,
    // the Windows toolchain's feature of the name): `lto` without
    // `thin_lto` changes no command line there. The settings are the
    // build's own flags, which keeps CI's build apart from the developer's
    // build of the name without LTO. Of another platform a Windows machine
    // builds one thing, the host's gen_snapshot for an Android target in
    // its archive ([windowsHostAndroidTargets]): such a build has the
    // Android platform for a configuration, as a Linux or Mac build of the
    // name has. An Android build there with another target, or with
    // ninja's default, has none.
    final bool windows = windowsPlatforms.values.any((String p) => platform == '--platforms=$p');
    if (host == BuilderHost.windows && !windows && platform != null) {
      final List<String> targets = build.ninja.targets;
      final bool hostToolAlone =
          targetOs == 'android' &&
          targets.isNotEmpty &&
          targets.every(windowsHostAndroidTargets.contains);
      if (!hostToolAlone) {
        unsupported.add(
          "${targetOs == 'android' ? '--android' : platform} (a Windows machine builds its own "
          "platform under Bazel, and of an Android build the host's gen_snapshot alone)",
        );
      }
    }
    if (!unoptimized && lto && !wasm) {
      settings.add('--$ltoSetting');
      if (thinLto) {
        settings.add('--$thinLtoSetting');
      }
      final bool apple =
          macosPlatforms.values.any((String p) => platform == '--platforms=$p') ||
          platform == '--platforms=$iosDevicePlatform' ||
          iosSimulatorPlatforms.values.any((String p) => platform == '--platforms=$p');
      if (apple) {
        settings.add(appleLtoObjectFlag);
      }
    } else if (!unoptimized && !lto && wasm) {
      unsupported.add('--no-lto (the wasm platform links the optimized build with LTO)');
    }
    // tools/gn: stripped_symbols is on unless --no-stripped, except for
    // Android, where it is off unless --stripped (the build directory's
    // libflutter.so is the unstripped one; the Android toolchain's strip step
    // writes lib.stripped/ beside it). The Linux and Android toolchains strip
    // what they ship (executables always, shared libraries under the
    // setting); the wasm toolchain strips nothing, so for the web the flag
    // is nothing either way; nor is it anything for a Windows target, whose
    // toolchain GN's stripped_symbols does not reach (it is read in
    // //build/toolchain/gcc_toolchain.gni alone).
    stripped ??= targetOs != 'android';
    if (!stripped && !wasm && !windows) {
      settings.add('--$strippedSetting=false');
    }
    flags.add(unoptimized ? '--compilation_mode=dbg' : '--compilation_mode=opt');
    // The runtime mode twice: on the command line, for the execution
    // configuration the build's tools are built in (gen_snapshot in the
    // Dart wrap: GN builds its host tools in the build's mode), and as the
    // target platform's own flag -- the mode's platform, whose name is the
    // output directory's (platforms.bzl); a Linux host build, which named no
    // platform (Bazel's host platform), names the host's for the same
    // reason. A build the Bazel build has no platform for (otherPlatform)
    // names none, as before.
    final String mode = runtimeMode ?? 'debug';
    flags.add('--$runtimeModeSetting=$mode');
    final String? base = platform == null
        ? (otherPlatform == null && host == BuilderHost.linux ? linuxX64Platform : null)
        : platform.substring('--platforms='.length);
    if (base != null) {
      flags.add('--platforms=${runtimeModePlatform(base, mode)}');
    }
    flags.addAll(settings);
    // The tests: run_tests.py's types, the test executables a step runs
    // from the build directory, and every other step by name.
    final testTypes = <String>[];
    final embedderApiTypes = <String>[];
    final binaryTests = <String>[];
    final scriptTests = <String>[];
    final stepLabels = <String>[];
    final embedderApiTests = <String>[];
    final otherTests = <String>[];
    final String? outPrefix = buildDirectory == null ? null : 'out/$buildDirectory/';
    for (final BuildTest test in build.tests) {
      if (outPrefix != null && test.script.startsWith(outPrefix)) {
        binaryTests.add(test.script.substring(outPrefix.length));
        continue;
      }
      // A step that asks for the iOS embedder API is not the step without
      // the flag (embedderApiFlag): it is the script's test of the other
      // scheme, or run_tests.py's types run so, where there is one; where
      // there is none it is named apart, so that no test without the flag
      // stands for it.
      if (test.parameters.contains(embedderApiFlag)) {
        final String? scriptTest = checkoutScriptEmbedderApiTests[test.script];
        final int type = test.parameters.indexOf('--type');
        final List<String> types =
            test.script.endsWith('testing/run_tests.py') &&
                type >= 0 &&
                type + 1 < test.parameters.length
            ? test.parameters[type + 1].split(',')
            : const <String>[];
        if (scriptTest != null) {
          if (!scriptTests.contains(scriptTest)) {
            scriptTests.add(scriptTest);
          }
        } else if (types.isNotEmpty && types.every(runTestsEmbedderApiTypeSuites.containsKey)) {
          for (final t in types) {
            if (!embedderApiTypes.contains(t)) {
              embedderApiTypes.add(t);
            }
          }
        } else {
          embedderApiTests.add(test.name);
        }
        continue;
      }
      final String? scriptTest = checkoutScriptTests[test.script];
      if (scriptTest != null) {
        if (!scriptTests.contains(scriptTest)) {
          scriptTests.add(scriptTest);
        }
        continue;
      }
      // A step that is itself a run of Bazel tests: its labels.
      final List<String>? labels = bazelCiTestLabels(test.script, test.parameters);
      if (labels != null) {
        for (final String label in labels) {
          if (!scriptTests.contains(label)) {
            scriptTests.add(label);
          }
          if (!stepLabels.contains(label)) {
            stepLabels.add(label);
          }
        }
        continue;
      }
      if (!test.script.endsWith('testing/run_tests.py')) {
        otherTests.add(test.name);
        continue;
      }
      final int type = test.parameters.indexOf('--type');
      if (type < 0 || type + 1 >= test.parameters.length) {
        otherTests.add('${test.name} (run_tests.py without --type: every type)');
        continue;
      }
      for (final String t in test.parameters[type + 1].split(',')) {
        if (!testTypes.contains(t)) {
          testTypes.add(t);
        }
      }
    }
    return BuilderBuild._(
      file: file,
      host: host,
      name: build.name,
      gn: gn,
      ninjaTargets: build.ninja.targets,
      archives: <String>[
        for (final BuildArchive archive in build.archives) ...archive.includePaths,
      ],
      bazelFlags: flags,
      buildDirectory: buildDirectory,
      platform: platform,
      unsupported: unsupported,
      otherPlatform: otherPlatform,
      testTypes: testTypes,
      embedderApiTypes: embedderApiTypes,
      binaryTests: binaryTests,
      scriptTests: scriptTests,
      stepLabels: stepLabels,
      embedderApiTests: embedderApiTests,
      otherTests: otherTests,
    );
  }

  /// The builder file's name (`linux_host_engine.json`).
  final String file;

  /// The host the build runs on.
  final BuilderHost host;

  /// The build's name (`ci/host_debug`).
  final String name;

  /// GN's flags as written.
  final List<String> gn;

  /// The ninja targets the build makes.
  final List<String> ninjaTargets;

  /// The archives it uploads, as paths under engine/src/out.
  final List<String> archives;

  /// The Bazel flags its GN flags amount to.
  final List<String> bazelFlags;

  /// GN's `--target-dir`, under engine/src/out.
  final String? buildDirectory;

  /// The `--platforms` of a build for another platform than the host's own
  /// (`--web`: [wasmPlatform]; `--target-os=linux --linux-cpu=arm64`:
  /// [linuxArm64Platform]; `--android --android-cpu=<cpu>`:
  /// [androidPlatforms]; a Mac's builds: [macosPlatforms]); null for the
  /// Linux host's own build.
  final String? platform;

  /// The flags the Bazel build cannot express, with the reason each.
  final List<String> unsupported;

  /// The flag naming a platform the Bazel build has none for yet
  /// (`--fuchsia`), when the build targets one: such a build is left out of
  /// the configurations, and named among [leftOutLinuxBuilds].
  final String? otherPlatform;

  /// The types its run_tests.py steps run (`dart`, `engine`, ...).
  final List<String> testTypes;

  /// The types its run_tests.py steps run with the iOS embedder API
  /// ([embedderApiFlag]): `objc`, [runTestsEmbedderApiTypeSuites]' suites.
  final List<String> embedderApiTypes;

  /// The test executables its steps run directly from the build directory
  /// (`out/<dir>/licenses_cpp_testrunner`), by name: each a Bazel test.
  final List<String> binaryTests;

  /// The Bazel tests of its steps that run a script of the checkout
  /// ([checkoutScriptTests]), by label, and the labels of its steps that
  /// are a run of Bazel tests themselves ([stepLabels]).
  final List<String> scriptTests;

  /// The labels among [scriptTests] that a step names which is itself a run
  /// of Bazel tests (`bazel_ci.py test <labels>`, [bazelCiTestLabels]).
  /// `bazel test` builds a label that is no test, and such a step names
  /// what it only builds beside its tests (the Windows port's step: the
  /// archives and DLLs a Windows build ships). A test_suite takes tests
  /// alone, so of these labels the suite has the tests, and the generated
  /// files name the rest beside it ([bazelTestNames]).
  final List<String> stepLabels;

  /// Its steps that ask for the iOS embedder API ([embedderApiFlag]) where
  /// no Bazel test runs with it -- a script, or a run_tests.py type, that
  /// has no test of that kind -- by name: they are in no suite, the
  /// generated files name them among what is not run, and a build with one
  /// cannot carry `--bazel` ([bazelBuildErrors]).
  final List<String> embedderApiTests;

  /// Its other test steps, by name (scripts a Bazel test does not stand for).
  final List<String> otherTests;

  /// The configuration's name, and the install target's and the test
  /// suite's: the build's without CI's `ci/` prefix or local_engine.json's
  /// `linux/` or `macos/` (`host_debug` for both `ci/host_debug` and
  /// `linux/host_debug`, which set the same flags) -- unless a CI build's
  /// flags differ from the developer's build of the same bare name, in
  /// which case the developer's keeps the name `et build --config <name>`
  /// knows and CI's keeps its prefix as GN's build directory does:
  /// `ci_host_debug_unopt` (`out/ci/host_debug_unopt`: asan and a Debug VM)
  /// beside `host_debug_unopt` (`out/host_debug_unopt`); and a Mac build
  /// with a Linux build's bare name keeps its OS, `mac_host_debug`, unless
  /// the two are the same build (flags, ninja targets and tests alike:
  /// `wasm_release` from either host; a developer's build of everything
  /// with no tests, on its flags alone); a Windows build with a Linux or a
  /// Mac build's name keeps its OS the same way, `windows_host_debug`.
  /// [builderBuilds] decides that once every build is read.
  String configName;

  /// [name] without its `ci/` (a Windows builder file's `ci\`), `linux/`,
  /// `macos/` or `windows/` prefix, `/` and `\` as `_`.
  static String bareName(String name) {
    final String bare = name.startsWith('ci/') || name.startsWith(r'ci\')
        ? name.substring(3)
        : name.startsWith('linux/')
        ? name.substring(6)
        : name.startsWith('macos/')
        ? name.substring(6)
        : name.startsWith('windows/')
        ? name.substring(8)
        : name;
    return bare.replaceAll('/', '_').replaceAll(r'\', '_');
  }

  /// What makes two builds of one name one build: their Bazel flags, their
  /// ninja targets and their test steps.
  String get _identity =>
      '${bazelFlags.join(' ')} | ${ninjaTargets.join(' ')} | ${testTypes.join(',')} '
      '${embedderApiTypes.join(',')} ${binaryTests.join(',')} ${scriptTests.join(',')} '
      '${embedderApiTests.join(';')} ${otherTests.join(';')}';

  /// Whether this is a CI build that names no ninja target -- GN's default
  /// target, everything (the Mac's test builds and iOS simulator builds,
  /// the Windows test builder's) -- which gets an install of everything
  /// (build_defs/dist/everything.bzl: what the root group lays out, by
  /// platform), since the recipe's later steps read the directory as GN
  /// leaves it. A build whose file still gives it to GN has the install
  /// too: it is what `tools/gn --bazel` will run for the build, and a
  /// machine can try it before the file says `--bazel` (the Windows test
  /// builder's was tried so, laid beside GN's directory). A developer's build
  /// of everything (local_engine.json) gets none: the tool reads the local
  /// engine's manifest instead.
  bool get isEverythingInstalled =>
      ninjaTargets.isEmpty && unsupported.isEmpty && !file.startsWith('local_engine');

  /// Whether this is a build of everything with no tests (the developer's
  /// builds of local_engine.json): it gets no install and no suite, so it
  /// is the same build as any of its name with the same flags.
  bool get _isEverythingWithoutTests =>
      ninjaTargets.isEmpty &&
      testTypes.isEmpty &&
      embedderApiTypes.isEmpty &&
      binaryTests.isEmpty &&
      scriptTests.isEmpty &&
      embedderApiTests.isEmpty &&
      otherTests.isEmpty;

  /// Whether [other], a build of the same name on the other host, is this
  /// build: the same flags, and the same ninja targets and tests unless
  /// this build names none.
  bool _sameBuildAs(BuilderBuild other) {
    if (bazelFlags.join(' ') != other.bazelFlags.join(' ')) {
      return false;
    }
    return _isEverythingWithoutTests || _identity == other._identity;
  }
}

/// The builds of [configs] (a builder file's name to its configuration)
/// in the order the generated files take: the `linux_*.json` files' builds
/// that target the host, the web, Linux arm64 or Android, then
/// local_engine.json's `linux/` builds -- the developer's configurations,
/// which `et build --config <name>` runs -- then the `mac_*.json` files'
/// builds for the Mac's CPUs, Android and the web, then local_engine.json's
/// `macos/` builds. iOS's and Fuchsia's are left out ([leftOutBuilds]).
List<BuilderBuild> builderBuilds(Map<String, BuilderConfig> configs) {
  final builds = <BuilderBuild>[];
  for (final BuilderHost host in BuilderHost.values) {
    for (final Build build in _buildsOf(configs, host)) {
      final read = BuilderBuild.of(_fileOf(configs, build), build);
      if (read.otherPlatform == null && read.gn.isNotEmpty) {
        builds.add(read);
      }
    }
  }
  // A Mac build with a Linux build's name keeps its OS, unless it is the
  // same build (a web build from either host; the developer's Android
  // builds, which set what CI's set and name no target of their own).
  final linuxNames = <String, List<BuilderBuild>>{};
  for (final build in builds) {
    if (build.host == BuilderHost.linux) {
      linuxNames.putIfAbsent(build.configName, () => <BuilderBuild>[]).add(build);
    }
  }
  for (final build in builds) {
    final List<BuilderBuild>? linux = linuxNames[build.configName];
    if (build.host == BuilderHost.mac &&
        linux != null &&
        !linux.any((BuilderBuild l) => build._sameBuildAs(l))) {
      build.configName = 'mac_${build.configName}';
    }
  }
  // A Windows build likewise, with the name of a Linux or a Mac build as
  // those now stand.
  final otherNames = <String, List<BuilderBuild>>{};
  for (final build in builds) {
    if (build.host != BuilderHost.windows) {
      otherNames.putIfAbsent(build.configName, () => <BuilderBuild>[]).add(build);
    }
  }
  for (final build in builds) {
    final List<BuilderBuild>? others = otherNames[build.configName];
    if (build.host == BuilderHost.windows &&
        others != null &&
        !others.any((BuilderBuild o) => build._sameBuildAs(o))) {
      build.configName = 'windows_${build.configName}';
    }
  }
  // A CI build with the developer's name and other flags keeps its `ci/`.
  final developers = <String, BuilderBuild>{
    for (final build in builds)
      if (developerFiles.contains(build.file)) build.configName: build,
  };
  for (final build in builds) {
    final BuilderBuild? developer = developers[build.configName];
    if ((build.name.startsWith('ci/') || build.name.startsWith(r'ci\')) &&
        developer != null &&
        developer.bazelFlags.join(' ') != build.bazelFlags.join(' ')) {
      build.configName = 'ci_${build.configName}';
    }
  }
  return builds;
}

/// The developer's builder files: local_engine.json and, since the split of
/// the configurations most contributors build into their own file,
/// local_engine_common.json. Their builds name the developer's
/// configurations (`host_debug`, `host_debug_unopt`, ...).
const List<String> developerFiles = <String>['local_engine.json', 'local_engine_common.json'];

/// The standalone builder files (`ci/builders/standalone/*.json`: the
/// engine_v2/builder recipe's form, where the file is one build -- `name`,
/// `gn`, `ninja`, `tests` at the top -- which BuildConfigLoader reads as a
/// builder file with no builds) as builder files of that one build, so that
/// the converter's outputs cover them as they cover the builds of
/// `linux_*.json` and `mac_*.json`: the Mac test builds moved there from
/// mac_unopt.json (#195868). Keyed as the loader keys them, by base name
/// (`mac_host_debug_unopt_arm64`), which carries the host's prefix like
/// any builder file's. [readJson] reads a file's JSON by path; a standalone
/// file without a build at its top (none today) is left as the loader read
/// it.
Map<String, BuilderConfig> withStandaloneBuilds(
  Map<String, BuilderConfig> configs,
  Map<String, Object?> Function(String path) readJson,
) {
  final result = <String, BuilderConfig>{};
  for (final MapEntry<String, BuilderConfig> entry in configs.entries) {
    final BuilderConfig config = entry.value;
    if (config.builds.isEmpty && p.basename(p.dirname(config.path)) == 'standalone') {
      final Map<String, Object?> map = readJson(config.path);
      if (map['name'] is String && map['gn'] is List<Object?>) {
        result[entry.key] = BuilderConfig.fromJson(
          path: config.path,
          map: <String, Object?>{
            'builds': <Object?>[map],
          },
        );
        continue;
      }
    }
    result[entry.key] = config;
  }
  return result;
}

/// The builds of [host]'s builder files, by file name and build order, then
/// the developer's files' builds of that host.
List<Build> _buildsOf(Map<String, BuilderConfig> configs, BuilderHost host) {
  final (String prefix, String developer) = switch (host) {
    BuilderHost.linux => ('linux_', 'linux/'),
    BuilderHost.mac => ('mac_', 'macos/'),
    BuilderHost.windows => ('windows_', 'windows/'),
  };
  // The Bazel variants of builder files (*_bazel.json: the same builds with
  // `--bazel`, for CI without a recipe change) mirror builds listed here
  // already; they are checked against them instead (bazelVariantErrors).
  final List<String> files =
      configs.keys.where((String f) => f.startsWith(prefix) && !isBazelVariant(f)).toList()..sort();
  return <Build>[
    for (final file in files) ...configs[file]!.builds,
    for (final String developerFile in developerFiles)
      if (configs.containsKey(p.basenameWithoutExtension(developerFile)))
        for (final Build build in configs[p.basenameWithoutExtension(developerFile)]!.builds)
          if (build.name.startsWith(developer)) build,
  ];
}

/// Whether a builder file (by its name without `.json`, as
/// BuildConfigLoader keys them) is the Bazel variant of another:
/// `linux_unopt_bazel` of `linux_unopt`.
bool isBazelVariant(String file) => file.endsWith('_bazel');

/// The `tools/gn` flags of a build as a Bazel variant's are matched against
/// the original's: `--x=v` as `--x v`, without the flags that say where the
/// build runs (`--bazel`, `--bazel-rbe`, `--no-bazel-rbe`, `--rbe`, `--no-rbe`,
/// `--goma`, `--no-goma`, `--xcode-symlinks`, `--no-xcode-symlinks`; what
/// bazel_ci.py's normalized_flags does on the bot).
List<String> _matchedFlags(List<String> gn) {
  const infrastructure = <String>{
    '--bazel',
    '--bazel-rbe',
    '--no-bazel-rbe',
    '--rbe',
    '--no-rbe',
    '--goma',
    '--no-goma',
    '--xcode-symlinks',
    '--no-xcode-symlinks',
  };
  final out = <String>[];
  for (final flag in gn) {
    if (infrastructure.contains(flag)) {
      continue;
    }
    if (flag.startsWith('--') && flag.contains('=')) {
      final int equals = flag.indexOf('=');
      out
        ..add(flag.substring(0, equals))
        ..add(flag.substring(equals + 1));
    } else {
      out.add(flag);
    }
  }
  return out;
}

/// The Bazel variants of the builder files (`<file>_bazel.json`) checked
/// against the files they mirror: every build of a variant must carry
/// `--bazel` and be, flags apart from the infrastructure ones, a build of
/// the original file that has a Bazel configuration and an install (what
/// `tools/gn --bazel` on the bot will look up in build/bazel/builds.json).
/// Returns the errors, one line each.
List<String> bazelVariantErrors(Map<String, BuilderConfig> configs, List<BuilderBuild> builds) {
  final errors = <String>[];
  for (final MapEntry<String, BuilderConfig> entry in configs.entries) {
    if (!isBazelVariant(entry.key)) {
      continue;
    }
    final variant = '${entry.key}.json';
    final original = '${entry.key.substring(0, entry.key.length - '_bazel'.length)}.json';
    if (!configs.containsKey(original.substring(0, original.length - 5))) {
      errors.add('$variant: no $original to mirror');
      continue;
    }
    for (final Build build in entry.value.builds) {
      if (!build.gn.contains('--bazel')) {
        errors.add("$variant's ${build.name} lacks --bazel");
      }
      final String wanted = _matchedFlags(build.gn).join(' ');
      final Iterable<BuilderBuild> matches = builds.where(
        (BuilderBuild b) => b.file == original && _matchedFlags(b.gn).join(' ') == wanted,
      );
      if (matches.isEmpty) {
        errors.add("$variant's ${build.name} is no build of $original: its flags are `$wanted`");
        continue;
      }
      final BuilderBuild mirrored = matches.first;
      if (mirrored.unsupported.isNotEmpty) {
        errors.add(
          "$variant's ${build.name} mirrors $original's ${mirrored.name}, which has no Bazel "
          'configuration (${mirrored.unsupported.join('; ')})',
        );
      } else if (mirrored.ninjaTargets.isEmpty) {
        errors.add(
          "$variant's ${build.name} mirrors $original's ${mirrored.name}, ninja's default "
          'target, which has no install',
        );
      }
    }
  }
  return errors;
}

/// The builds of the builder files that carry `--bazel` themselves (a Linux
/// builder that builds with Bazel on the bot, build/bazel/ci.md) checked the
/// way a variant's are: each must have a Bazel configuration and an install,
/// or `tools/gn --bazel` fails on the bot, and no step of it may run a test
/// executable straight from the build directory (`out/<dir>/<name>`): the
/// install lays no test, `bazel test` runs them, and the recipe runs such a
/// step's path as it is, with nothing of the Bazel build in between (the
/// Mac licenses drone, 11-04: "licenses_cpp_testrunner not found"); the
/// step is `testing/run_tests.py --variant <dir> --type binaries`, which
/// runs the same executable as its Bazel test. Nor may a step of it ask for
/// the iOS embedder API ([embedderApiFlag]) where no Bazel test runs with
/// it ([BuilderBuild.embedderApiTests]): run_tests.py refuses the flag
/// under Bazel for a type the build does not run so. Returns the errors,
/// one line each.
List<String> bazelBuildErrors(List<BuilderBuild> builds) {
  final errors = <String>[];
  for (final build in builds) {
    if (!build.gn.contains('--bazel')) {
      continue;
    }
    if (build.unsupported.isNotEmpty) {
      errors.add(
        "${build.file}'s ${build.name} carries --bazel but has no Bazel configuration "
        '(${build.unsupported.join('; ')})',
      );
    } else if (build.ninjaTargets.isEmpty && !build.isEverythingInstalled) {
      errors.add(
        "${build.file}'s ${build.name} carries --bazel but builds ninja's default target, "
        'which has no install',
      );
    }
    if (build.binaryTests.isNotEmpty) {
      errors.add(
        "${build.file}'s ${build.name} carries --bazel but a step of it runs "
        '${build.binaryTests.join(', ')} from the build directory, which the install does not '
        'lay (`bazel test` runs the tests): run the step as `flutter/testing/run_tests.py '
        '--variant ${build.buildDirectory ?? build.name} --type binaries`',
      );
    }
    if (build.embedderApiTests.isNotEmpty) {
      errors.add(
        "${build.file}'s ${build.name} carries --bazel but its steps "
        '${build.embedderApiTests.join(', ')} ask for the iOS embedder API '
        '($embedderApiFlag) where no Bazel test runs with it',
      );
    }
  }
  return errors;
}

/// The builder file's name (`linux_host_engine.json`) of [build].
String _fileOf(Map<String, BuilderConfig> configs, Build build) {
  for (final MapEntry<String, BuilderConfig> entry in configs.entries) {
    if (entry.value.builds.contains(build)) {
      return '${entry.key}.json';
    }
  }
  throw ArgumentError('${build.name} is in no builder file');
}

/// A build of the builder files that [builderBuilds] leaves out, and why.
typedef LeftOutBuild = ({String file, String name, String reason});

/// The builds of the Linux, Mac and Windows builder files that are not builds of this
/// scope: those of another platform (Fuchsia's: `--fuchsia`; iOS's: `--ios`)
/// and those with no `tools/gn` step (the web test bundles, which test
/// another build's artifacts). Listed at the end of the generated bazelrc,
/// so that a build missing from it is missing for a reason the file states
/// -- the Android embedder build went unlisted for a week behind a misfiled
/// flag.
List<LeftOutBuild> leftOutBuilds(Map<String, BuilderConfig> configs) {
  final leftOut = <LeftOutBuild>[];
  for (final BuilderHost host in BuilderHost.values) {
    for (final Build build in _buildsOf(configs, host)) {
      final read = BuilderBuild.of(_fileOf(configs, build), build);
      final String? platformFlag = read.otherPlatform;
      if (platformFlag != null) {
        leftOut.add((
          file: read.file,
          name: read.name,
          reason: 'a platform the Bazel build has none for yet ($platformFlag)',
        ));
      } else if (read.gn.isEmpty) {
        leftOut.add((file: read.file, name: read.name, reason: 'no tools/gn step: not a build'));
      }
    }
  }
  return leftOut;
}

/// The generated bazelrc: a `--config=<name>` per build whose flags all map,
/// and, last, the builder files' builds that are not builds of this scope
/// ([leftOut]), each with its reason.
String configsBazelrc(List<BuilderBuild> builds, {List<LeftOutBuild> leftOut = const []}) {
  final out = StringBuffer()
    ..writeln('# Copyright 2013 The Flutter Authors. All rights reserved.')
    ..writeln('# Use of this source code is governed by a BSD-style license that can be')
    ..writeln('# found in the LICENSE file.')
    ..writeln()
    ..writeln(
      '# Generated from ci/builders/{,standalone/}{linux,mac,windows}_*.json by gn_to_bazel; do not edit.',
    )
    ..writeln('#')
    ..writeln('# Each Linux, Mac and Windows build of the builder files -- the Linux x64')
    ..writeln("# host's own, the web's, the Linux arm64 cross builds', Android's, the Mac's")
    ..writeln("# for either CPU, a Windows x64 host's own -- as a Bazel configuration:")
    ..writeln('# `bazel build --config=<name> ...` sets')
    ..writeln("# what the build's tools/gn flags set, as far as the Bazel build has settings")
    ..writeln('# for them (gnFlags in tools/gn_to_bazel/lib/src/builders.dart says what each')
    ..writeln('# flag amounts to; --web is the wasm platform, --target-os=linux')
    ..writeln('# --linux-cpu=arm64 the Linux arm64 one, --android --android-cpu=arm64 the')
    ..writeln("# Android arm64 one, and a Mac's build is the macOS platform of its --mac-cpu,")
    ..writeln("# x64 unless given, as tools/gn's target CPU on a Mac is: a Mac's host_debug")
    ..writeln("# is an x64 build on an arm64 bot). A Mac build with a Linux build's name")
    ..writeln('# is the same configuration when it is the same build and mac_<name>')
    ..writeln("# otherwise; a Windows build with another host's name is windows_<name>.")
    ..writeln('# A build with a flag the Bazel build cannot express yet is')
    ..writeln('# listed with the reason and gets no configuration; the install target of')
    ..writeln('# each build is in BUILD.bazel beside this file.');
  // A name may be two builds' (CI's ci/host_debug and the developer's
  // linux/host_debug): one configuration, if they set the same flags.
  final written = <String, BuilderBuild>{};
  for (final build in builds) {
    out
      ..writeln()
      ..writeln('# ${build.file}: ${build.name}')
      ..writeln('#   ${build.gn.join(' ')}');
    if (build.unsupported.isNotEmpty) {
      out.writeln('# No configuration: the Bazel build cannot express');
      for (final String reason in build.unsupported) {
        out.writeln('#   $reason');
      }
      continue;
    }
    final BuilderBuild? earlier = written[build.configName];
    if (earlier != null) {
      if (earlier.bazelFlags.join(' ') != build.bazelFlags.join(' ')) {
        throw FormatException(
          "${build.file}'s ${build.name} and ${earlier.file}'s ${earlier.name} would both be "
          '--config=${build.configName} with different flags: ${build.bazelFlags.join(' ')} '
          'against ${earlier.bazelFlags.join(' ')}',
        );
      }
      out.writeln("# The same configuration as ${earlier.file}'s ${earlier.name}, above.");
      continue;
    }
    written[build.configName] = build;
    out.writeln('build:${build.configName} ${build.bazelFlags.join(' ')}');
  }
  if (leftOut.isNotEmpty) {
    out
      ..writeln()
      ..writeln('# Not configurations: the builds of these files that are not builds of this')
      ..writeln("# scope -- another platform's, or a test-only build with no tools/gn step.")
      ..writeln('# Every other build of the Linux, Mac and Windows builder files is above.');
    for (final build in leftOut) {
      out.writeln('#   ${build.file}: ${build.name} -- ${build.reason}');
    }
  }
  return out.toString();
}

/// The setting that holds on [host] and on no other machine
/// (build/bazel/BUILD.bazel's host_os_is_*): what a builder's install is
/// compatible with.
String _hostSetting(BuilderHost host) => switch (host) {
  BuilderHost.linux => '//engine/src/flutter/build/bazel:host_os_is_linux',
  BuilderHost.mac => '//engine/src/flutter/build/bazel:host_os_is_mac',
  BuilderHost.windows => '//engine/src/flutter/build/bazel:host_os_is_win',
};

/// An install of everything (build_defs/dist/everything.bzl) for [build], a
/// CI build that names no ninja target, into its directory, compatible with
/// its host alone as every builder's install is.
void _everythingInstallInto(StringBuffer out, BuilderBuild build) {
  final String hostSetting = _hostSetting(build.host);
  out
    ..writeln('install(')
    ..writeln('    name = "${build.configName}",')
    ..writeln('    testonly = True,')
    ..writeln('    contents = everything_contents(),');
  if (build.buildDirectory != null) {
    out.writeln('    directory = "${build.buildDirectory}",');
  }
  out
    ..writeln('    files = everything_files(),')
    ..writeln('    target_compatible_with = select({')
    ..writeln('        "$hostSetting": [],')
    ..writeln('        "//conditions:default": ["@platforms//:incompatible"],')
    ..writeln('    }),')
    ..writeln('    trees = everything_trees(),')
    ..writeln(')');
}

/// What a build's ninja targets amount to for its install: the Bazel labels
/// of the targets to install (`resolved`), the targets with no Bazel
/// counterpart yet (`missing`), and the test executables among them
/// (`tests`), which `bazel test` runs from their own place rather than the
/// install laying them.
({List<String> resolved, List<String> missing, List<String> tests}) _installContents(
  BuilderBuild build,
  Map<String, Set<String>> convertedTargets, {
  required Map<String, Set<String>> convertedTests,
  required Map<String, String?> packageConditions,
}) {
  final resolved = <String>[];
  final missing = <String>[];
  final tests = <String>[];
  for (final String target in build.ninjaTargets) {
    // A build output named by its path (`clang_x64/gen_snapshot`, the AOT
    // builders' host gen_snapshot): the target that produces it, when the
    // build-output table has it.
    final String? output = buildOutputLabels['$buildDirRoot/$target'];
    if (output != null) {
      if (!resolved.contains(output)) {
        resolved.add(output);
      }
      continue;
    }
    if (_ninjaTargetLabel(target, convertedTests, build, packageConditions) != null) {
      // A test executable: GN builds it for run_tests.py to run from the
      // build directory; here `bazel test` runs it from its own place
      // (the build's <name>_tests suite), and an install depending on a
      // test would besides put the test in a second, trimmed
      // configuration beside the one `bazel test` analyzes.
      if (!tests.contains(target)) {
        tests.add(target);
      }
      continue;
    }
    final String? label = _ninjaTargetLabel(target, convertedTargets, build, packageConditions);
    if (label == null) {
      missing.add(target);
    } else if (!resolved.contains(label)) {
      resolved.add(label);
    }
  }
  return (resolved: resolved, missing: missing, tests: tests);
}

/// The Bazel suites of a build's tests, by what the builder file runs: each
/// run_tests.py type (`engine` resolved to the converted tests of
/// [runTestsEngineSuites], the Mac's or a Windows host's; the others
/// [runTestsTypeSuites]),
/// the types run with the iOS embedder API (`embedderApiTypes`,
/// [runTestsEmbedderApiTypeSuites]),
/// the test executables a step runs from the build directory (`binaries`;
/// under `run_tests.py --type binaries`, the test executables among the
/// build's ninja targets), and the steps that run a script of the checkout
/// (`scripts`, [checkoutScriptTests], with the tests a step names that is a
/// run of Bazel tests itself); `built` are the labels of such a step that
/// are no tests ([_stepBuilds]), which are in no suite; `missing` names
/// what has no Bazel test yet.
({
  Map<String, List<String>> types,
  Map<String, List<String>> embedderApiTypes,
  List<String> binaries,
  List<String> scripts,
  List<String> built,
  List<String> missing,
})
_testSuites(
  BuilderBuild build,
  Map<String, Set<String>> convertedTests, {
  required Map<String, String?> packageConditions,
  required Map<String, Set<String>>? bazelTests,
}) {
  final binaries = <String>[];
  final missing = <String>[];
  for (final String name in build.binaryTests) {
    final String? label = _ninjaTargetLabel(name, convertedTests, build, packageConditions);
    if (label == null) {
      missing.add('$name (run from the build directory)');
    } else if (!binaries.contains(label)) {
      binaries.add(label);
    }
  }
  // `run_tests.py --type binaries`, a Bazel build's form of a step that runs
  // a test executable from the build directory: the test executables among
  // the build's ninja targets (what such a step would have run).
  if (build.testTypes.contains('binaries')) {
    var found = false;
    for (final String name in build.ninjaTargets) {
      final String? label = _ninjaTargetLabel(name, convertedTests, build, packageConditions);
      if (label == null) {
        continue;
      }
      found = true;
      if (!binaries.contains(label)) {
        binaries.add(label);
      }
    }
    if (!found) {
      missing.add('the binaries type (no test executable among the ninja targets)');
    }
  }
  final types = <String, List<String>>{};
  for (final String type in build.testTypes) {
    if (type == 'binaries') {
      continue;
    }
    final labels = <String>[];
    if (type == 'engine') {
      // run_tests.py runs another list on each host.
      final List<String> names = switch (build.host) {
        BuilderHost.linux => runTestsEngineSuites,
        BuilderHost.mac => runTestsEngineSuitesMac,
        BuilderHost.windows => runTestsEngineSuitesWindows,
      };
      for (final name in names) {
        final String? label = _ninjaTargetLabel(name, convertedTests, build, packageConditions);
        if (label == null) {
          missing.add('$name (engine)');
        } else if (!labels.contains(label)) {
          labels.add(label);
        }
      }
    } else {
      final List<String>? known = runTestsTypeSuites[type];
      if (known == null) {
        missing.add('the $type type');
        continue;
      }
      labels.addAll(known);
    }
    types[type] = labels;
  }
  // The types run with the iOS embedder API, and the steps that ask for it
  // where no Bazel test runs with it.
  final embedderApiTypes = <String, List<String>>{
    for (final String type in build.embedderApiTypes) type: runTestsEmbedderApiTypeSuites[type]!,
  };
  for (final String name in build.embedderApiTests) {
    missing.add('$name ($embedderApiFlag)');
  }
  final List<String> built = _stepBuilds(build, bazelTests);
  return (
    types: types,
    embedderApiTypes: embedderApiTypes,
    binaries: binaries,
    scripts: <String>[
      for (final String label in build.scriptTests)
        if (!built.contains(label)) label,
    ],
    built: built,
    missing: missing,
  );
}

/// The labels of [build]'s steps that are a run of Bazel tests
/// ([BuilderBuild.stepLabels]) which are no tests: what such a step builds
/// and does not run. [bazelTests] has each Bazel package those steps name
/// (`//engine/src/flutter/fml`) with the names of its tests
/// ([bazelTestNames]); a package it has not declares none. Null is no
/// knowledge of the packages: every label is then taken for a test.
List<String> _stepBuilds(BuilderBuild build, Map<String, Set<String>>? bazelTests) {
  if (bazelTests == null) {
    return const <String>[];
  }
  bool isTest(String label) {
    final int colon = label.indexOf(':');
    final String package = colon < 0 ? label : label.substring(0, colon);
    final String name = colon < 0
        ? label.substring(label.lastIndexOf('/') + 1)
        : label.substring(colon + 1);
    return bazelTests[package]?.contains(name) ?? false;
  }

  return <String>[
    for (final String label in build.stepLabels)
      if (!isTest(label)) label,
  ];
}

/// The generated BUILD file: an `install` per build over the Bazel
/// counterparts of its ninja targets, and a `test_suite` per build with
/// tests over the suites that stand for its run_tests.py types.
/// [convertedTargets] maps each converted GN package
/// (`//flutter/build/archives`) to its targets' names, [convertedTests] to
/// the names of those that are tests. [bazelTests] maps each Bazel package
/// that a step names which is a run of Bazel tests itself to the names of
/// its tests ([_stepBuilds]; null: every label of such a step is taken for
/// a test).
String buildersBuildFile(
  List<BuilderBuild> builds,
  Map<String, Set<String>> convertedTargets, {
  Map<String, Set<String>> convertedTests = const <String, Set<String>>{},
  Map<String, String?> packageConditions = const <String, String?>{},
  Map<String, Set<String>>? bazelTests,
}) {
  final out = StringBuffer()
    ..writeln('# Copyright 2013 The Flutter Authors. All rights reserved.')
    ..writeln('# Use of this source code is governed by a BSD-style license that can be')
    ..writeln('# found in the LICENSE file.')
    ..writeln()
    ..writeln(
      '# Generated from ci/builders/{,standalone/}{linux,mac,windows}_*.json by gn_to_bazel; do not edit.',
    )
    ..writeln('#')
    ..writeln('# An install target per Linux, Mac and Windows build of the builder files')
    ..writeln("# (the Linux x64 host's own, the web's, the Linux arm64 cross builds',")
    ..writeln("# Android's, the Mac's for either CPU, a Windows x64 host's own; a Mac build")
    ..writeln("# with a Linux build's name is mac_<name> unless it is the same build, a")
    ..writeln("# Windows build with another host's name windows_<name>), over the Bazel")
    ..writeln('# counterparts of its ninja targets: `bazel run --config=<name> :<name>` builds')
    ..writeln("# what the build builds and lays it into GN's build directory for it")
    ..writeln('# (--target-dir, or the directory tools/gn names for the flags), as the')
    ..writeln("# builder's recipe expects to find it. A ninja target with no Bazel")
    ..writeln('# counterpart yet is listed; a build whose configuration the Bazel build')
    ..writeln('# cannot express yet (configs.bazelrc) is built with the flags of the nearest')
    ..writeln('# one; a test executable among the targets is not installed, since `bazel')
    ..writeln("# test` runs tests from their own place. A Mac build's install and suite are")
    ..writeln('# compatible with macOS alone, as their contents are: a wildcard build on')
    ..writeln("# Linux skips them; a Windows build's with a Windows host alone, where the")
    ..writeln('# install is a batch file (build_defs/dist/install.bzl). A build with tests')
    ..writeln('# has a <name>_tests')
    ..writeln('# suite over the Bazel suites that stand for its run_tests.py types')
    ..writeln("# (runTestsTypeSuites and runTestsEngineSuites with the Mac's and a Windows")
    ..writeln("# host's lists, in builders.dart): `bazel test")
    ..writeln('# --config=<name> :<name>_tests` runs what the build runs, with its other test')
    ..writeln('# steps (scripts of the checkout) listed. The suites are manual: each stands')
    ..writeln('# for one builder, named; a wildcard run of the tree has the tests themselves.')
    ..writeln()
    ..writeln(
      'load("//build_defs/dist:everything.bzl", "everything_contents", "everything_files", "everything_trees")',
    )
    ..writeln('load("//build_defs/dist:install.bzl", "install")')
    ..writeln()
    ..writeln('package(default_visibility = ["//visibility:public"])')
    ..writeln()
    ..writeln('# The builder files themselves, for the tests of the packages that read')
    ..writeln('# them (//engine/src/flutter/ci:builder_configs).')
    ..writeln('filegroup(')
    ..writeln('    name = "json",')
    ..writeln('    srcs = glob(["**/*.json"]),')
    ..writeln(')');
  // A name may be two builds' (CI's ci/wasm_release and the developer's
  // linux/wasm_release, one configuration): one install and one suite, if
  // they build and run the same.
  final installs = <String, (BuilderBuild, String)>{};
  final suites = <String, (BuilderBuild, String)>{};
  for (final build in builds) {
    final (
      resolved: List<String> resolved,
      missing: List<String> missing,
      tests: List<String> tests,
    ) = _installContents(
      build,
      convertedTargets,
      convertedTests: convertedTests,
      packageConditions: packageConditions,
    );
    out
      ..writeln()
      ..writeln('# ${build.file}: ${build.name}');
    if (build.ninjaTargets.isEmpty) {
      if (build.isEverythingInstalled) {
        // GN's default target, everything, for a CI build: an install of
        // what the root group lays out (build_defs/dist/everything.bzl, the
        // local engine's contents), since the recipe's later steps read the
        // directory -- the iOS xcframework generator takes Flutter.framework
        // from each simulator build's, the test steps run the suite.
        out.writeln("#   ninja's default target, everything:");
        out.writeln('#   bazel run --config=${build.configName} :${build.configName}');
        final (BuilderBuild, String)? earlier = installs[build.configName];
        if (earlier != null) {
          if (earlier.$2 != 'everything') {
            throw FormatException(
              "${build.file}'s ${build.name} and ${earlier.$1.file}'s ${earlier.$1.name} would both be "
              'the install :${build.configName} with different contents: everything against ${earlier.$2}',
            );
          }
          out.writeln("# The same install as ${earlier.$1.file}'s ${earlier.$1.name}, above.");
        } else {
          installs[build.configName] = (build, 'everything');
          _everythingInstallInto(out, build);
        }
        _testSuiteInto(
          out,
          build,
          convertedTests,
          suites,
          packageConditions: packageConditions,
          bazelTests: bazelTests,
        );
        continue;
      }
      // GN's default target in a developer's build, or in one with no
      // configuration: the whole build, which the flutter tool reads where
      // Bazel builds it, through the root package's local engine manifest;
      // no install. Its tests, if it has any, get their suite.
      out.writeln(
        "#   ninja's default target, everything: "
        'bazel build --config=${build.configName} //engine/src/flutter:local_engine',
      );
      _testSuiteInto(
        out,
        build,
        convertedTests,
        suites,
        packageConditions: packageConditions,
        bazelTests: bazelTests,
      );
      continue;
    }
    if (build.unsupported.isEmpty) {
      out.writeln('#   bazel run --config=${build.configName} :${build.configName}');
    } else {
      out.writeln('#   no configuration (configs.bazelrc); the flags would be:');
      out.writeln('#   ${build.bazelFlags.join(' ')}');
    }
    if (missing.isNotEmpty) {
      out.writeln('# Not built, no Bazel counterpart yet: ${missing.join(', ')}.');
    }
    if (tests.isNotEmpty) {
      out.writeln('# Tests, run by `bazel test` rather than installed: ${tests.join(', ')}.');
    }
    if (resolved.isEmpty) {
      out.writeln('# Nothing to install.');
      _testSuiteInto(
        out,
        build,
        convertedTests,
        suites,
        packageConditions: packageConditions,
        bazelTests: bazelTests,
      );
      continue;
    }
    resolved.sort(compareBuildifierStrings);
    final install = '${resolved.join(' ')} into ${build.buildDirectory ?? 'the variant'}';
    final (BuilderBuild, String)? earlier = installs[build.configName];
    if (earlier != null) {
      if (earlier.$2 != install) {
        throw FormatException(
          "${build.file}'s ${build.name} and ${earlier.$1.file}'s ${earlier.$1.name} would both be "
          'the install :${build.configName} with different contents: $install against ${earlier.$2}',
        );
      }
      out.writeln("# The same install as ${earlier.$1.file}'s ${earlier.$1.name}, above.");
      _testSuiteInto(
        out,
        build,
        convertedTests,
        suites,
        packageConditions: packageConditions,
        bazelTests: bazelTests,
      );
      continue;
    }
    installs[build.configName] = (build, install);
    // A build's ninja targets include its test executables; the install
    // of them is testonly, as anything depending on a test must be.
    out
      ..writeln('install(')
      ..writeln('    name = "${build.configName}",')
      ..writeln('    testonly = True,');
    if (resolved.length == 1) {
      out.writeln('    contents = ["${resolved.single}"],');
    } else {
      out.writeln('    contents = [');
      for (final label in resolved) {
        out.writeln('        "$label",');
      }
      out.writeln('    ],');
    }
    if (build.buildDirectory != null) {
      out.writeln('    directory = "${build.buildDirectory}",');
    }
    // A builder's install is its host's: a Linux builder's on a Linux
    // machine, a Mac's on a Mac (its Android builds included, whose target
    // platform is Android), so that `ci/builders:all` analyzes on either
    // host, skipping the others'.
    final String hostSetting = _hostSetting(build.host);
    out
      ..writeln('    target_compatible_with = select({')
      ..writeln('        "$hostSetting": [],')
      ..writeln('        "//conditions:default": ["@platforms//:incompatible"],')
      ..writeln('    }),')
      ..writeln(')');
    _testSuiteInto(
      out,
      build,
      convertedTests,
      suites,
      packageConditions: packageConditions,
      bazelTests: bazelTests,
    );
  }
  return out.toString();
}

/// `build/bazel/builds.json`: the builder files' builds as `tools/gn
/// --bazel` and `testing/run_tests.py` read them on a CI bot that builds
/// with Bazel (build/bazel/ci.md, beside bazel_ci.py, which reads it; not
/// under ci/builders, whose every JSON file engine_build_configs loads as a
/// builder file): one entry per build, by host, with the
/// build's tools/gn flags as the builder file writes them (the key tools/gn
/// matches its flags against, infrastructure flags aside), its build
/// directory, its Bazel configuration and install target (null when the
/// Bazel build cannot express the build, with the reasons), the ninja
/// targets the recipe asks ninja for (each gets a phony edge), and the
/// Bazel suites of its run_tests.py types, test executables and checkout
/// scripts. Builds without a configuration or an install are listed all
/// the same, so that tools/gn can say why it refuses them.
String buildersJson(
  List<BuilderBuild> builds,
  Map<String, Set<String>> convertedTargets, {
  Map<String, Set<String>> convertedTests = const <String, Set<String>>{},
  Map<String, String?> packageConditions = const <String, String?>{},
  Map<String, Set<String>>? bazelTests,
}) {
  final hosts = <String, List<Map<String, Object?>>>{
    for (final BuilderHost host in BuilderHost.values) host.name: [],
  };
  for (final build in builds) {
    final (
      resolved: List<String> resolved,
      missing: List<String> missing,
      tests: List<String> tests,
    ) = _installContents(
      build,
      convertedTargets,
      convertedTests: convertedTests,
      packageConditions: packageConditions,
    );
    final (
      types: Map<String, List<String>> types,
      embedderApiTypes: Map<String, List<String>> embedderApiTypes,
      binaries: List<String> binaries,
      scripts: List<String> scripts,
      built: List<String> _,
      missing: List<String> missingTests,
    ) = _testSuites(
      build,
      convertedTests,
      packageConditions: packageConditions,
      bazelTests: bazelTests,
    );
    final bool configured = build.unsupported.isEmpty;
    final bool installed =
        configured &&
        (build.isEverythingInstalled || (build.ninjaTargets.isNotEmpty && resolved.isNotEmpty));
    final bool hasSuite =
        types.values.any((List<String> l) => l.isNotEmpty) ||
        embedderApiTypes.isNotEmpty ||
        binaries.isNotEmpty ||
        scripts.isNotEmpty;
    hosts[build.host.name]!.add(<String, Object?>{
      'file': build.file,
      'name': build.name,
      'gn': build.gn,
      'build_directory': build.buildDirectory,
      'config': configured ? build.configName : null,
      'unsupported': build.unsupported,
      'install': installed ? '//engine/src/flutter/ci/builders:${build.configName}' : null,
      'ninja_targets': build.ninjaTargets,
      'ninja_targets_not_built': missing,
      'ninja_targets_tested': tests,
      'tests': <String, Object?>{
        'suite': hasSuite ? '//engine/src/flutter/ci/builders:${build.configName}_tests' : null,
        'types': types,
        // The types run with --enable-embedder-api, for a build that has any.
        if (embedderApiTypes.isNotEmpty) 'embedder_api_types': embedderApiTypes,
        'binaries': binaries,
        'scripts': scripts,
        'missing': missingTests,
      },
    });
  }
  const encoder = JsonEncoder.withIndent('  ');
  return '${encoder.convert(<String, Object?>{'_comment': 'Generated from ci/builders/{,standalone/}{linux,mac,windows}_*.json by gn_to_bazel; do not edit. '
      'The builds as tools/gn --bazel and testing/run_tests.py read them (build/bazel/ci.md).', 'builds': hosts})}\n';
}

/// `<name>_tests`: the suites of [build]'s run_tests.py types. [written]
/// has the suites written so far by name: a second build of a name gets a
/// note instead, when it runs the same.
void _testSuiteInto(
  StringBuffer out,
  BuilderBuild build,
  Map<String, Set<String>> convertedTests,
  Map<String, (BuilderBuild, String)> written, {
  Map<String, String?> packageConditions = const <String, String?>{},
  Map<String, Set<String>>? bazelTests,
}) {
  if (build.testTypes.isEmpty &&
      build.embedderApiTypes.isEmpty &&
      build.binaryTests.isEmpty &&
      build.scriptTests.isEmpty &&
      build.embedderApiTests.isEmpty &&
      build.otherTests.isEmpty) {
    return;
  }
  final (
    types: Map<String, List<String>> types,
    embedderApiTypes: Map<String, List<String>> embedderApiTypes,
    binaries: List<String> binaries,
    scripts: List<String> scripts,
    built: List<String> built,
    missing: List<String> missing,
  ) = _testSuites(
    build,
    convertedTests,
    packageConditions: packageConditions,
    bazelTests: bazelTests,
  );
  final suites = <String>[];
  for (final label in <String>[
    ...scripts,
    ...binaries,
    for (final List<String> t in types.values) ...t,
    for (final List<String> t in embedderApiTypes.values) ...t,
  ]) {
    final String written = buildifierLabel(label);
    if (!suites.contains(written)) {
      suites.add(written);
    }
  }
  out.writeln();
  if (build.testTypes.isNotEmpty) {
    out.writeln("# ${build.name}'s tests: run_tests.py --type ${build.testTypes.join(',')}.");
  }
  if (build.embedderApiTypes.isNotEmpty) {
    out.writeln(
      "# ${build.name}'s tests with the iOS embedder API: run_tests.py --type "
      '${build.embedderApiTypes.join(',')} $embedderApiFlag.',
    );
  }
  if (build.binaryTests.isNotEmpty) {
    out.writeln(
      "# ${build.name}'s tests run from the build directory: ${build.binaryTests.join(', ')}.",
    );
  }
  if (missing.isNotEmpty) {
    out.writeln('# Not run, no Bazel test yet: ${missing.join(', ')}.');
  }
  if (scripts.isNotEmpty) {
    out.writeln(
      "# ${build.name}'s steps that run a script of the checkout, as Bazel tests: "
      '${scripts.join(', ')}.',
    );
  }
  if (built.isNotEmpty) {
    out.writeln('# Built by a step that runs Bazel tests, and no tests: ${built.join(', ')}.');
  }
  if (build.otherTests.isNotEmpty) {
    out.writeln('# Other steps, scripts of the checkout: ${build.otherTests.join('; ')}.');
  }
  if (suites.isEmpty) {
    out.writeln('# Nothing to run.');
    return;
  }
  suites.sort(compareBuildifierStrings);
  final (BuilderBuild, String)? earlier = written[build.configName];
  if (earlier != null) {
    if (earlier.$2 != suites.join(' ')) {
      throw FormatException(
        "${build.file}'s ${build.name} and ${earlier.$1.file}'s ${earlier.$1.name} would both be "
        'the suite :${build.configName}_tests with different tests: ${suites.join(' ')} '
        'against ${earlier.$2}',
      );
    }
    out.writeln("# The same suite as ${earlier.$1.file}'s ${earlier.$1.name}, above.");
    return;
  }
  written[build.configName] = (build, suites.join(' '));
  // Manual: a suite stands for one builder's run, invoked by name; a
  // wildcard run of the tree would otherwise run the builders' suites over
  // again, the benchmarks among them, which are manual for a reason.
  out
    ..writeln('test_suite(')
    ..writeln('    name = "${build.configName}_tests",')
    ..writeln('    tags = ["manual"],');
  if (suites.length == 1) {
    out.writeln('    tests = ["${suites.single}"],');
  } else {
    out.writeln('    tests = [');
    for (final label in suites) {
      out.writeln('        "$label",');
    }
    out.writeln('    ],');
  }
  out.writeln(')');
}

/// The Bazel label of a ninja target of a build (`flutter/build/archives:artifacts`,
/// `flutter/tools/font_subset`, `sky_engine`, `clang_x64/gen_snapshot`), or
/// null when nothing converted answers to it. GN's ninja targets are labels
/// without the leading `//`, a directory for its target of the same name, a
/// bare target name when it is unique in the build, an output's path under
/// the build directory, or ninja's `default`; a word is a directory before
/// it is a name (`flutter` is `//flutter:flutter`).
String? _ninjaTargetLabel(
  String target,
  Map<String, Set<String>> convertedTargets,
  BuilderBuild build,
  Map<String, String?> packageConditions,
) {
  // ninja's `default` is every target of the GN build (the root BUILD.gn
  // has no group of that name); the root group `flutter` -- what `ninja
  // flutter` builds, and all the artifacts a build lays -- stands for it.
  if (target == 'default') {
    target = 'flutter';
  }
  // A target of a file GN reads under a condition (sky/dist under
  // is_android) exists in the builds the condition holds for and in no
  // other: a bare name unique in a host build (`sky_engine`, the package)
  // is not made ambiguous by an Android-only target of the same name.
  bool exists(String gnPackage) => fileHolds(packageConditions[gnPackage], build);
  String gnPackage;
  String name;
  if (target.contains(':')) {
    final int colon = target.indexOf(':');
    gnPackage = '//${target.substring(0, colon)}';
    name = target.substring(colon + 1);
  } else if (target.contains('/') ||
      mainRepositoryLayout.owningPackage('engine/src/$target') == 'engine/src/$target') {
    gnPackage = '//$target';
    name = p.basename(target);
  } else {
    // A bare name: the one converted target of that name, if there is one.
    final candidates = <String>[
      for (final MapEntry<String, Set<String>> entry in convertedTargets.entries)
        if (entry.value.contains(target) && exists(entry.key)) entry.key,
    ];
    if (candidates.length != 1) {
      return null;
    }
    gnPackage = candidates.single;
    name = target;
  }
  if (!(convertedTargets[gnPackage]?.contains(name) ?? false) || !exists(gnPackage)) {
    return null;
  }
  return bazelLabel('$gnPackage:$name', package: gnPackage);
}

/// Whether a converted file's [condition] (the manifest's
/// `ConvertedFile.condition`: `is_android`, a disjunction such as `is_ios
/// || is_mac`, or null for a file GN always reads) holds for [build]: the
/// OS predicates against the build's platform; any other condition is
/// taken to hold.
bool fileHolds(String? condition, BuilderBuild build) {
  if (condition == null) {
    return true;
  }
  final String? platform = build.platform;
  final bool android = androidPlatforms.values.any((String p) => platform == '--platforms=$p');
  final bool mac = macosPlatforms.values.any((String p) => platform == '--platforms=$p');
  final bool ios =
      platform == '--platforms=$iosDevicePlatform' ||
      iosSimulatorPlatforms.values.any((String p) => platform == '--platforms=$p');
  final wasm = platform == '--platforms=$wasmPlatform';
  final bool windows = windowsPlatforms.values.any((String p) => platform == '--platforms=$p');
  return condition
      .split('||')
      .any(
        (String variable) => switch (variable.trim()) {
          'is_android' => android,
          'is_wasm' => wasm,
          'is_mac' => mac,
          'is_ios' => ios,
          'is_apple' => mac || ios,
          'is_win' => windows,
          'is_linux' => !android && !wasm && !mac && !ios && !windows,
          _ => true,
        },
      );
}
