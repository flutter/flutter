# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The flutter tool run in a project of the repository, as a test (flutter_tool_test).

dev/bots runs the tool in whole projects besides running its tests:
`flutter test` in the projects with build hooks (test.dart's
_runIntegrationToolTests), `flutter build` over the examples.
flutter_tool_test is such a run as a Bazel test: the tests' SDK facsimile
(dart_test.bzl's SDK_FACSIMILE_ATTRS: the cache with the engine's
artifacts, the pub cache, the tool Bazel compiled behind bin/flutter, the
programs a build runs first on PATH), the project's directory in it as the
working directory, and the commands given, one after another -- `flutter`
and `dart` are the facsimile's, by name. The test passes when every command
exits with 0.

The tool runs in the project where it lies in the facsimile, at its
repository path, as dev/bots runs it in the checkout: a member of the pub
workspace resolves against the workspace's root there, and a path
dependency on the project beside it holds. What the tool writes beside the
project's files (.dart_tool/, build/, a lock) lands in the sandbox's tree
of links, which is the run's own; a file of the sources it rewrites in
place is named in `writable`.

A command is a line of the launcher (bash under `set -euo pipefail`): it
may set a variable for the tool (`FLUTTER_DART_DATA_ASSETS=true flutter
test`) and name Bazel's test environment. `flutter test
--file-reporter=json:$TEST_UNDECLARED_OUTPUTS_DIR/test_results.json` leaves
package:test's JSON reporter where dart_test's launcher leaves it, for
dev/bots' ResultDB reporting of a shard under Bazel (test.dart --bazel).

flutter_tool_test is declared where the tool is, packages/flutter_tools: its
facsimile is made of that package's lists. A run whose files another
package must name -- the framework's test files, which
packages/flutter/test's directories glob -- takes the facsimile from a
target instead: flutter_tool_facsimile declares it once, beside the tool,
and flutter_tool_facsimile_test is a run in it, with the files and the
commands of its own package. Such a test may compare goldens: with
`gold_expectations` its commands run with flutter_goldens' offline
comparator in their environment, as flutter_test's tests do.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//lib:shell.bzl", "shell")
load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "//build_defs/dart:dart_test.bzl",
    "SDK_FACSIMILE_ATTRS",
    "sdk_facsimile_environment",
    "sdk_facsimile_runfiles",
)
load("//build_defs/dart:pub.bzl", "PubPackageConfigInfo")

_OUTPUTS = """# Bazel's directory for the test's undeclared outputs (test.outputs/), which
# a command may name; a directory of the run's own under `bazel run`, which
# gives none.
export TEST_UNDECLARED_OUTPUTS_DIR="${TEST_UNDECLARED_OUTPUTS_DIR:-${TEST_TMPDIR:-$(mktemp -d)}}"
"""

def _flutter_tool_test_impl(ctx):
    if "bin/flutter" not in ctx.attr.sdk_files.values():
        fail("%s: sdk_files should lay the tool at bin/flutter" % ctx.label)

    # The facsimile, then the commands in the project's directory: none
    # replaces the shell, which has the next to run and, with a display, the
    # display to stop.
    environment, _ = sdk_facsimile_environment(ctx)
    launcher = ctx.actions.declare_file(ctx.label.name + ".launcher.sh")
    ctx.actions.write(
        output = launcher,
        content = environment + _OUTPUTS + "cd %s\n" % shell.quote(ctx.attr.project) +
                  "".join([command + "\n" for command in ctx.attr.commands]),
        is_executable = True,
    )
    return [DefaultInfo(executable = launcher, runfiles = sdk_facsimile_runfiles(ctx, []))]

flutter_tool_test = rule(
    implementation = _flutter_tool_test_impl,
    test = True,
    doc = "Commands of the flutter tool run in a project of the repository, from the tests' SDK facsimile: " +
          "a test that passes when each exits with 0.",
    attrs = SDK_FACSIMILE_ATTRS | {
        "project": attr.string(
            mandatory = True,
            doc = "The project's directory, by its repository path (`dev/integration_tests/link_hook`): the " +
                  "commands' working directory. Its files are among `data`.",
        ),
        "commands": attr.string_list(
            mandatory = True,
            allow_empty = False,
            doc = "The commands, run in order, each a line of the launcher's shell (`flutter test " +
                  "--reporter=expanded`, `flutter build linux --debug -v`): `flutter` and `dart` are the " +
                  "facsimile's; `$root` is the facsimile's root, `$TEST_UNDECLARED_OUTPUTS_DIR` Bazel's " +
                  "directory for what a command leaves behind.",
        ),
        "runtime_package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The tool's own package configuration (pub_package_config, runfiles layout), laid at " +
                  "`<this package>/.dart_tool/package_config.json` with its packages: where bin/flutter's " +
                  "launcher reads it when the test is declared in the tool's package " +
                  "(packages/flutter_tools/BUILD.bazel).",
        ),
    },
)

