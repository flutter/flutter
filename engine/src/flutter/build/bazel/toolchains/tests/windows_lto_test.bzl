# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of windows_toolchain.bzl's link-time optimization, read in the command lines of compiles and links: which builds of a Windows target compile with -flto=thin, that a target can be built without, and that the one library GN builds without is."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

# The settings by their full names: the test library reads a name of a
# setting as written in its own repository.
_LTO = str(Label("//engine/src/flutter/build/bazel:lto"))
_THIN_LTO = str(Label("//engine/src/flutter/build/bazel:thin_lto"))
_MODE = "//command_line_option:compilation_mode"
_FEATURES = "//command_line_option:features"

def _lto_arguments(env):
    """The -flto arguments of the target's own compiles and of its links, and how many of each there are.

    A compile counts when its command line is there to read: the subjects
    turn the response files off, and a command line that names one would
    make every assertion below pass on nothing. `unread_compiles` is how
    many compiles have theirs in a response file.
    """
    compiles = 0
    unread_compiles = 0
    links = 0
    of_compiles = []
    of_links = []
    for action in analysistest.target_actions(env):
        # An action that runs no program (a file Bazel writes) has none.
        argv = action.argv or []
        arguments = [argument for argument in argv if argument.startswith("-flto")]
        if action.mnemonic == "CppCompile":
            if "/c" in argv:
                compiles += 1
                of_compiles.extend(arguments)
            else:
                unread_compiles += 1
        elif action.mnemonic == "CppLink" and [a for a in argv if a.startswith("/OUT:")]:
            links += 1
            of_links.extend(arguments)
    return struct(
        compiles = compiles,
        unread_compiles = unread_compiles,
        links = links,
        of_compiles = of_compiles,
        of_links = of_links,
    )

def _with_thin_lto_test_impl(ctx):
    env = analysistest.begin(ctx)
    found = _lto_arguments(env)

    # The subject has a C++ source and a C source: each compile has GN's
    # flag once, and no other of its family.
    asserts.equals(env, 2, found.compiles)
    asserts.equals(env, ["-flto=thin", "-flto=thin"], found.of_compiles)

    # The link has none: lld-link meets bitcode objects and does the rest.
    asserts.equals(env, 1, found.links)
    asserts.equals(env, [], found.of_links)
    return analysistest.end(env)

def _without_lto_test_impl(ctx):
    env = analysistest.begin(ctx)
    found = _lto_arguments(env)
    asserts.equals(env, ctx.attr.compiles, found.compiles)
    asserts.equals(env, ctx.attr.links, found.links)
    asserts.equals(env, [], found.of_compiles)
    asserts.equals(env, [], found.of_links)
    return analysistest.end(env)

def _loader_test_impl(ctx):
    env = analysistest.begin(ctx)
    found = _lto_arguments(env)

    # The library's own sources: each compile's command line is read, and
    # none has the flag every other target of this build compiles with.
    asserts.true(env, found.compiles > 0, "none of the library's compiles was read")
    asserts.equals(env, 0, found.unread_compiles)
    asserts.equals(env, [], found.of_compiles)
    return analysistest.end(env)

_WITHOUT_ATTRS = {
    "compiles": attr.int(doc = "How many compiles the subject has."),
    "links": attr.int(doc = "How many links the subject has; a library's archive is one."),
}

# An optimized build with GN's enable_lto and use_thin_lto: tools/gn's
# --thin-lto as the profile and release builders pass it.
_THIN = {_MODE: "opt", _LTO: True, _THIN_LTO: True}

_with_thin_lto_test = analysistest.make(_with_thin_lto_test_impl, config_settings = _THIN)

# The same build of a target that turns the feature off.
_opted_out_test = analysistest.make(_without_lto_test_impl, attrs = _WITHOUT_ATTRS, config_settings = _THIN)

# The same build of the Khronos Vulkan loader's DLL, GN's one library
# without the flag: BUILDCONFIG.gn's shared_library template takes the
# config off it by label (lld-link can hang writing the PDB of its
# ThinLTO build), and tools/gn_to_bazel, which writes the loader's build
# file from GN's, turns the feature off for the library it names. The
# library is not this package's, so the response files are turned off for
# the build that reads it.
_loader_test = analysistest.make(
    _loader_test_impl,
    config_settings = {_MODE: "opt", _LTO: True, _THIN_LTO: True, _FEATURES: ["-compiler_param_file"]},
)

# LTO without its thin form: nothing on Windows.
_full_lto_test = analysistest.make(
    _without_lto_test_impl,
    attrs = _WITHOUT_ATTRS,
    config_settings = {_MODE: "opt", _LTO: True, _THIN_LTO: False},
)

# --no-lto on top of --thin-lto, which is every presubmit's build: the thin
# form says nothing without LTO.
_no_lto_test = analysistest.make(
    _without_lto_test_impl,
    attrs = _WITHOUT_ATTRS,
    config_settings = {_MODE: "opt", _LTO: False, _THIN_LTO: True},
)

# An unoptimized build, where tools/gn turns LTO off whatever was asked.
_unoptimized_test = analysistest.make(
    _without_lto_test_impl,
    attrs = _WITHOUT_ATTRS,
    config_settings = {_MODE: "dbg", _LTO: True, _THIN_LTO: True},
)

def windows_lto_test_suite(name, program, opted_out, loader):
    """The tests of the Windows toolchain's ThinLTO; a Windows target's.

    Args:
      name: name of the test suite.
      program: a program of one C++ source and one C source, its compiles'
        and its link's arguments on their command lines.
      opted_out: a library of one source with `features = ["-win_thin_lto"]`,
        its compile's arguments on its command line.
      loader: the Khronos Vulkan loader's shared library, which GN compiles
        without the flag.
    """
    windows = ["@platforms//os:windows"]
    _with_thin_lto_test(
        name = name + "_with_thin_lto",
        target_compatible_with = windows,
        target_under_test = program,
    )
    _opted_out_test(
        name = name + "_opted_out",
        compiles = 1,
        links = 1,
        target_compatible_with = windows,
        target_under_test = opted_out,
    )
    _loader_test(
        name = name + "_loader",
        target_compatible_with = windows,
        target_under_test = loader,
    )
    tests = [":%s_with_thin_lto" % name, ":%s_opted_out" % name, ":%s_loader" % name]
    for kind, rule in (
        ("full_lto", _full_lto_test),
        ("no_lto", _no_lto_test),
        ("unoptimized", _unoptimized_test),
    ):
        test = "%s_%s" % (name, kind)
        rule(
            name = test,
            compiles = 2,
            links = 1,
            target_compatible_with = windows,
            target_under_test = program,
        )
        tests.append(":" + test)
    native.test_suite(
        name = name,
        tests = tests,
    )
