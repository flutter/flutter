# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit test of flutter_snapshot.bzl: the command that makes an object of a Windows snapshot's assembly."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":flutter_snapshot.bzl", "assembly_object_arguments")

_ASSEMBLY = "bazel-out/windows_x64_profile-opt/bin/engine/src/flutter/shell/vmservice/win/snapshot_assembly.S"
_OBJECT = "bazel-out/windows_x64_profile-opt/bin/engine/src/flutter/shell/vmservice/vmservice_snapshot.obj"

def _arguments_test_impl(ctx):
    env = unittest.begin(ctx)

    # GN's command word for word (flutter_snapshot.gni: clang-cl with
    # `--target=$target_arch`, `/c`, `/Fo` and the object, the assembly),
    # after the driver mode by which the toolchain's compiler is clang-cl.
    # Nothing else: no flag of the build's compiles.
    asserts.equals(
        env,
        ["--driver-mode=cl", "--target=x86_64-pc-windows-msvc", "/c", "/Fo" + _OBJECT, _ASSEMBLY],
        assembly_object_arguments("x86_64-pc-windows-msvc", _ASSEMBLY, _OBJECT),
    )

    # The triple is the toolchain's, whichever CPU it builds for.
    asserts.equals(
        env,
        ["--driver-mode=cl", "--target=aarch64-pc-windows-msvc", "/c", "/Foa.obj", "a.S"],
        assembly_object_arguments("aarch64-pc-windows-msvc", "a.S", "a.obj"),
    )
    return unittest.end(env)

_arguments_test = unittest.make(_arguments_test_impl)

def flutter_snapshot_test_suite(name):
    """The unit tests of flutter_snapshot.bzl.

    Args:
      name: name of the test suite.
    """
    unittest.suite(
        name,
        _arguments_test,
    )