# Gold's response for no test: what a run whose files compare no golden gets
# (flutter_test.bzl's).
_NO_GOLD_EXPECTATIONS = "{\"primary\":{}}"

# Where a test's logs and outputs are found from the repository's root:
# .bazelrc's --symlink_prefix (engine/src/out/bazel-) with `testlogs`, as
# flutter_test.bzl names it.
_TESTLOGS = "engine/src/out/bazel-testlogs"

FlutterToolFacsimileInfo = provider(
    doc = "The flutter tool's SDK facsimile, declared once for runs other packages declare (flutter_tool_facsimile).",
    fields = {
        "environment": "The start of a run's launcher: bash, from its first line to where the run's own lines " +
                       "begin, in the runfiles root (`$root`).",
        "runfiles": "The facsimile's runfiles; a run adds its own files.",
    },
)

def _flutter_tool_facsimile_impl(ctx):
    if "bin/flutter" not in ctx.attr.sdk_files.values():
        fail("%s: sdk_files should lay the tool at bin/flutter" % ctx.label)
    environment, _ = sdk_facsimile_environment(ctx)
    return [FlutterToolFacsimileInfo(
        environment = environment,
        runfiles = sdk_facsimile_runfiles(ctx, []),
    )]

flutter_tool_facsimile = rule(
    implementation = _flutter_tool_facsimile_impl,
    doc = "The tests' SDK facsimile with the flutter tool in it, as flutter_tool_test makes it for itself, for " +
          "runs declared in other packages (flutter_tool_facsimile_test): one target beside the tool, whose " +
          "lists the facsimile is made of.",
    attrs = SDK_FACSIMILE_ATTRS | {
        "runtime_package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The tool's own package configuration, as flutter_tool_test's: laid at this package's " +
                  "`.dart_tool/package_config.json`, where bin/flutter's launcher reads it -- so the target " +
                  "is declared in the tool's package.",
        ),
    },
)

