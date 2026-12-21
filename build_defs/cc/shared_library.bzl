# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""flutter_shared_library: GN's shared_library(), named as the platform names its shared libraries.

GN's `shared_library("path_ops")` is libpath_ops.so on Linux and Android
and libpath_ops.dylib on macOS and iOS: one target, a file named by the
toolchain. Bazel's `cc_binary(linkshared = True)` is named by its file, so
one target cannot be both. This macro declares the two -- `lib<output_name>.so`,
compatible off the Apple platforms, and `lib<output_name>.dylib`, compatible
on them -- with the same sources, flags and dependencies, and `name` (GN's
name) as an alias of whichever the platform builds, so dependents, the
archives' entries (`$root_out_dir/libpath_ops.dylib` on a Mac) and the
build directory see GN's file under GN's name on every platform.

The converter emits it for every shared_library():

    flutter_shared_library(
        name = "path_ops",
        srcs = [...],
        output_name = "path_ops",
        deps = [...],
    )

As GN's mac toolchain names no install name (its solink tool links with
`-o ./lib<name>.dylib` and nothing else), neither does this: a dylib's
install name is the path the link names. That path is where dyld looks for
the library on behalf of whatever linked against it: GN's `./lib<name>.dylib`
is found by a test started in the build directory, as run_tests.py starts
them, and the path of a Bazel link (`bazel-out/<configuration>/bin/...`) by
nothing. A library that other targets of the build link against and run
with therefore names one (`apple_install_name`, from the converter's
manifest: the Khronos loader's `@rpath/libvulkan.dylib`, which a dependent's
rpaths resolve -- Bazel's to the library among its runfiles, and the one to
the binary's own directory); a GN target that sets an install name itself
(SwiftShader's driver) carries it in its link flags. ANGLE's libEGL and
libGLESv2 set none and need none: nothing links against them (libEGL opens
libGLESv2 from its own directory, a Mac's golden suite opens libGLESv2 by
name).

A library whose GN target sets `output_extension` for Linux (the Khronos
loader: `so.1`, for libvulkan.so.1, the name its clients open) has a third
file, `lib<output_name>.<extension>`, compatible with Linux alone
(`linux_output_extension`); `lib<output_name>.so` is then the other
non-Apple platforms'.

On Windows the file is `<name>.dll`: GN's tools put no `lib` before a name
there, and a GN target that wants one name everywhere says so by the
platform (the tessellator's `libtessellator` under `is_win`, `tessellator`
off it, for libtessellator.dll and libtessellator.so). `windows_output_name`
is GN's name there where it is another one; the DLL is compatible with
Windows alone, and `lib<output_name>.so` with the platforms that are neither
Windows nor Apple's. A dependent's link on Windows takes a DLL's import
library, which `<name>_import` does not carry: no target of the Windows
port depends on a shared library yet.

A Windows link leaves two files beside the DLL, and GN's tool names both
after it: the import library `<name>.dll.lib`, which a link against the DLL
takes, and `<name>.dll.pdb`, the debug information (build/toolchain/win:
/IMPLIB: and /PDB:). Bazel's link names them `<name>.dll.if.lib` and
`<name>.pdb`, and a cc_binary has no word for another name. So the macro
declares a target under each of GN's names, `<name>.dll.lib` and
`<name>.dll.pdb`, whose one file is the link's (shared_library_link_product
reads it from the link's output group): an archive's entry or a build
directory names GN's file and takes Bazel's, under GN's name there
(build/archives' windows-x64-flutter.zip has the Windows shell's three
files). A DLL holds the path of its PDB, for a debugger to find the file;
the link is told GN's name, the file's alone (/PDBALTPATH:), which is where
the two builds differ on purpose: lld-link's default, and so GN's, is the
absolute path on the machine that linked, which for a link under Bazel is a
sandbox's or a remote worker's. A debugger that does not find that path
looks for the file's name beside the DLL, where an archive and a build
directory lay it; Bazel's own output directory has the file under Bazel's
name.

Two kinds of a GN shared library's sources are read by a Windows link
alone, and the converter hands each to an attribute of its own instead of
`srcs` (SwiftShader's Vulkan driver has one of each under `is_win`). A
module definition file (`.def`: the names the DLL exports) is
`windows_def_file`: GN's link names it with `/DEF:`, and so does the DLL's
link here (cc_binary's `win_def_file`). A resource script (`.rc`) is one of
`windows_resources`: GN's toolchain compiles it with the Windows SDK's
resource compiler and links the result into the DLL. Here each is compiled
by a `windows_resource` of its own (windows_resource.bzl has how, and what
it keeps of Microsoft's compiler), with the library's dependencies and
defines as GN's tool has the target's, and the DLL's link takes the
results. A script is a file of the tree or, where an action of the build
writes it, that action (the Khronos loader's, from a template of its tree
and the build's version). The driver's resources are its version
information and the dialog
that waits for a debugger, which its code opens only in a build with the
tree's GN argument `swiftshader_startup_dialog` (off by default and in CI's
build; the converted files never define its DEBUGGER_WAIT_DIALOG).

On Linux and on Android the link names the library in it, as GN's solink
tool does for every ELF library (build/toolchain/gcc_toolchain.gni:
`-Wl,-soname=` and the file's name, libflutter.so, libvulkan.so.1). A
client linked against the file by its path then records that name; without
a SONAME the linker records the path the client's link gave it, which is a
path of the build.

A GN target that lists a shared_library in its deps links against the
library (the iOS shell's test library, ios_test_flutter, against OCMock's
dylib). Bazel's C++ rules take no cc_binary in deps, so the macro also
declares `<name>_import`, which the converter names for such a dependency:
a cc_library over a cc_import of the platform's library (the link takes the
dylib, and it is among the dependent's runfiles) and over `interface_deps`
-- what GN hands a dependent of the shared library: its public_deps, its
public_configs and the all-dependent configs that reach it (OCMock's
`Source` include directory, ocmock_src's all_dependent_config, through
ocmock_shared), which the converter lists; a cc_import carries no headers
or include directories of its own.
"""

load("@rules_cc//cc:defs.bzl", "cc_binary", "cc_import", "cc_library")
load(":windows_resource.bzl", "windows_resource")

_APPLE = [
    "@platforms//os:ios",
    "@platforms//os:macos",
]

_LINUX = "@platforms//os:linux"

_WINDOWS = "@platforms//os:windows"

def shared_library_files(output_name, linux_output_extension = None, windows_output_name = None):
    """A shared library's file on each platform, by the select() key it is built under.

    Args:
      output_name: flutter_shared_library's.
      linux_output_extension: flutter_shared_library's.
      windows_output_name: flutter_shared_library's.

    Returns:
      A dict from a platform's constraint to the file's name there; under
      `//conditions:default`, the `.so` of every platform that has no key
      of its own.
    """
    dylib = "lib%s.dylib" % output_name
    files = {os: dylib for os in _APPLE}
    if linux_output_extension:
        files[_LINUX] = "lib%s.%s" % (output_name, linux_output_extension)
    files[_WINDOWS] = "%s.dll" % (windows_output_name or output_name)
    files["//conditions:default"] = "lib%s.so" % output_name
    return files

def resource_name(name, script):
    """The name of a library's compiled resource script.

    Args:
      name: the library's name.
      script: the script, a file or a label.

    Returns:
      `<name>_<the script's base name without .rc>_res`: for a label, its
      target's name.
    """
    base = script.rsplit(":", 1)[-1].rsplit("/", 1)[-1]
    return "%s_%s_res" % (name, base.removesuffix(".rc"))

def dll_link_products(dll):
    """What a Windows link leaves beside a DLL: GN's name of each file, by the output group of Bazel's link that has it.

    Args:
      dll: the DLL's file name.

    Returns:
      A dict from the output group of a cc_binary's link to the name GN's
      link gives the group's one file: the import library and the PDB.
    """
    return {
        "interface_library": dll + ".lib",
        "pdb_file": dll + ".pdb",
    }

def dll_attributes(file, files, windows_def_file = None, resources = []):
    """cc_binary's attributes that the DLL among a library's files has and its other files have not.

    Args:
      file: one of the library's files.
      files: shared_library_files' result.
      windows_def_file: flutter_shared_library's.
      resources: the labels of the library's compiled resource scripts.

    Returns:
      Two dicts, both empty for a file that is not the DLL: the attributes
      to set -- the module definition file where there is one (a word of
      the Microsoft linker's) -- and the list attributes to add to: among
      the link's options, the name of the DLL's PDB as the DLL is to hold
      it (GN's name of the file, dll_link_products, and no directory); and
      the compiled resources as inputs of the link, each by its path among
      the link's options, where lld-link takes a `.res`.
    """
    if file != files[_WINDOWS]:
        return {}, {}
    values = {"win_def_file": windows_def_file} if windows_def_file else {}
    additions = {"linkopts": ["/PDBALTPATH:" + dll_link_products(file)["pdb_file"]]}
    if resources:
        additions["additional_linker_inputs"] = list(resources)
        additions["linkopts"] += ["$(execpath %s)" % resource for resource in resources]
    return values, additions

def _shared_library_link_product_impl(ctx):
    groups = ctx.attr.library[OutputGroupInfo]
    files = getattr(groups, ctx.attr.group).to_list() if hasattr(groups, ctx.attr.group) else []
    if len(files) != 1:
        fail("%s: the link of %s has %d files in its output group %s, where one is expected" % (
            ctx.label,
            ctx.attr.library.label,
            len(files),
            ctx.attr.group,
        ))
    return [DefaultInfo(files = depset(files))]

shared_library_link_product = rule(
    implementation = _shared_library_link_product_impl,
    doc = "One file that the link of a shared library leaves beside the library, as a target of its own: " +
          "the one file of an output group of the link (a DLL's import library, its PDB).",
    attrs = {
        "library": attr.label(
            mandatory = True,
            providers = [OutputGroupInfo],
            doc = "The library's link (a cc_binary).",
        ),
        "group": attr.string(
            mandatory = True,
            doc = "The output group of the link that has the file.",
        ),
    },
)

def flutter_shared_library(name, output_name, linux_output_extension = None, windows_output_name = None, windows_def_file = None, windows_resources = [], apple_install_name = None, target_compatible_with = [], visibility = None, testonly = None, interface_deps = [], **kwargs):
    """GN's shared_library(): see the file's docstring.

    Args:
      name: GN's target name; an alias of the platform's library.
      output_name: GN's output_name, or the target's name: the library is
        lib<output_name>.so or lib<output_name>.dylib.
      linux_output_extension: GN's output_extension where the target sets
        one for Linux: the library is lib<output_name>.<extension> there.
      windows_output_name: GN's output_name on Windows where it is another
        one than `output_name`: the library is <windows_output_name>.dll
        there, <output_name>.dll without it.
      windows_def_file: the DLL's module definition file, where the GN
        target has one among its sources: the DLL's link names it (/DEF:).
      windows_resources: the GN target's resource scripts (.rc), each a
        file or the action that writes it: each is
        compiled (`<name>_<script>_res`, a windows_resource with the
        library's deps and defines) and linked into the DLL.
      apple_install_name: the dylib's install name (`@rpath/lib<name>.dylib`),
        for a library the build's own targets link against and run with;
        by default the link names none.
      target_compatible_with: the target's own constraints, on top of the
        platform family each library is for.
      visibility: visibility of the alias and the libraries.
      testonly: whether the libraries are testonly.
      interface_deps: what a dependent of the library gets from it besides
        the dylib (GN's public_deps, public_configs and the all-dependent
        configs reaching it): dependencies of `<name>_import`.
      **kwargs: cc_binary's attributes (srcs, deps, copts, linkopts, ...).
    """

    # The platform's file, by the select() key it is built under.
    files = shared_library_files(output_name, linux_output_extension, windows_output_name)
    dylib = files[_APPLE[0]]

    # GN's rc tool: each resource script compiled with what the target
    # depends on and defines, for the DLL's link.
    resources = []
    for script in windows_resources:
        resource = resource_name(name, script)
        windows_resource(
            name = resource,
            src = script,
            defines = kwargs.get("local_defines", []) + kwargs.get("defines", []),
            target_compatible_with = [_WINDOWS] + target_compatible_with,
            visibility = ["//visibility:private"],
            testonly = testonly,
            deps = kwargs.get("deps", []),
        )
        resources.append(":" + resource)
    for file in {file: None for file in files.values()}:
        attributes = dict(kwargs)
        if apple_install_name and file == dylib:
            # The dylib's link alone: -install_name is ld64's word.
            attributes["linkopts"] = attributes.get("linkopts", []) + ["-Wl,-install_name," + apple_install_name]
        values, additions = dll_attributes(file, files, windows_def_file, resources)
        attributes.update(values)
        for attribute, more in additions.items():
            attributes[attribute] = attributes.get(attribute, []) + more
        if file != dylib:
            # GN's solink tool for ELF: the library's own name as its SONAME.
            attributes["linkopts"] = attributes.get("linkopts", []) + select({
                "@platforms//os:android": ["-Wl,-soname=" + file],
                _LINUX: ["-Wl,-soname=" + file],
                "//conditions:default": [],
            })
        cc_binary(
            name = file,
            linkshared = True,
            target_compatible_with = select({
                key: [] if platform_file == file else ["@platforms//:incompatible"]
                for key, platform_file in files.items()
            }) + target_compatible_with,
            visibility = visibility,
            testonly = testonly,
            **attributes
        )
        if file == files[_WINDOWS]:
            # GN's names of what the DLL's link leaves beside it.
            for group, product in dll_link_products(file).items():
                shared_library_link_product(
                    name = product,
                    library = ":" + file,
                    group = group,
                    target_compatible_with = [_WINDOWS] + target_compatible_with,
                    visibility = visibility,
                    testonly = testonly,
                )
    native.alias(
        name = name,
        actual = select({key: ":" + file for key, file in files.items()}),
        visibility = visibility,
        testonly = testonly,
    )
    cc_import(
        name = name + "_import_library",
        shared_library = ":" + name,
        target_compatible_with = target_compatible_with,
        visibility = ["//visibility:private"],
        testonly = testonly,
    )
    cc_library(
        name = name + "_import",
        deps = [":" + name + "_import_library"] + interface_deps,
        target_compatible_with = target_compatible_with,
        visibility = visibility,
        testonly = testonly,
    )
