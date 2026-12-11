# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A directory of package:flutter's tests under Bazel (framework_tests).

What every directory of packages/flutter/test shares, given once:
package:flutter's name and pubspec, the test tree's package
configurations, prelude kernel, asset directory, test configuration and
helpers, and the two SDK-cache paths tests read through FLUTTER_ROOT
(flutter_sdk_cache.bzl). A directory's BUILD file names its tests and
anything of its own.

framework_web_tests is the same directory's tests in a browser, as dev/bots'
web_canvaskit_tests and web_skwasm_tests shards run them: the tool itself,
`flutter test --platform=chrome [--wasm]`, over a batch of files.
"""

load("@host_platform//:host.bzl", "HOST_DART_SDK")
load("//build_defs/dart:flutter_test.bzl", "flutter_tests")
load("//build_defs/dart:flutter_tool_test.bzl", "flutter_tool_facsimile_test")

def framework_tests(name, tests, data = [], deps = [], impeller = True, prelude = "//packages/flutter/test:prelude", compile_args = [], **kwargs):
    """One flutter_test per file of `tests`, as `flutter test` runs packages/flutter's, and a suite.

    Args:
      name: the suite's name (the directory's); `<name>_impeller` is the
        same tests rendering with Impeller.
      tests: the test files (a glob of `*_test.dart`).
      data: what the tests read at run time besides the directory's non-Dart files.
      deps: other files the compiles may read besides the test tree's helpers.
      impeller: whether to declare the Impeller runs too (`<name>_impeller`;
        //packages/flutter/test:all_impeller), as dev/bots' framework_tests
        shard runs `flutter test --enable-impeller` over the package.
      prelude: the kernel the compiles start from; the tree's, or one
        compiled with other arguments for a variant.
      compile_args: further frontend server arguments, the prelude's too
        (the widgets suite without creation-location tracking).
      **kwargs: flutter_tests' other arguments (flaky, large, size, tags, network).
    """
    flutter_tests(
        name = name,
        tests = tests,
        impeller = impeller,
        prelude = prelude,
        compile_args = compile_args,
        app_name = "flutter",
        pubspec = "//packages/flutter:pubspec.yaml",
        assets = "//packages/flutter/test:test_assets",
        # What a test reads at run time: the directory's files that are not
        # Dart, and the SDK cache's two paths (the Dart SDK the engine builds
        # with, the Material fonts).
        data = native.glob(
            ["**"],
            allow_empty = True,
            exclude = [
                "**/*.dart",
                "BUILD.bazel",
            ],
        ) + data,
        cache = {
            HOST_DART_SDK + "//:dart": "dart-sdk",
            "@material_fonts//:fonts": "artifacts/material_fonts",
        },
        package_config = "//packages/flutter/test:package_config",
        runtime_package_config = "//packages/flutter/test:runtime_package_config",
        test_config = "//packages/flutter/test:flutter_test_config.dart",
        # The configuration is flutter_goldens': what Flutter Gold accepts,
        # for the files that compare goldens.
        gold_expectations = Label("@gold_expectations//:expectations.json"),
        # The test tree's helpers, this directory's among them.
        deps = ["//packages/flutter/test:helpers"] + deps,
        **kwargs
    )

# The test files dev/bots' web shards leave out, by their path in
# package:flutter (run_web_tests.dart's kWebTestFileKnownFailures: two that
# do not compile for the web, one whose failing cases await their skips).
# The tool compiles a run's files into one program, so a file that does not
# compile fails its whole batch.
WEB_TEST_KNOWN_FAILURES = [
    "test/examples/sector_layout_test.dart",
    "test/material/text_field_test.dart",
    "test/services/message_codecs_vm_test.dart",
]

# The files that take a minute or more in a browser on the bots (the
# CanvasKit shards' logs of 2026-12-10: 75 s to 213 s each, a quarter of
# the shards' test time in eight of 925 files). They are dealt first, so
# that a directory's batches share them out: dealt with the rest, four of
# material's six fell into one batch, which would have taken nearly twice
# as long as any other. A name that matches no file is ignored.
_WEB_TEST_SLOW_FILES = [
    "test/cupertino/action_sheet_test.dart",
    "test/cupertino/text_field_test.dart",
    "test/material/date_picker_test.dart",
    "test/material/date_range_picker_test.dart",
    "test/material/dropdown_menu_test.dart",
    "test/material/dropdown_test.dart",
    "test/material/menu_anchor_test.dart",
    "test/material/search_anchor_test.dart",
]

# The renderers' runs: the flag `flutter test --platform=chrome` takes, and
# how many files a batch holds at most. A batch costs its compile and the
# tool's start whatever its size (half a minute on a bot); under --wasm the
# tests themselves take a fraction of the time, so its batches are larger.
_WEB_RENDERERS = {
    "canvaskit": struct(flag = "", batch = 40),
    "skwasm": struct(flag = " --wasm", batch = 120),
}

# The megabytes of memory Bazel reserves for a batch. On a workstation the
# largest batches of either renderer held 6.5 GB at their peak -- the tool,
# its compiler and Chrome -- and wrote 1.3 GB of files into their sandbox,
# which is memory too where the sandboxes are in /dev/shm (a bot's).
_WEB_BATCH_MEMORY = 8192

def framework_web_tests(name, tests):
    """A directory's test files in a browser: batches the tool runs, and a suite for each renderer.

    dev/bots' web_canvaskit_tests and web_skwasm_tests shards run
    `flutter test --platform=chrome [--wasm]` in packages/flutter over a
    slice of every `*_test.dart` under test/'s directories
    (run_web_tests.dart's _runWebUnitTests). Here a directory's files are
    dealt into batches -- the slow ones first, then the rest in sorted
    order: file i into batch i modulo the number of batches, which spreads
    the slow files and a directory's heavy neighbours -- and a
    batch is one test: the tool's own run from its facsimile
    (//packages/flutter_tools:framework_web_facsimile), with the pinned
    Chrome, comparing goldens offline as the VM tests do. `<name>_canvaskit`
    and `<name>_skwasm` are the directory's suites, `<name>_<renderer>_<i>`
    their batches; a directory with no file for the web declares nothing.

    Args:
      name: what the suites' and the batches' names begin with (`web`).
      tests: every test file of the directory (a glob of `**/*_test.dart`):
        the shards take the files the VM suites leave out as web-only too.
    """
    directory = native.package_name()[len("packages/flutter/"):]
    kept = [f for f in tests if directory + "/" + f not in WEB_TEST_KNOWN_FAILURES]
    slow = sorted([f for f in kept if directory + "/" + f in _WEB_TEST_SLOW_FILES])
    files = slow + sorted([f for f in kept if f not in slow])
    if not files:
        return
    for renderer, run in _WEB_RENDERERS.items():
        count = (len(files) + run.batch - 1) // run.batch
        batches = []
        for index in range(count):
            batch = files[index::count]
            batch_name = "%s_%s_%d" % (name, renderer, index)
            batches.append(batch_name)
            flutter_tool_facsimile_test(
                name = batch_name,
                size = "enormous",
                # dev/bots' command (_runFlutterWebTest), its JSON report
                # among the test's outputs.
                commands = [
                    "FLUTTER_WEB=true flutter test --reporter=expanded " +
                    "--file-reporter=json:$TEST_UNDECLARED_OUTPUTS_DIR/test_results.json -v --platform=chrome" +
                    run.flag + " --dart-define=DART_HHH_BOT=false " +
                    " ".join([directory + "/" + f for f in batch]),
                ],
                # The batch's test files and nothing else: dev/bots asks
                # Bazel for them, to run a file that is in no batch as
                # before (bazel.dart's addBatches).
                data = batch,
                facsimile = "//packages/flutter_tools:framework_web_facsimile",
                gold_expectations = Label("@gold_expectations//:expectations.json"),
                # The helpers a test may make a comparison through.
                gold_sources = ["//packages/flutter/test:helpers"],
                project = "packages/flutter",
                # The tool, its compile and a browser at once: four cores
                # and the memory above, by which Bazel decides how many
                # batches a machine runs together (a test's size alone
                # would let one start per core). Off the remote workers,
                # as every test that runs the tool (pub resolves the
                # workspace with git there). Manual: the suites name them.
                tags = [
                    "cpu:4",
                    "manual",
                    "no-remote-exec",
                    "resources:memory:%d" % _WEB_BATCH_MEMORY,
                ],
                target_compatible_with = ["@platforms//os:linux"],
            )
        native.test_suite(
            name = name + "_" + renderer,
            tags = ["manual"],
            tests = [":" + batch for batch in batches],
        )
