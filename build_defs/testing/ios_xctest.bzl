# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""An Xcode project's XCTest run on an iOS simulator against GN's build directory: run_tests.py --type objc.

run_tests.py's --type objc runs the iOS embedding's Objective-C unit tests.
flutter/testing/ios/IosUnitTests is an Xcode project: an app and its test
bundle, whose one source of the tree
(shell/platform/darwin/common/framework/Source/FlutterChannelsTest.m) links
the engine build's XCTest library -- libios_test_flutter.dylib, which holds
the suites of shell/platform/darwin/ios -- OCMock's dylib and
Flutter.framework, and embeds the three; the project reads them out of
`engine/src/out/$FLUTTER_ENGINE`, and its headers out of the checkout
(`../../../..` is engine/src, OCMock's `Source` directory a system header
path). The script creates a simulator (`xcrun simctl create
IosUnitTestsSimulator com.apple.CoreSimulator.SimDeviceType.iPhone-11`),
runs `xcodebuild -sdk iphonesimulator -scheme IosUnitTests
-resultBundlePath <tmp>/ios_embedding -destination id=<simulator> test
FLUTTER_ENGINE=<variant>` in the project's directory, zips the xcresult
bundle into FLUTTER_TEST_OUTPUTS_DIR when the tests fail, and deletes the
simulator.

ios_xctest runs a project the same way, in a writable view of a runfiles
tree shaped like the checkout (checkout_view.bzl): the project's directory a
copy, the tree's files it compiles and includes (`data`) at their paths
beside it, GN's build directory for the mode holding the `engine` targets'
products where GN's build writes them (build_directory.bzl: the dylibs at
the root, Flutter.framework's files under the bundle), and an external
repository's files where a GN checkout has them (`tree`: OCMock's headers
under flutter/third_party/ocmock). The build directory is copied into the
view rather than reached through the runfiles' symlinks: Xcode embeds the
framework and the dylibs into the app by copying them, and code-signs the
copies, which wants the bundle's files to be files, as GN's are. xcodebuild
builds under TEST_TMPDIR (-derivedDataPath; the script leaves Xcode's
default, ~/Library/Developer/Xcode/DerivedData), and the xcresult bundle of
a failed run goes to the test's undeclared outputs, zipped as the script
zips it.

The run is as hermetic as the script's, which is to say not: xcodebuild
and simctl are the machine's Xcode, and the simulator is a device of the
user's CoreSimulator, kept under ~/Library/Developer/CoreSimulator -- the
launcher restores the real home for them (the view's HOME under TEST_TMPDIR
is for the tests that write caches). The macro tags the test local (no
sandbox, no remote execution) and exclusive: the script names its simulator
fixedly and deletes a leaked one of the name before creating its own, and
so does this; two runs at once would take each other's device.

A simulator that cannot be created -- a runtime this Xcode does not have --
fails the test at once, with the runtimes there are. The launcher's own
status is never above 128: `simctl create` exits with 145 then, Bazel's test
wrapper takes such a status for a signal's and sends itself that signal, and
145 is 128 + SIGSTOP on a Mac, where the test then stood still until its
timeout.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load(
    "//build_defs/config:checkout_view.bzl",
    "ENGINE_SRC",
    "build_directory_attrs",
    "build_directory_variant",
    "checkout_view_prologue",
)
load("//build_defs/gn:build_directory.bzl", "build_directory_aspect", "collected_build_directory_entries")

# run_tests.py's simulator: its name and device type (run_objc_tests).
SIMULATOR_NAME = "IosUnitTestsSimulator"
SIMULATOR_DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-11"

def _path_in_repository(file):
    """A file's path within its repository: its short path less the `../<repository>/` of an external one."""
    short_path = file.short_path
    if short_path.startswith("../"):
        return short_path.split("/", 2)[2]
    return short_path

def _shell_quote(word):
    return "'" + word.replace("'", "'\\''") + "'"

