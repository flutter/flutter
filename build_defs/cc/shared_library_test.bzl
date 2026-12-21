# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of shared_library.bzl: a library's file on each platform, what its DLL alone has, and what the DLL's link leaves beside it."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load(":shared_library.bzl", "dll_attributes", "dll_link_products", "resource_name", "shared_library_files", "shared_library_link_product")

_IOS = "@platforms//os:ios"
_LINUX = "@platforms//os:linux"
_MACOS = "@platforms//os:macos"
_WINDOWS = "@platforms//os:windows"
_DEFAULT = "//conditions:default"

def _files_test_impl(ctx):
    env = unittest.begin(ctx)

    # GN's shared_library("path_ops"): libpath_ops.dylib on the Apple
    # platforms, path_ops.dll on Windows, whose tools put no `lib` before a
    # name, and libpath_ops.so everywhere else.
    asserts.equals(
        env,
        {
            _IOS: "libpath_ops.dylib",
            _MACOS: "libpath_ops.dylib",
            _WINDOWS: "path_ops.dll",
            _DEFAULT: "libpath_ops.so",
        },
        shared_library_files("path_ops"),
    )

    # An extension GN sets for Linux (the Khronos loader's libvulkan.so.1):
    # a file of Linux's own; the .so stays the other platforms'.
    asserts.equals(
        env,
        {
            _IOS: "libvulkan.dylib",
            _MACOS: "libvulkan.dylib",
            _LINUX: "libvulkan.so.1",
            _WINDOWS: "vulkan.dll",
            _DEFAULT: "libvulkan.so",
        },
        shared_library_files("vulkan", linux_output_extension = "so.1"),
    )

    # GN's name on Windows where it is another one (the tessellator's
    # libtessellator there): the DLL's alone.
    asserts.equals(
        env,
        {
            _IOS: "libtessellator.dylib",
            _MACOS: "libtessellator.dylib",
            _WINDOWS: "libtessellator.dll",
            _DEFAULT: "libtessellator.so",
        },
        shared_library_files("tessellator", windows_output_name = "libtessellator"),
    )
    return unittest.end(env)

_files_test = unittest.make(_files_test_impl)

def _dll_attributes_test_impl(ctx):
    env = unittest.begin(ctx)
    files = shared_library_files("vk_swiftshader", linux_output_extension = "so.1")

    resources = [":swiftshader_libvulkan_Vulkan_res", ":swiftshader_libvulkan_dialogs_res"]

    # Every DLL's link is told the name of its PDB as the DLL holds it:
    # GN's name of the file, without a directory.
    pdb_name = "/PDBALTPATH:vk_swiftshader.dll.pdb"

    # A module definition file is the DLL's link's, and no other file's:
    # only the Microsoft linker reads one. It is an attribute to set;
    # nothing but the PDB's name is added to a list.
    asserts.equals(
        env,
        ({"win_def_file": "vk_swiftshader.def"}, {"linkopts": [pdb_name]}),
        dll_attributes("vk_swiftshader.dll", files, windows_def_file = "vk_swiftshader.def"),
    )

    # The compiled resource scripts are the DLL's link's too: its inputs,
    # and each named by its path among the link's options, in the scripts'
    # order. They are added to what the library has of both already.
    asserts.equals(
        env,
        (
            {"win_def_file": "vk_swiftshader.def"},
            {
                "additional_linker_inputs": resources,
                "linkopts": [
                    pdb_name,
                    "$(execpath :swiftshader_libvulkan_Vulkan_res)",
                    "$(execpath :swiftshader_libvulkan_dialogs_res)",
                ],
            },
        ),
        dll_attributes("vk_swiftshader.dll", files, windows_def_file = "vk_swiftshader.def", resources = resources),
    )

    # Resources without a module definition file: no attribute is set.
    asserts.equals(
        env,
        (
            {},
            {
                "additional_linker_inputs": resources[:1],
                "linkopts": [pdb_name, "$(execpath :swiftshader_libvulkan_Vulkan_res)"],
            },
        ),
        dll_attributes("vk_swiftshader.dll", files, resources = resources[:1]),
    )

    # The library's other files have none of it.
    for file in ["libvk_swiftshader.so", "libvk_swiftshader.so.1", "libvk_swiftshader.dylib"]:
        asserts.true(env, file in files.values(), file)
        asserts.equals(
            env,
            ({}, {}),
            dll_attributes(file, files, windows_def_file = "vk_swiftshader.def", resources = resources),
        )

    # A library without a definition file or resources: its DLL has the
    # PDB's name, under the DLL's own name on Windows; its other files
    # have nothing.
    named = shared_library_files("tessellator", windows_output_name = "libtessellator")
    for file in named.values():
        asserts.equals(
            env,
            ({}, {"linkopts": ["/PDBALTPATH:libtessellator.dll.pdb"]}) if file == "libtessellator.dll" else ({}, {}),
            dll_attributes(file, named),
        )
    return unittest.end(env)

