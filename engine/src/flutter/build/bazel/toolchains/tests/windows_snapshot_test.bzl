# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Tests of a Windows snapshot library, read in command lines: the object that flutter_snapshot.bzl's aot_assembly_object makes of an assembly, with GN's command, and the DLL's link, which has /NOENTRY and none of the delay-load flags windows_toolchain.bzl gives every other link."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

_MODE = "//command_line_option:compilation_mode"
_FEATURES = "//command_line_option:features"

# The setting by its full name: the test library reads a name of a setting
# as written in its own repository.
_RUNTIME_MODE = str(Label("//engine/src/flutter/common:runtime_mode"))

# //build/config/win:delay_loads' flags in GN's order, and :console's, the
# config that follows it among BUILDCONFIG.gn's _windows_linker_configs.
_DELAY_LOADS = [
    "/DELAYLOAD:dbghelp.dll",
    "/DELAYLOAD:dwmapi.dll",
    "/DELAYLOAD:shell32.dll",
    "/DELAYLOAD:uxtheme.dll",
]

_CONSOLE = "/SUBSYSTEM:CONSOLE,10.0"

def _basename(path):
    return path.rsplit("/", 1)[-1]

def _link_arguments(env):
    """The command line of the target's one link, or None with a failed assertion.

    A link counts when its arguments are there to read: the tests turn the
    links' response files off, and a command line that names one would make
    the assertions about a missing flag pass on nothing.
    """
    links = [
        action.argv
        for action in analysistest.target_actions(env)
        if action.mnemonic == "CppLink" and action.argv and [a for a in action.argv if a.startswith("/OUT:")]
    ]
    asserts.equals(env, 1, len(links), "the target's links with their arguments on the command line")
    return links[0] if len(links) == 1 else None

def _delay_loads(argv):
    return [argument for argument in argv if argument.upper().startswith("/DELAYLOAD")]

def _object_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [action for action in analysistest.target_actions(env) if action.mnemonic == "AotAssemblyObject"]
    asserts.equals(env, 1, len(actions), "the target's compiles of an assembly")
    if len(actions) != 1:
        return analysistest.end(env)
    action = actions[0]
    objects = [file.path for file in action.outputs.to_list()]
    assemblies = [file.path for file in action.inputs.to_list() if file.path.endswith(".S")]
    asserts.equals(env, [ctx.attr.object], [_basename(path) for path in objects])
    asserts.equals(env, 1, len(assemblies), "the assemblies among the inputs")
    if len(objects) != 1 or len(assemblies) != 1:
        return analysistest.end(env)
    asserts.true(
        env,
        assemblies[0].endswith("/" + ctx.attr.assembly),
        "the assembly is %s, not %s" % (assemblies[0], ctx.attr.assembly),
    )

    # The toolchain's compiler, under its GNU name (windows_toolchain.bzl) ...
    asserts.true(
        env,
        _basename(action.argv[0]) in ("clang", "clang.exe"),
        "the program is " + action.argv[0],
    )

    # ... and GN's command after the driver mode: the triple of the one CPU
    # the Windows toolchains build for, `/c`, the object, the assembly. No
    # flag of a compile of the build, and no response file.
    asserts.equals(
        env,
        ["--driver-mode=cl", "--target=x86_64-pc-windows-msvc", "/c", "/Fo" + objects[0], assemblies[0]],
        action.argv[1:],
    )
    return analysistest.end(env)

def _ordinary_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    argv = _link_arguments(env)
    if argv == None:
        return analysistest.end(env)

    # GN's four flags, once each and in its order, and the subsystem right
    # after them, as GN's link line has the two configs.
    asserts.equals(env, _DELAY_LOADS, _delay_loads(argv))
    if _DELAY_LOADS[0] in argv:
        first = argv.index(_DELAY_LOADS[0])
        asserts.equals(env, _DELAY_LOADS + [_CONSOLE], argv[first:first + len(_DELAY_LOADS) + 1])
    return analysistest.end(env)