def _ios_xctest_impl(ctx):
    package = ctx.label.package
    variant = build_directory_variant(ctx)
    build_directory = paths.join(ENGINE_SRC, "out", variant)
    if (ctx.file.project == None) == (not ctx.attr.build_directory_project):
        fail("%s: one of project (a file of the tree) and build_directory_project (a path under the build directory)" % ctx.label)
    if ctx.file.project != None:
        # A project of the tree: its directory is the view's copy, where
        # xcodebuild runs (it finds the one project there, as the script's
        # cwd lets it).
        project = ctx.file.project
        xcodeproj = paths.dirname(project.short_path)
        directory = paths.dirname(xcodeproj)
        if project.basename != "project.pbxproj" or not xcodeproj.endswith(".xcodeproj"):
            fail("%s: the project %s should be an .xcodeproj's project.pbxproj" % (ctx.label, project.short_path))
        if directory != package and not directory.startswith(package + "/"):
            fail("%s: the project %s should be a file of this package" % (ctx.label, project.short_path))
        project_option = ""
    else:
        # A project the build lays into the build directory (the scenario
        # app's, copied there with App.framework beside it): the build
        # directory is the view's copy, and xcodebuild is told the project.
        directory = build_directory

        # The variable expands at run time; the path is quoted on its own.
        project_option = '-project "$FLUTTER_BUILD_DIRECTORY/"%s ' % _shell_quote(ctx.attr.build_directory_project.strip("/"))

    # GN's build directory of the view: the engine targets' products at
    # their paths under it, each path once.
    symlinks = {}
    placed = {}
    for target in ctx.attr.engine:
        for file, path in collected_build_directory_entries(target):
            if path in placed:
                if placed[path] != file:
                    fail("%s: %s and %s both land as %s of the build directory" % (ctx.label, placed[path].short_path, file.short_path, path))
                continue
            placed[path] = file
            symlinks[paths.join(build_directory, path)] = file
    for target, under in ctx.attr.tree.items():
        for file in target[DefaultInfo].files.to_list():
            symlinks[paths.join(ENGINE_SRC, under.strip("/"), _path_in_repository(file))] = file

    words = [
        "xcodebuild",
        project_option + "-sdk",
        "iphonesimulator",
        "-scheme",
        _shell_quote(ctx.attr.scheme),
        "-derivedDataPath",
        '"$TEST_TMPDIR/derived"',
        "-resultBundlePath",
        '"$result/%s"' % ctx.attr.result_bundle,
        "-destination",
        '"id=$simulator"',
    ] + [_shell_quote(arg) for arg in ctx.attr.xcodebuild_args] + ctx.attr.actions + [
        "FLUTTER_ENGINE=" + _shell_quote(variant),
    ]
    if ctx.file.project != None:
        copy_build_directory = """
# The build directory as files, not the runfiles' symlinks to them: Xcode
# copies the framework and the dylibs into the app and signs the copies.
rm -f "$tree/{engine_src}/out"
mkdir -p "$tree/{engine_src}/out"
cp -RL "$root/{build_directory}" "$FLUTTER_BUILD_DIRECTORY"
""".format(engine_src = ENGINE_SRC, build_directory = build_directory)
    else:
        copy_build_directory = ""

    launcher = ctx.actions.declare_file(ctx.label.name + ".launcher.sh")
    ctx.actions.write(
        output = launcher,
        content = checkout_view_prologue(directory, build_directory) + copy_build_directory + """
chmod -R u+w "$FLUTTER_BUILD_DIRECTORY"
# simctl's devices and xcodebuild's caches are the user's, under the real
# home (the prologue's is under TEST_TMPDIR).
export HOME="$(eval echo "~$(id -un)")"
# The simulator: the rule's device type and runtime unless the environment
# names others (--test_env=IOS_SIMULATOR_DEVICE_TYPE=..., IOS_SIMULATOR_RUNTIME=...;
# an empty runtime is Xcode's default).
device_type="${{IOS_SIMULATOR_DEVICE_TYPE:-{device_type}}}"
runtime="${{IOS_SIMULATOR_RUNTIME-{runtime}}}"
{setup}# A simulator left by a run that was killed, then this run's; deleted at
# exit, as the script deletes its own.
xcrun simctl delete {simulator_name} >/dev/null 2>&1 || true
# simctl's own status must not become the test's. It is 145 for a runtime
# this Xcode lacks; Bazel's test wrapper takes a status above 128 for a
# signal's and sends itself that signal; and 17 is SIGSTOP on a Mac: the
# test would stand still until its timeout.
if ! simulator="$(xcrun simctl create {simulator_name} "$device_type" ${{runtime:+"$runtime"}})"; then
  echo "{label}: no simulator of $device_type${{runtime:+ on $runtime}}. The runtimes of this Xcode:" >&2
  xcrun simctl list runtimes >&2 || true
  echo "--test_env=IOS_SIMULATOR_RUNTIME=... and IOS_SIMULATOR_DEVICE_TYPE=... choose others." >&2
  exit 1
fi
trap 'xcrun simctl delete "$simulator" >/dev/null 2>&1 || true' EXIT
result="$TEST_TMPDIR/result"
mkdir -p "$result"
status=0
{xcodebuild} "$@" || status=$?
if [ "$status" != 0 ] && [ -d "$result/{result_bundle}.xcresult" ] && [ -n "${{TEST_UNDECLARED_OUTPUTS_DIR:-}}" ]; then
  (cd "$result/{result_bundle}.xcresult" && zip -qr "$TEST_UNDECLARED_OUTPUTS_DIR/{result_bundle}.xcresult.zip" .)
fi
# Nor xcodebuild's status, for the same reason.
if [ "$status" -gt 128 ]; then
  echo "{label}: xcodebuild exited with $status" >&2
  status=1
fi
exit "$status"
""".format(
            label = "//%s:%s" % (ctx.label.package, ctx.label.name),
            device_type = ctx.attr.device_type,
            runtime = ctx.attr.runtime,
            setup = "".join([line + "\n" for line in ctx.attr.setup]),
            simulator_name = _shell_quote(ctx.attr.simulator_name),
            xcodebuild = " ".join(words),
            result_bundle = ctx.attr.result_bundle,
        ),
        is_executable = True,
    )

    runfiles = ctx.runfiles(
        files = ([ctx.file.project] if ctx.file.project != None else []) + ctx.files.srcs + ctx.files.data,
        symlinks = symlinks,
    )
    for target in ctx.attr.data + ctx.attr.engine:
        runfiles = runfiles.merge(target[DefaultInfo].default_runfiles)
    return [
        DefaultInfo(executable = launcher, runfiles = runfiles),
        RunEnvironmentInfo(environment = dict(ctx.attr.env)),
    ]

