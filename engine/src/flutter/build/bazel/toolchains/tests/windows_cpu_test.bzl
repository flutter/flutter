# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of what windows_toolchain.bzl's two CPUs differ in, read in the command lines of a program's compiles, of its assembly and of its link.

GN has a toolchain for each CPU of a Windows build
(//build/toolchain/win:clang_x64 and :clang_arm64) and four differences
between them (windows_toolchain.bzl's `_GN_CPUS`): the compiler's flag for
the CPU, the linker's machine, the two flags of a link that is not
optimized, and the assembler -- clang-cl for arm64, with the `compiler`
config's own flags and the target's defines, where x64 has none here.

The subjects are read, not built, through the cross toolchains, which are
the same configuration with a Linux host's compiler: the tests are a Linux
host's, where the rules' tests run on every change.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_TOOLCHAINS = "//engine/src/flutter/build/bazel/toolchains:"

# GN's flag for the CPU (//build/config/compiler:compiler) and its machine
# (//build/config/win:sdk_link).
_CPU_FLAGS = {
    "arm64": "--target=arm64-windows",
    "x64": "-m64",
}
_MACHINES = {
    "arm64": "/MACHINE:ARM64",
    "x64": "/MACHINE:X64",
}

# //build/config/compiler:compiler's own cflags, which are its asmflags
# where clang-cl assembles: all an assembly has of the flags, in GN's order.
def _assembly_flags(cpu):
    return ["/GS", "/FS", "/guard:cf", _CPU_FLAGS[cpu], "-fcolor-diagnostics"]

# What a compile has and GN's `asm` tool has not: the runtime library, the
# debug information, the language's flags, /nologo -- and every warning
# flag, which the test reads by its first letters.
_COMPILE_ONLY_FLAGS = ["/MT", "/MTd", "/Z7", "/std:c++20", "/GR-", "/nologo"]

def _settings(cpu, mode):
    return {
        "//command_line_option:compilation_mode": mode,
        "//command_line_option:extra_toolchains": [str(Label(_TOOLCHAINS + "windows_%s_clang_cross_toolchain" % cpu))],
        # The Linux host's --force_pic, which the Windows toolchain refuses
        # (the root .bazelrc's windows_cross).
        "//command_line_option:force_pic": False,
        "//command_line_option:platforms": [str(Label(_TOOLCHAINS + "windows_" + cpu))],
    }

def _command_lines(env):
    """The command lines of the subject's compiles, assemblies and links.

    A compile or an assembly counts when its command line is there to read
    (the subjects turn the response files off); `unread` is how many are
    not. An assembly is the compile of a source whose name ends in .S.
    """
    compiles = []
    assemblies = []
    links = []
    unread = 0
    for action in analysistest.target_actions(env):
        # An action that runs no program (a file Bazel writes) has none.
        argv = action.argv or []
        if action.mnemonic == "CppCompile":
            if "/c" not in argv or argv.index("/c") + 1 >= len(argv):
                unread += 1
            elif argv[argv.index("/c") + 1].endswith(".S"):
                assemblies.append(argv)
            else:
                compiles.append(argv)
        elif action.mnemonic == "CppLink" and [a for a in argv if a.startswith("/OUT:")]:
            links.append(argv)
    return struct(compiles = compiles, assemblies = assemblies, links = links, unread = unread)

def _position(argv, flags):
    """Where `flags` stand in `argv` one after the other, or -1."""
    for start in range(len(argv) - len(flags) + 1):
        if argv[start:start + len(flags)] == flags:
            return start
    return -1

def _cpu_test_impl(ctx):
    env = analysistest.begin(ctx)
    cpu = ctx.attr.cpu
    other = "x64" if cpu == "arm64" else "arm64"
    found = _command_lines(env)
    asserts.equals(env, 0, found.unread)

    # The subject has a C++ source and a C source: each compile names the
    # CPU GN's way, once, and not the other CPU's way.
    asserts.equals(env, 2, len(found.compiles))
    for argv in found.compiles:
        asserts.equals(env, [_CPU_FLAGS[cpu]], [a for a in argv if a in _CPU_FLAGS.values()])

    # The assembly, which an arm64 build alone has: clang-cl under its GNU
    # name, the toolchain's and the mode's defines, of the flags the
    # `compiler` config's own in GN's order, and nothing else of a
    # compile's.
    asserts.equals(env, ctx.attr.assemblies, len(found.assemblies))
    for argv in found.assemblies:
        asserts.true(env, "--driver-mode=cl" in argv, "the assembly is not clang-cl's")
        asserts.true(env, _position(argv, _assembly_flags(cpu)) >= 0, "the assembly's flags are not GN's asmflags: %s" % argv)
        asserts.true(env, "-DUNICODE" in argv, "the assembly lacks the toolchain's defines")
        asserts.equals(env, ctx.attr.optimized, "-DNDEBUG" in argv)
        asserts.equals(env, not ctx.attr.optimized, "-D_DEBUG" in argv)
        asserts.equals(env, [], [flag for flag in _COMPILE_ONLY_FLAGS if flag in argv])
        asserts.equals(env, [], [a for a in argv if a.startswith(("-W", "/W", "/wd"))])
        asserts.equals(env, 1, len([a for a in argv if a.startswith("/Fo")]))

    # The link: the machine; and an x64 link that is not optimized is
    # incremental and without address space layout randomization, where
    # every other is neither.
    asserts.equals(env, 1, len(found.links))
    link = found.links[0]
    debug_link = cpu == "x64" and not ctx.attr.optimized
    asserts.true(env, _MACHINES[cpu] in link, "the link is not for %s" % cpu)
    asserts.false(env, _MACHINES[other] in link, "the link is for %s" % other)
    asserts.equals(env, debug_link, "/INCREMENTAL" in link)
    asserts.equals(env, not debug_link, "/INCREMENTAL:NO" in link)
    asserts.equals(env, debug_link, "/DYNAMICBASE:NO" in link)
    asserts.equals(env, not debug_link, "/DYNAMICBASE" in link)
    return analysistest.end(env)

_ATTRS = {
    "assemblies": attr.int(doc = "How many assemblies the subject has."),
    "cpu": attr.string(doc = "GN's name of the CPU the test builds for.", values = ["arm64", "x64"]),
    "optimized": attr.bool(doc = "Whether the test's build is optimized (-c opt)."),
}

_x64_dbg_test = analysistest.make(_cpu_test_impl, attrs = _ATTRS, config_settings = _settings("x64", "dbg"))
_x64_opt_test = analysistest.make(_cpu_test_impl, attrs = _ATTRS, config_settings = _settings("x64", "opt"))
_arm64_dbg_test = analysistest.make(_cpu_test_impl, attrs = _ATTRS, config_settings = _settings("arm64", "dbg"))
_arm64_opt_test = analysistest.make(_cpu_test_impl, attrs = _ATTRS, config_settings = _settings("arm64", "opt"))

def windows_cpu_test_suite(name, program, arm64_program):
    """The tests of the Windows toolchains' two CPUs; a Linux host's.

    Args:
      name: name of the test suite.
      program: a program of one C++ source and one C source, its compiles'
        and its link's arguments on their command lines.
      arm64_program: the same with an assembly (a `.S` source) besides,
        for arm64 alone.
    """
    linux = ["@platforms//os:linux"]
    tests = []
    for cpu, mode, rule, subject, assemblies in (
        ("x64", "dbg", _x64_dbg_test, program, 0),
        ("x64", "opt", _x64_opt_test, program, 0),
        ("arm64", "dbg", _arm64_dbg_test, arm64_program, 1),
        ("arm64", "opt", _arm64_opt_test, arm64_program, 1),
    ):
        test = "%s_%s_%s" % (name, cpu, mode)
        rule(
            name = test,
            assemblies = assemblies,
            cpu = cpu,
            optimized = mode == "opt",
            target_compatible_with = linux,
            target_under_test = subject,
        )
        tests.append(":" + test)
    native.test_suite(name = name, tests = tests)
