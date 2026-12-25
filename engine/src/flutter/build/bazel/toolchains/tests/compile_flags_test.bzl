# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of cc_toolchain_config.bzl, read in the command lines of real compiles: how a compile asks for its dependency file, and which of its include directories are system directories."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_LINUX = ["@platforms//os:linux"]
_MACOS = ["@platforms//os:macos"]

# The engine's libc++ configuration directory: files of the main repository.
_LIBCXX_CONFIG = "engine/src/flutter/build/secondary/flutter/third_party/libcxx/config"

def _compiles(env):
    """The command lines of the target's own compiles, by the source's extension."""
    compiles = {}
    for action in analysistest.target_actions(env):
        if action.mnemonic != "CppCompile" or "-c" not in action.argv:
            continue
        source = action.argv[action.argv.index("-c") + 1]
        compiles[source.rsplit(".", 1)[-1]] = action.argv
    return compiles

def _system_directories(argv):
    return [argument[len("-isystem"):] for argument in argv if argument.startswith("-isystem")]

def _dependency_file_test_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = _compiles(env)

    # The subject has a C++ source and a C source.
    asserts.equals(env, ["c", "cc"], sorted(compiles.keys()))
    for argv in compiles.values():
        # GN's flag and no other of its family: the file names no header
        # that was found through a system directory.
        requests = [argument for argument in argv if argument in ("-M", "-MM", "-MD", "-MMD")]
        asserts.equals(env, ["-MMD"], requests)
        if requests == ["-MMD"]:
            asserts.equals(env, "-MF", argv[argv.index("-MMD") + 1])
    return analysistest.end(env)

_dependency_file_test = analysistest.make(_dependency_file_test_impl)

def _standard_library_test_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = _compiles(env)
    cxx = compiles.get("cc", [])

    # libc++abi's and libc++'s trees are system directories, and nothing
    # else is: a directory may be one only if its headers are among the
    # toolchain's files.
    trees = ("libcxxabi/include", "libcxx/include")
    system = _system_directories(cxx)
    asserts.equals(env, 2, len(system))
    asserts.equals(
        env,
        list(trees),
        [tree for directory in system for tree in trees if directory.endswith(tree)],
    )

    # They are not -I directories besides. The configuration directory is:
    # the compiler looks there first, and its <format> and <version> go on
    # to libc++'s.
    asserts.equals(
        env,
        ["-I" + _LIBCXX_CONFIG],
        [argument for argument in cxx if argument.startswith("-I") and "libcxx" in argument],
    )
    asserts.true(env, "-nostdinc++" in cxx, "-nostdinc++ in the C++ compile")

    # A C compile has none of it: no directory of the library's by either
    # flag (Bazel's own -iquote of the library's repository, which the C++
    # runtime that every link takes brings, is no such directory), and no
    # word about the standard C++ directories.
    c = compiles.get("c", [])
    asserts.equals(env, [], _system_directories(c))
    asserts.equals(
        env,
        [],
        [argument for argument in c if argument.startswith(("-I", "-isystem")) and "libcxx" in argument],
    )
    asserts.false(env, "-nostdinc++" in c, "-nostdinc++ in the C compile")
    return analysistest.end(env)

_standard_library_test = analysistest.make(_standard_library_test_impl)

def _pkg_config_test_impl(ctx):
    env = analysistest.begin(ctx)
    argv = _compiles(env).get("c", [])

    # What pkg-config says of gtk against the sysroot: twenty directories,
    # which GN passes with -isystem. Bazel's own additions -- the sysroot
    # repository's root and the output tree's counterparts -- are no
    # sysroot directories.
    sysroot = [
        directory
        for directory in _system_directories(argv)
        if "/usr/" in directory and not directory.startswith("bazel-out/")
    ]
    asserts.equals(env, 20, len(sysroot))
    for name in ("usr/include/gtk-3.0", "usr/include/glib-2.0", "glib-2.0/include", "dbus-1.0/include"):
        asserts.equals(env, 1, len([directory for directory in sysroot if directory.endswith(name)]), name)

    # None of them is an -I directory: a header found through -I inside
    # the sysroot's directory would be written to the dependency file.
    asserts.equals(env, [], [argument for argument in argv if argument.startswith("-I") and "/usr/" in argument])
    return analysistest.end(env)

_pkg_config_test = analysistest.make(_pkg_config_test_impl)

def compile_flags_test_suite(name):
    """The tests of the compiles' flags, each on the hosts that have its subject.

    Args:
      name: name of the test suite.
    """
    tests = []
    for host, compatible, subject in (
        ("linux", _LINUX, ":cc_toolchain_smoke_test"),
        ("macos", _MACOS, ":macos_cc_toolchain_smoke_test"),
    ):
        for kind, rule in (
            ("dependency_file", _dependency_file_test),
            ("standard_library", _standard_library_test),
        ):
            test = "%s_%s_%s" % (name, kind, host)
            rule(
                name = test,
                target_compatible_with = compatible,
                target_under_test = subject,
            )
            tests.append(":" + test)

    _pkg_config_test(
        name = name + "_pkg_config",
        target_compatible_with = _LINUX,
        target_under_test = ":pkg_config_include_subject",
    )
    tests.append(":%s_pkg_config" % name)
    native.test_suite(
        name = name,
        tests = tests,
    )