_ios_xctest_test = rule(
    implementation = _ios_xctest_impl,
    test = True,
    doc = "An Xcode project's XCTest run on an iOS simulator, in a writable view of a checkout-shaped runfiles " +
          "tree, against GN's build directory for the mode.",
    attrs = {
        "project": attr.label(
            allow_single_file = True,
            doc = "A project of the tree: its project.pbxproj, a file of this package; the .xcodeproj's directory " +
                  "is xcodebuild's working directory and the view's writable copy.",
        ),
        "build_directory_project": attr.string(
            doc = "A project the build lays into the build directory, as the .xcodeproj's path under it " +
                  "(`ios_scenario_app/Scenarios/Scenarios.xcodeproj`); the build directory is the view's copy.",
        ),
        "scheme": attr.string(
            mandatory = True,
            doc = "The scheme xcodebuild tests.",
        ),
        "actions": attr.string_list(
            default = ["test"],
            doc = "xcodebuild's actions (`clean test` for the scenario app).",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "The project directory's files: every file by default.",
        ),
        "data": attr.label_list(
            allow_files = True,
            doc = "What the project compiles and includes out of the tree.",
        ),
        "engine": attr.label_list(
            aspects = [build_directory_aspect],
            doc = "The engine targets whose products the project reads out of the build directory, each where " +
                  "GN's build writes it (BuildDirectoryInfo over the target's closure; a shared library at the root).",
        ),
        "tree": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "An external repository's files the project reads, mapped to the directory under engine/src " +
                  "where a GN checkout has the repository (`@ocmock//:headers` to flutter/third_party/ocmock); " +
                  "each file goes at its path within the repository under it.",
        ),
        "xcodebuild_args": attr.string_list(
            doc = "Further xcodebuild options, before the actions.",
        ),
        "setup": attr.string_list(
            doc = "Shell commands run before the simulator is created (the scenario app's `defaults write` " +
                  "that lets simulators rotate for its rotation test).",
        ),
        "simulator_name": attr.string(
            default = SIMULATOR_NAME,
            doc = "The simulator's name: run_tests.py's. A leaked one of the name is deleted first.",
        ),
        "device_type": attr.string(
            default = SIMULATOR_DEVICE_TYPE,
            doc = "The simulator's device type: run_tests.py's iPhone 11.",
        ),
        "runtime": attr.string(
            doc = "The simulator's runtime (run_tests.py's --ios-runtime); Xcode's default when empty.",
        ),
        "result_bundle": attr.string(
            default = "ios_embedding",
            doc = "The xcresult bundle's name (run_tests.py's ios_embedding).",
        ),
        "env": attr.string_dict(
            doc = "Further environment variables for the run.",
        ),
        "build_directory_name": attr.string(
            mandatory = True,
            doc = "GN's name for the build directory of this configuration, up to the mode and the simulator " +
                  "(ios_debug, ios_debug_sim): build_directory_attrs().",
        ),
        "build_directory_cpu": attr.string(
            doc = "The CPU suffix of GN's name for the build directory, after _unopt (`_arm64`, or nothing): " +
                  "build_directory_attrs().",
        ),
        "optimized": attr.bool(
            doc = "Whether this is an optimized build; GN's name carries _unopt otherwise: build_directory_attrs().",
        ),
    },
)

def ios_xctest(name, scheme, project = None, srcs = None, size = "large", tags = [], **kwargs):
    """An Xcode project's XCTest run on an iOS simulator, as run_tests.py --type objc runs it.

    Args:
      name: the target's name.
      scheme: the scheme xcodebuild tests.
      project: a project of the tree: its project.pbxproj, a file of this
        package; or none, with `build_directory_project` naming one the
        build lays into the build directory.
      srcs: the project directory's files; every file of the package by
        default, for a project of the tree.
      size: large by default: xcodebuild builds the app and boots a simulator.
      tags: the test's tags; local and exclusive are added (see the file's docstring).
      **kwargs: build_directory_project, actions, data, engine, tree,
        xcodebuild_args, setup, simulator_name, device_type, runtime,
        result_bundle, env, args and the test attributes.
    """
    if srcs == None:
        srcs = native.glob(["**"]) if project != None else []
    _ios_xctest_test(
        name = name,
        project = project,
        scheme = scheme,
        srcs = srcs,
        size = size,
        tags = tags + [t for t in ["local", "exclusive"] if t not in tags],
        **(build_directory_attrs() | kwargs)
    )
