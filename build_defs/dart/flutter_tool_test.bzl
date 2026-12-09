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
"""

load("@bazel_skylib//lib:shell.bzl", "shell")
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