def _library_test_impl(ctx):
    env = analysistest.begin(ctx)
    argv = _link_arguments(env)
    if argv == None:
        return analysistest.end(env)

    # No delay-load flag: lld-link would pull in the helper, which needs the
    # C runtime and kernel32, and the DLL links neither.
    asserts.equals(env, [], _delay_loads(argv))

    # A DLL without an entry point; and what GN's other configs give every
    # link stays, the delay-load helper's library among the system
    # libraries included (it is another config's, and GN's link has it).
    for argument in ("/DLL", "/NOENTRY", _CONSOLE, "delayimp.lib"):
        asserts.true(env, argument in argv, "the link has no " + argument)

    # The object alone.
    asserts.equals(env, [ctx.attr.object], [_basename(a) for a in argv if a.endswith(".obj")])

    # The PDB's name as the DLL holds it: GN's name of the file, no directory.
    asserts.equals(env, ["/PDBALTPATH:" + ctx.attr.pdb], [a for a in argv if a.startswith("/PDBALTPATH:")])
    return analysistest.end(env)

_OBJECT_ATTRS = {
    "assembly": attr.string(doc = "The assembly's path from its package."),
    "object": attr.string(doc = "The object's file name."),
}

_LIBRARY_ATTRS = {
    "object": attr.string(doc = "The file name of the link's one object."),
    "pdb": attr.string(doc = "The PDB's name as the DLL is to hold it."),
}

# Every link read here has its arguments on the command line.
_READ = {_FEATURES: ["-linker_param_file"]}

# The VM service's library is a profile build's: optimized, in the profile
# runtime mode (the builders' --runtime-mode profile).
_PROFILE = {_MODE: "opt", _RUNTIME_MODE: "profile"}

_object_test = analysistest.make(_object_test_impl, attrs = _OBJECT_ATTRS)

_ordinary_link_test = analysistest.make(_ordinary_link_test_impl, config_settings = _READ)

_library_test = analysistest.make(_library_test_impl, attrs = _LIBRARY_ATTRS, config_settings = _READ)

_profile_object_test = analysistest.make(_object_test_impl, attrs = _OBJECT_ATTRS, config_settings = _PROFILE)

_profile_library_test = analysistest.make(
    _library_test_impl,
    attrs = _LIBRARY_ATTRS,
    config_settings = _PROFILE | _READ,
)

def windows_snapshot_test_suite(name, object, library, program, vmservice_object, vmservice_library):
    """The tests of a Windows snapshot library's object and link; a Windows target's.

    Args:
      name: name of the test suite.
      object: an aot_assembly_object over windows_snapshot_data.S, writing
        windows_snapshot_data.obj.
      library: a DLL of that object alone, linked as the VM service's
        snapshot library is: /NOENTRY, the toolchain's `delay_loads`
        feature off, its PDB named windows_snapshot_library.dll.pdb.
      program: a program linked as every other Windows binary is.
      vmservice_object: the VM service's snapshot object (shell/vmservice).
      vmservice_library: the VM service's snapshot library.
    """
    windows = ["@platforms//os:windows"]
    _object_test(
        name = name + "_object",
        assembly = "windows_snapshot_data.S",
        object = "windows_snapshot_data.obj",
        target_compatible_with = windows,
        target_under_test = object,
    )
    _ordinary_link_test(
        name = name + "_ordinary_link",
        target_compatible_with = windows,
        target_under_test = program,
    )
    _library_test(
        name = name + "_library",
        object = "windows_snapshot_data.obj",
        pdb = "windows_snapshot_library.dll.pdb",
        target_compatible_with = windows,
        target_under_test = library,
    )
    _profile_object_test(
        name = name + "_vmservice_object",
        assembly = "win/snapshot_assembly.S",
        object = "vmservice_snapshot.obj",
        target_compatible_with = windows,
        target_under_test = vmservice_object,
    )
    _profile_library_test(
        name = name + "_vmservice_library",
        object = "vmservice_snapshot.obj",
        pdb = "libvmservice_snapshot.dll.pdb",
        target_compatible_with = windows,
        target_under_test = vmservice_library,
    )
    native.test_suite(
        name = name,
        tests = [
            ":%s_%s" % (name, kind)
            for kind in ("object", "ordinary_link", "library", "vmservice_object", "vmservice_library")
        ],
    )
