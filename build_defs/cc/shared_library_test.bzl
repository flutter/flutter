# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of shared_library.bzl: a library's file on each platform, and what its DLL alone has."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":shared_library.bzl", "dll_attributes", "resource_name", "shared_library_files")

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

    # A module definition file is the DLL's link's, and no other file's:
    # only the Microsoft linker reads one. It is an attribute to set;
    # nothing is added to a list.
    asserts.equals(
        env,
        ({"win_def_file": "vk_swiftshader.def"}, {}),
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
                "linkopts": ["$(execpath :swiftshader_libvulkan_Vulkan_res)"],
            },
        ),
        dll_attributes("vk_swiftshader.dll", files, resources = resources[:1]),
    )

    # The library's other files have neither.
    for file in ["libvk_swiftshader.so", "libvk_swiftshader.so.1", "libvk_swiftshader.dylib"]:
        asserts.true(env, file in files.values(), file)
        asserts.equals(
            env,
            ({}, {}),
            dll_attributes(file, files, windows_def_file = "vk_swiftshader.def", resources = resources),
        )

    # A library without either: nothing for any file.
    for file in files.values():
        asserts.equals(env, ({}, {}), dll_attributes(file, files))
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

def shared_library_test_suite(name):
    """The unit tests of shared_library.bzl.

    Args:
      name: name of the test suite.
    """
    unittest.suite(
        name,
        _files_test,
        _dll_attributes_test,
        _resource_name_test,
    )
