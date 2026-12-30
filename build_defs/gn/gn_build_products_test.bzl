# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of gn_build.bzl's placed_products: where a wrapped build's products sit in GN's build directory."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":gn_build.bzl", "placed_products")

def _own_names_test_impl(ctx):
    env = unittest.begin(ctx)

    # A Linux or Mac host's own build: the build-time tools are the
    # target's programs, and each file is placed once, under its own name.
    asserts.equals(
        env,
        {
            "analyze_snapshot": "analyze_snapshot",
            "bootstrap_compile_platform.exe": "bootstrap_compile_platform.exe",
            "gen_snapshot": "gen_snapshot",
        },
        placed_products({
            "analyze_snapshot": "analyze_snapshot",
            "analyze_snapshot_host": "analyze_snapshot",
            "bootstrap_compile_platform.exe": "bootstrap_compile_platform.exe",
            "gen_snapshot": "gen_snapshot",
            "gen_snapshot_host": "gen_snapshot",
        }),
    )

    # A cross build: the host's tools are under their toolchain's directory,
    # other files than the target's; a product the build does not make has
    # no place.
    asserts.equals(
        env,
        {
            "gen_snapshot": "gen_snapshot",
            "gen_snapshot_host": "clang_x64/gen_snapshot",
        },
        placed_products({
            "analyze_snapshot": "",
            "gen_snapshot": "gen_snapshot",
            "gen_snapshot_host": "clang_x64/gen_snapshot",
        }),
    )
    return unittest.end(env)

_own_names_test = unittest.make(_own_names_test_impl)

def _windows_names_test_impl(ctx):
    env = unittest.begin(ctx)

    # A Windows host's own build: GN's toolchain writes a program with
    # `.exe` and the products keep their names. gen_snapshot.exe is
    # gen_snapshot's own file, and the host's name for it places nothing.
    asserts.equals(
        env,
        {
            "analyze_snapshot": "analyze_snapshot.exe",
            "bootstrap_compile_platform.exe": "bootstrap_compile_platform.exe",
            "gen_snapshot": "gen_snapshot.exe",
        },
        placed_products({
            "analyze_snapshot": "analyze_snapshot.exe",
            "analyze_snapshot_host": "analyze_snapshot.exe",
            "bootstrap_compile_platform.exe": "bootstrap_compile_platform.exe",
            "gen_snapshot": "gen_snapshot.exe",
            "gen_snapshot_host": "gen_snapshot.exe",
        }),
    )

    # The arm64 build there: the host's tools under their toolchain's
    # directory, as in every cross build.
    asserts.equals(
        env,
        {
            "gen_snapshot": "gen_snapshot.exe",
            "gen_snapshot_host": "clang_x64/gen_snapshot.exe",
        },
        placed_products({
            "gen_snapshot": "gen_snapshot.exe",
            "gen_snapshot_host": "clang_x64/gen_snapshot.exe",
        }),
    )

    # An Android target on a Windows host: the host's gen_snapshot.exe is
    # the one product, and nothing else has its place.
    asserts.equals(
        env,
        {"gen_snapshot_host": "gen_snapshot.exe"},
        placed_products({
            "analyze_snapshot": "",
            "gen_snapshot": "",
            "gen_snapshot_host": "gen_snapshot.exe",
        }),
    )
    return unittest.end(env)

_windows_names_test = unittest.make(_windows_names_test_impl)

def gn_build_products_test_suite(name):
    """The unit tests of placed_products.

    Args:
      name: name of the test suite.
    """
    unittest.suite(
        name,
        _own_names_test,
        _windows_names_test,
    )
