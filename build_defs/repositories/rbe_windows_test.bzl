# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of rbe_windows.bzl: the workers' properties read from a configuration, and the files."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":rbe_windows.bzl", "platform_properties", "workers_files")

# A configuration as rewrapper reads one: made-up values, Windows' line ends.
_CFG = "\r\n".join([
    "platform=container-image=docker://registry.example/windows@sha256:0123,OSFamily=Windows",
    "server_address=pipe://reproxy.pipe",
    "exec_strategy=remote",
    "",
])

_PROPERTIES = {
    "container-image": "docker://registry.example/windows@sha256:0123",
    "OSFamily": "Windows",
}

def _properties_test_impl(ctx):
    env = unittest.begin(ctx)

    # The line's properties, in its order; a value keeps what follows its
    # first `=`.
    asserts.equals(env, _PROPERTIES, platform_properties(_CFG))
    asserts.equals(env, ["container-image", "OSFamily"], platform_properties(_CFG).keys())
    asserts.equals(env, {"a": "b=c"}, platform_properties("x=1\nplatform=a=b=c\n"))

    # Spaces around a name or a value are not theirs; an item without `=`
    # or without a name is none.
    asserts.equals(env, {"a": "1", "b": "2"}, platform_properties("platform= a = 1 ,b=2,,c,=3 \n"))

    # The first such line is the one; a line that only mentions the word is
    # not one.
    asserts.equals(env, {"a": "1"}, platform_properties("platform=a=1\nplatform=b=2\n"))
    asserts.equals(env, {}, platform_properties("# platform=a=1\nlabels=platform=a\n"))
    asserts.equals(env, {}, platform_properties("platform=\n"))
    asserts.equals(env, {}, platform_properties(""))
    return unittest.end(env)

_properties_test = unittest.make(_properties_test_impl)

def _files_test_impl(ctx):
    env = unittest.begin(ctx)

    # With properties: a platform of Windows on x64 that has them, and no
    # other file.
    files = workers_files(_PROPERTIES)
    asserts.equals(env, ["BUILD.bazel"], files.keys())
    build = files["BUILD.bazel"]
    asserts.true(env, "\nplatform(\n    name = \"workers\",\n" in build, build)
    asserts.true(env, "\"@platforms//os:windows\"" in build, build)
    asserts.true(env, "\"@platforms//cpu:x86_64\"" in build, build)
    asserts.true(
        env,
        ("    exec_properties = {\"container-image\": \"docker://registry.example/windows@sha256:0123\", " +
         "\"OSFamily\": \"Windows\"},\n") in build,
        build,
    )

    # Without: the same target's name on a rule that fails with the reason,
    # and that rule's file.
    files = workers_files({})
    asserts.equals(env, ["BUILD.bazel", "unavailable.bzl"], files.keys())
    asserts.true(env, "\nunavailable(name = \"workers\")\n" in files["BUILD.bazel"], files["BUILD.bazel"])
    asserts.false(env, "platform(" in files["BUILD.bazel"], files["BUILD.bazel"])
    rule = files["unavailable.bzl"]
    asserts.true(env, "    fail(\"this checkout does not name the Windows workers" in rule, rule)
    asserts.true(env, "engine/src/flutter/build/rbe/rewrapper-windows-x64.cfg" in rule, rule)
    asserts.true(env, "\nunavailable = rule(implementation = _unavailable_impl)\n" in rule, rule)
    return unittest.end(env)

_files_test = unittest.make(_files_test_impl)

def rbe_windows_test_suite(name):
    """The suite of this file's tests.

    Args:
      name: The suite's name.
    """
    unittest.suite(name, _properties_test, _files_test)
