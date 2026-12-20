# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of windows_resource.bzl: the two programs' arguments, and llvm-rc among a package's files."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":windows_resource.bzl", "compile_arguments", "preprocess_arguments", "resource_compiler")

_SCRIPT = "external/swiftshader/src/Vulkan/Vulkan.rc"
_PREPROCESSED = "bazel-out/x64_windows-dbg/bin/external/swiftshader/src/Vulkan/swiftshader_libvulkan_Vulkan_res.preprocessed.rc"
_RESOURCE = "bazel-out/x64_windows-dbg/bin/external/swiftshader/src/Vulkan/swiftshader_libvulkan_Vulkan_res.res"

def _arguments_test_impl(ctx):
    env = unittest.begin(ctx)

    # The preprocessor's own, after the toolchain's flags: `_WIN64`
    # undefined, as Microsoft's resource compiler is described to have it;
    # a preprocessor's run alone, into the named file; the script read as
    # C, last.
    asserts.equals(
        env,
        ["/U_WIN64", "/P", "/Fi" + _PREPROCESSED, "/TC", _SCRIPT],
        preprocess_arguments(_SCRIPT, _PREPROCESSED),
    )

    # llvm-rc's: no preprocessor of its own; options with a dash; the file
    # after `--`, so that a path that begins with a slash is no option.
    asserts.equals(
        env,
        ["-no-preprocess", "-FO", _RESOURCE, "--", _PREPROCESSED],
        compile_arguments(_PREPROCESSED, _RESOURCE),
    )
    asserts.equals(
        env,
        ["-no-preprocess", "-FO", "/tmp/out/a.res", "--", "/tmp/out/a.preprocessed.rc"],
        compile_arguments("/tmp/out/a.preprocessed.rc", "/tmp/out/a.res"),
    )
    return unittest.end(env)

_arguments_test = unittest.make(_arguments_test_impl)

def _file(path):
    return struct(basename = path.rsplit("/", 1)[-1], path = path)

def _resource_compiler_test_impl(ctx):
    env = unittest.begin(ctx)

    # The Linux package's group: the program, a link to the multicall
    # binary, and that binary. The program is the one to run: the binary
    # is told what it is by the name it is run under.
    program = _file("external/clang/bin/llvm-rc")
    linux = [program, _file("external/clang/bin/llvm")]
    asserts.equals(env, program, resource_compiler(linux))
    asserts.equals(env, program, resource_compiler(reversed(linux)))

    # The Windows package's: the program alone.
    windows = _file("external/clang_windows/bin/llvm-rc.exe")
    asserts.equals(env, windows, resource_compiler([windows]))

    # A package without the program (a Mac's may be), and the group of a
    # host that builds nothing for Windows: none. Its neighbours are not it.
    asserts.equals(env, None, resource_compiler([_file("external/clang/bin/llvm")]))
    asserts.equals(env, None, resource_compiler([]))
    asserts.equals(
        env,
        None,
        resource_compiler([_file("bin/llvm-readobj"), _file("bin/llvm-windres"), _file("bin/llvm-rc.exe.manifest")]),
    )

    # Two programs: the group does not say which one builds, and neither
    # is taken.
    asserts.equals(env, None, resource_compiler([program, windows]))
    return unittest.end(env)

_resource_compiler_test = unittest.make(_resource_compiler_test_impl)

def windows_resource_test_suite(name):
    """The unit tests of windows_resource.bzl.

    Args:
      name: name of the test suite.
    """
    unittest.suite(
        name,
        _arguments_test,
        _resource_compiler_test,
    )
