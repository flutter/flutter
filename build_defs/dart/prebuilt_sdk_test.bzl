# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of prebuilt_sdk.bzl: the SDK's dart among its files, a Linux or Mac host's and a Windows host's."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":prebuilt_sdk.bzl", "sdk_dart")

def _file(path):
    directory, _, name = path.rpartition("/")
    return struct(basename = name, dirname = directory, path = path)

def _sdk_dart_test_impl(ctx):
    env = unittest.begin(ctx)

    # A Linux or a Mac host's SDK: bin/dart, among the VM it runs, the AOT
    # runtime, a snapshot and a library that have its name, and the rest.
    dart = _file("external/dart_sdk/bin/dart")
    sdk = [
        _file("external/dart_sdk/bin/dartaotruntime"),
        dart,
        _file("external/dart_sdk/bin/dartvm"),
        _file("external/dart_sdk/bin/snapshots/dart"),
        _file("external/dart_sdk/lib/dart"),
        _file("external/dart_sdk/version"),
    ]
    asserts.equals(env, dart, sdk_dart(sdk))
    asserts.equals(env, dart, sdk_dart(reversed(sdk)))

    # A Windows host's: the program has the host's ending.
    windows = _file("external/dart_sdk/bin/dart.exe")
    asserts.equals(
        env,
        windows,
        sdk_dart([
            _file("external/dart_sdk/bin/dartaotruntime.exe"),
            windows,
            _file("external/dart_sdk/bin/dartvm.exe"),
            _file("external/dart_sdk/lib/_internal/libraries.json"),
        ]),
    )

    # None, or two: no SDK a rule can run.
    asserts.equals(env, None, sdk_dart([_file("external/dart_sdk/bin/dartaotruntime")]))
    asserts.equals(env, None, sdk_dart([]))
    asserts.equals(env, None, sdk_dart([dart, windows]))
    return unittest.end(env)

_sdk_dart_test = unittest.make(_sdk_dart_test_impl)

def prebuilt_sdk_test_suite(name):
    """The unit tests of prebuilt_sdk.bzl.

    Args:
      name: name of the test suite.
    """
    unittest.suite(
        name,
        _sdk_dart_test,
    )