_dll_attributes_test = unittest.make(_dll_attributes_test_impl)

def _resource_name_test_impl(ctx):
    env = unittest.begin(ctx)

    # A script among the library's files: the library's name, then the
    # script's without its extension.
    asserts.equals(env, "swiftshader_libvulkan_Vulkan_res", resource_name("swiftshader_libvulkan", "Vulkan.rc"))

    # A script in a directory of the package, or of another package: its
    # base name alone.
    asserts.equals(env, "vulkan_loader_res", resource_name("vulkan", "loader/loader.rc"))
    asserts.equals(env, "vulkan_loader_res", resource_name("vulkan", ":loader.rc"))
    asserts.equals(env, "vulkan_loader_res", resource_name("vulkan", "//third_party/vulkan:gen/loader.rc"))
    asserts.equals(env, "vulkan_loader_res", resource_name("vulkan", "@vulkan_loader//:loader.rc"))

    # A label that is not a file's name (a rule that writes the script):
    # whole.
    asserts.equals(env, "vulkan_loader_rc_res", resource_name("vulkan", ":loader_rc"))
    return unittest.end(env)

_resource_name_test = unittest.make(_resource_name_test_impl)

def _dll_link_products_test_impl(ctx):
    env = unittest.begin(ctx)

    # GN's link names the import library and the PDB after the DLL, whole:
    # the names an archive holds them under. Each is the one file of an
    # output group of Bazel's link.
    asserts.equals(
        env,
        {
            "interface_library": "flutter_windows.dll.lib",
            "pdb_file": "flutter_windows.dll.pdb",
        },
        dll_link_products("flutter_windows.dll"),
    )
    return unittest.end(env)

_dll_link_products_test = unittest.make(_dll_link_products_test_impl)

def _fake_link_impl(ctx):
    # A link's output groups as a cc_binary of a DLL has them, over files
    # with the names Bazel gives: one file in each of two groups, two in a
    # third.
    files = {
        name: ctx.actions.declare_file(name)
        for name in ["fake.dll.if.lib", "fake.pdb", "one.txt", "two.txt"]
    }
    for file in files.values():
        ctx.actions.write(file, "")
    return [
        DefaultInfo(files = depset([files["one.txt"]])),
        OutputGroupInfo(
            interface_library = depset([files["fake.dll.if.lib"]]),
            pdb_file = depset([files["fake.pdb"]]),
            several = depset([files["one.txt"], files["two.txt"]]),
        ),
    ]

_fake_link = rule(implementation = _fake_link_impl)

def _link_product_test_impl(ctx):
    env = analysistest.begin(ctx)

    # The target's one file is the group's, under the name the link gave it.
    asserts.equals(
        env,
        [ctx.attr.file],
        [file.basename for file in analysistest.target_under_test(env)[DefaultInfo].files.to_list()],
    )
    return analysistest.end(env)

_link_product_test = analysistest.make(
    _link_product_test_impl,
    attrs = {"file": attr.string()},
)

def _link_product_failure_test_impl(ctx):
    env = analysistest.begin(ctx)

    # A group the link does not have, or one with several files: an error
    # that names the group and the number of files, not a target without
    # the file or with the wrong one.
    asserts.expect_failure(env, ctx.attr.message)
    return analysistest.end(env)

_link_product_failure_test = analysistest.make(
    _link_product_failure_test_impl,
    attrs = {"message": attr.string()},
    expect_failure = True,
)

def shared_library_test_suite(name):
    """The unit tests of shared_library.bzl.

    Args:
      name: name of the test suite.
    """
    _fake_link(name = name + "_fake_link", tags = ["manual"])
    products = {
        "interface_library": "fake.dll.if.lib",
        "pdb_file": "fake.pdb",
    }
    tests = []
    for group, file in products.items():
        shared_library_link_product(
            name = "%s_%s_product" % (name, group),
            library = ":%s_fake_link" % name,
            group = group,
            tags = ["manual"],
        )
        _link_product_test(
            name = "%s_%s_product_test" % (name, group),
            target_under_test = ":%s_%s_product" % (name, group),
            file = file,
        )
        tests.append(":%s_%s_product_test" % (name, group))
    failures = {
        "absent": "has 0 files in its output group absent, where one is expected",
        "several": "has 2 files in its output group several, where one is expected",
    }
    for group, message in failures.items():
        shared_library_link_product(
            name = "%s_%s_product" % (name, group),
            library = ":%s_fake_link" % name,
            group = group,
            tags = ["manual"],
        )
        _link_product_failure_test(
            name = "%s_%s_product_test" % (name, group),
            target_under_test = ":%s_%s_product" % (name, group),
            message = message,
        )
        tests.append(":%s_%s_product_test" % (name, group))
    unittest.suite(
        name + "_units",
        _files_test,
        _dll_attributes_test,
        _resource_name_test,
        _dll_link_products_test,
    )
    native.test_suite(
        name = name,
        tests = [":" + name + "_units"] + tests,
    )
