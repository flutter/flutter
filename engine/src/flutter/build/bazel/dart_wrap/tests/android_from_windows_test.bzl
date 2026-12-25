# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of the wrapped Dart build for an Android target on a Windows host, read in the parameters the build is started with.

A Windows machine builds one thing for Android: the gen_snapshot.exe an
application is compiled with there (`archive_win_gen_snapshot`, the Android
builders' Windows builds). GN builds it in Windows toolchains alone and has
no NDK on such a machine; the wrapped build does the same (dart_wrap's
`android_from_windows`). What the tests hold it to is GN's own record of
those builds, read on a Windows CI machine: for 32-bit arm the host's CPU
is x86 and the program is at the build's root; for x64 the host's own, at
the root; for arm64 the host's own, under its toolchain's directory.

The subject is analysed, not built: the tests are a Linux host's, with the
host's OS set as a Windows machine has it.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@host_platform//:host.bzl", "HOST_CPU")

_TOOLCHAINS = "//engine/src/flutter/build/bazel/toolchains:"

# The settings by their full names: the test library reads a name of a
# setting as written in its own repository.
_HOST_OS = str(Label("//engine/src/flutter/build/bazel:host_os_name"))
_RUNTIME_MODE = str(Label("//engine/src/flutter/common:runtime_mode"))

_NDK = "flutter/third_party/android_tools"

def _settings(cpu, mode, windows_host):
    settings = {
        "//command_line_option:compilation_mode": "opt",
        "//command_line_option:platforms": [str(Label(_TOOLCHAINS + "android_%s_%s" % (cpu, mode)))],
        _RUNTIME_MODE: mode,
    }
    if windows_host:
        settings[_HOST_OS] = "win"
    return settings

def _parameters(env):
    """The wrapped build's parameters, or None with a failed assertion."""
    written = [
        action
        for action in analysistest.target_actions(env)
        if action.mnemonic == "FileWrite" and [f for f in action.outputs.to_list() if f.basename.endswith(".params.json")]
    ]
    asserts.equals(env, 1, len(written), "the files of parameters the subject writes")
    if len(written) != 1 or not written[0].content:
        return None
    return json.decode(written[0].content)

def _quoted(value):
    return "\"%s\"" % value

def _from_windows_test_impl(ctx):
    env = analysistest.begin(ctx)
    params = _parameters(env)
    if params == None:
        return analysistest.end(env)
    args = params["gn_args"]

    # GN's arguments for the build: Android and the CPU ...
    asserts.equals(env, _quoted("android"), args.get("target_os"))
    asserts.equals(env, _quoted(ctx.attr.cpu), args.get("target_cpu"))
    asserts.equals(env, _quoted(ctx.attr.cpu), args.get("dart_target_arch"))

    # ... and the host's CPU: x86 for 32-bit arm, with `current_cpu`, as
    # tools/gn writes the two there; the machine's own otherwise, and no
    # `current_cpu`.
    if ctx.attr.cpu == "arm":
        asserts.equals(env, _quoted("x86"), args.get("host_cpu"))
        asserts.equals(env, _quoted("x86"), args.get("current_cpu"))
    else:
        asserts.equals(env, _quoted(HOST_CPU), args.get("host_cpu"))
        asserts.equals(env, None, args.get("current_cpu"))

    # ninja is asked for the host's gen_snapshot alone ...
    asserts.equals(env, "flutter/build/bazel/dart_wrap:host_gen_snapshot", params["ninja_target"])

    # ... which is the build's one product, where GN writes it ...
    asserts.equals(env, [ctx.attr.program], params["outputs"].values())
    asserts.equals(env, ["gen_snapshot_host"], [path.rsplit("/", 1)[-1] for path in params["outputs"]])

    # ... with no library of a toolchain that builds nothing ...
    asserts.equals(env, {}, params["archives"])

    # ... and no NDK among the trees GN reads: a Windows checkout has none.
    asserts.equals(env, [], [entry["path"] for entry in params["tree"] if entry["path"].startswith(_NDK)])
    return analysistest.end(env)

def _with_ndk_test_impl(ctx):
    env = analysistest.begin(ctx)
    params = _parameters(env)
    if params == None:
        return analysistest.end(env)

    # Every other host builds the target's libraries too, against the NDK.
    asserts.equals(env, "flutter/build/bazel/dart_wrap:dart_wrap", params["ninja_target"])
    asserts.true(env, len(params["archives"]) > 0, "no library among the products")
    asserts.true(env, len(params["outputs"]) > 1, "one product: %s" % params["outputs"].values())
    asserts.equals(env, None, params["gn_args"].get("current_cpu"))
    asserts.equals(env, [_NDK], [entry["path"] for entry in params["tree"] if entry["path"].startswith(_NDK)])
    return analysistest.end(env)

_ATTRS = {
    "cpu": attr.string(doc = "GN's name of the Android CPU.", values = ["arm", "arm64", "x64"]),
    "program": attr.string(doc = "Where GN's build directory has the host's gen_snapshot."),
}

_arm_profile_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("arm", "profile", True))
_arm_release_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("arm", "release", True))
_arm64_profile_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("arm64", "profile", True))
_arm64_release_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("arm64", "release", True))
_x64_profile_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("x64", "profile", True))
_x64_release_test = analysistest.make(_from_windows_test_impl, attrs = _ATTRS, config_settings = _settings("x64", "release", True))
_with_ndk_test = analysistest.make(_with_ndk_test_impl, config_settings = _settings("arm", "release", False))

def android_from_windows_test_suite(name, wrapped_build):
    """The tests of the wrapped build for an Android target on a Windows host; a Linux host's.

    Args:
      name: name of the test suite.
      wrapped_build: the wrapped Dart build (dart_wrap's gn_build target).
    """
    linux = ["@platforms//os:linux"]
    under_its_toolchain = "clang_%s/gen_snapshot.exe" % HOST_CPU
    tests = []
    for cpu, mode, rule, program in (
        ("arm", "profile", _arm_profile_test, "gen_snapshot.exe"),
        ("arm", "release", _arm_release_test, "gen_snapshot.exe"),
        ("arm64", "profile", _arm64_profile_test, under_its_toolchain),
        ("arm64", "release", _arm64_release_test, under_its_toolchain),
        ("x64", "profile", _x64_profile_test, "gen_snapshot.exe"),
        ("x64", "release", _x64_release_test, "gen_snapshot.exe"),
    ):
        test = "%s_%s_%s" % (name, cpu, mode)
        rule(
            name = test,
            cpu = cpu,
            program = program,
            target_compatible_with = linux,
            target_under_test = wrapped_build,
        )
        tests.append(":" + test)
    _with_ndk_test(
        name = name + "_with_ndk",
        target_compatible_with = linux,
        target_under_test = wrapped_build,
    )
    tests.append(":%s_with_ndk" % name)
    native.test_suite(name = name, tests = tests)