def _flutter_tool_facsimile_test_impl(ctx):
    facsimile = ctx.attr.facsimile[FlutterToolFacsimileInfo]

    # Flutter Gold's expectations, for a run whose files compare goldens (the
    # others get the response for no test, and do not run again when Gold's
    # answer changes): the offline comparator of flutter_goldens decides by
    # the file, in the process the tool starts for a comparison, and writes
    # what Gold does not accept among the test's outputs -- flutter_test.bzl's
    # variables, set the same way.
    # Where no comparison is asked for (a bot's run that is no pull request's
    # presubmit) the run is to make none, as a flutter_test makes none: but
    # it has the network, for pub, and flutter_goldens would then ask Gold
    # about every image as it does on a developer's machine, and fail the
    # run on one the main branch does not hold yet. It skips its comparisons
    # in a LUCI task that has no goldctl, which it knows by the task's
    # variable -- one a test's environment does not inherit from the bot, so
    # the launcher sets it, to a fixed word (the result stays cacheable).
    gold_env = ""
    gold_files = []
    if ctx.file.gold_expectations != None and not ctx.attr._golden_comparisons[BuildSettingInfo].value:
        gold_env = "export SWARMING_TASK_ID=bazel\n"
    elif ctx.file.gold_expectations != None:
        # A file compares goldens if it names the matcher: the run's own
        # files, and the ones its tests import (`gold_sources`).
        sources = ctx.files.data + ctx.files.gold_sources
        expectations = ctx.actions.declare_file(ctx.label.name + ".gold_expectations.json")
        arguments = ctx.actions.args()
        arguments.add(ctx.file.gold_expectations)
        arguments.add(expectations)
        arguments.add_all(sources)
        ctx.actions.run_shell(
            command = "expectations=\"$1\"; out=\"$2\"; shift 2; " +
                      "if [ $# -gt 0 ] && grep -q -s matchesGoldenFile \"$@\"; then cp \"$expectations\" \"$out\"; " +
                      "else echo '%s' > \"$out\"; fi" % _NO_GOLD_EXPECTATIONS,
            arguments = [arguments],
            inputs = sources + [ctx.file.gold_expectations],
            outputs = [expectations],
            mnemonic = "GoldExpectations",
            progress_message = "Gold's expectations for %s" % ctx.label,
        )
        gold_env = (
            "export FLUTTER_GOLD_EXPECTATIONS=\"$root/%s\"\n" % expectations.short_path +
            "export FLUTTER_GOLD_FAILURES=\"$TEST_UNDECLARED_OUTPUTS_DIR/goldens\"\n" +
            "export FLUTTER_GOLD_FAILURES_LOCATION=\"%s\"\n" % paths.join(
                _TESTLOGS,
                ctx.label.package,
                ctx.label.name,
                "test.outputs/goldens",
            )
        )
        if ctx.attr._golden_mismatch[BuildSettingInfo].value == "pass":
            gold_env += "export FLUTTER_GOLD_MISMATCH=pass\n"
        gold_files = [expectations]

    launcher = ctx.actions.declare_file(ctx.label.name + ".launcher.sh")
    ctx.actions.write(
        output = launcher,
        content = facsimile.environment + _OUTPUTS + gold_env + "cd %s\n" % shell.quote(ctx.attr.project) +
                  "".join([command + "\n" for command in ctx.attr.commands]),
        is_executable = True,
    )
    runfiles = ctx.runfiles(files = ctx.files.data + gold_files).merge(facsimile.runfiles)
    for dep in ctx.attr.data:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)
    return [DefaultInfo(executable = launcher, runfiles = runfiles)]

flutter_tool_facsimile_test = rule(
    implementation = _flutter_tool_facsimile_test_impl,
    test = True,
    doc = "Commands of the flutter tool run in a project of the repository, from a facsimile declared " +
          "elsewhere (flutter_tool_facsimile): flutter_tool_test for a package other than the tool's.",
    attrs = {
        "facsimile": attr.label(
            mandatory = True,
            providers = [FlutterToolFacsimileInfo],
            doc = "The SDK facsimile the commands run from (a flutter_tool_facsimile).",
        ),
        "project": attr.string(
            mandatory = True,
            doc = "The project's directory, by its repository path: the commands' working directory.",
        ),
        "commands": attr.string_list(
            mandatory = True,
            allow_empty = False,
            doc = "The commands, run in order, as flutter_tool_test's.",
        ),
        "data": attr.label_list(
            allow_files = True,
            doc = "What this run reads besides the facsimile's files, at its repository path: the test files " +
                  "it names.",
        ),
        "gold_expectations": attr.label(
            allow_single_file = True,
            doc = "Flutter Gold's expectations (@gold_expectations//:expectations.json), for a run whose " +
                  "files compare goldens through flutter_goldens: compared offline, an image Gold does " +
                  "not accept failing the run unless --//build_defs/dart:golden_mismatch=pass; with " +
                  "--no//build_defs/dart:golden_comparisons flutter_goldens skips them.",
        ),
        "gold_sources": attr.label_list(
            allow_files = True,
            doc = "Files the run's tests import, which may compare goldens for them (the test tree's " +
                  "helpers): searched with `data`'s for the call that decides whether the run gets the " +
                  "expectations.",
        ),
        "_golden_comparisons": attr.label(default = "//build_defs/dart:golden_comparisons"),
        "_golden_mismatch": attr.label(default = "//build_defs/dart:golden_mismatch"),
    },
)
