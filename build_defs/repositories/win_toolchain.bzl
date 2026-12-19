# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The Visual Studio package of a Windows checkout, as a repository.

GN's Windows build compiles against Microsoft's headers and libraries --
the compiler's (MSVC) and the Windows SDK's -- from the package depot_tools
unpacks into the checkout (DEPS' hook, under DEPOT_TOOLS_WIN_TOOLCHAIN:
third_party/depot_tools/win_toolchain/vs_files/<hash>), and names it
`/winsysroot<package>` on every compile. depot_tools records where the
package is in a file beside it, data.json, and hands GN's vs_toolchain.py
a copy of it (build/new_win_toolchain.json); this rule reads the record
itself.

The record also says which Visual Studio release the package is of
(`version`: "2022"), and the repository hands it on as `VS_VERSION` in its
`package.bzl`, empty where no record is read. GN's vs_toolchain.py takes
its copy of the record for a stale one unless the environment names that
release (GYP_MSVS_VERSION), and then looks for depot_tools to write the
record anew; a wrapped GN build names the release for it
(build/bazel/dart_wrap).

On a Windows host with that file the repository's root is the package's
own, entry by entry (`VC`, `Windows Kits`, ...), under the overlay BUILD
file, whose directory the Windows toolchains pass as /winsysroot
(build/bazel/toolchains/windows_toolchain.bzl). Anywhere else -- another
host, or a Windows checkout that builds with an installed Visual Studio,
which the Bazel build does not support yet -- the repository holds the
overlay alone: its file groups are empty, analysis for a Windows platform
still works, and a compile fails on its first system header.

FLUTTER_BAZEL_WINSYSROOT names a directory to take in the package's place,
on any host: one laid out as /winsysroot wants it (`VC/Tools/MSVC/<version>`,
`Windows Kits/10`), on a file system that does not tell `Windows.h` from
`windows.h`, or with links for the spellings the headers use. With it a
Linux or macOS host compiles and links Windows targets with its own
clang-cl and lld-link (the cross toolchain of build/bazel/toolchains), which
is how a change to the Windows build is checked without a Windows machine.
Microsoft's headers and libraries are Microsoft's to license: the build
fetches none of them, and whoever names such a directory has got them.
"""

load(":repositories.bzl", "checkout_root")

# What depot_tools writes beside the package (get_toolchain_if_necessary.py):
# `path`, the package's directory, and `version`, its Visual Studio release.
_DATA = "engine/src/flutter/third_party/depot_tools/win_toolchain/data.json"

# A directory to take for the package (see above).
_SYSROOT_ENV = "FLUTTER_BAZEL_WINSYSROOT"

# The repository's package.bzl: what the record says of the package besides
# its place.
_PACKAGE_BZL = """\"\"\"The Visual Studio package of this checkout, as depot_tools records it.\"\"\"

# The Visual Studio release the package is of; empty where no record is read.
VS_VERSION = %s
"""

def _package(rctx):
    """The package's directory and its Visual Studio release; None and "" where there is none to read."""
    named = rctx.getenv(_SYSROOT_ENV)
    if named:
        sysroot = rctx.path(named)
        if not sysroot.exists or not sysroot.is_dir:
            fail("win_toolchain: %s names %s, which is no directory" % (_SYSROOT_ENV, named))
        return sysroot, ""
    if not rctx.os.name.lower().startswith("windows"):
        return None, ""
    data = checkout_root(rctx).get_child(_DATA)
    rctx.watch(data)
    if not data.exists:
        return None, ""
    record = json.decode(rctx.read(data))
    path = record.get("path")
    if not path:
        fail("win_toolchain: %s names no `path`" % data)
    package = rctx.path(path)
    if not package.exists or not package.is_dir:
        fail("win_toolchain: %s names %s, which is no directory; `gclient sync` unpacks it" % (data, path))
    return package, record.get("version") or ""

def _win_toolchain_impl(rctx):
    package, version = _package(rctx)
    if package != None:
        for child in package.readdir():
            rctx.symlink(child, child.basename)
    rctx.file("BUILD.bazel", rctx.read(rctx.attr.build_file))
    rctx.file("package.bzl", _PACKAGE_BZL % repr(version))
    rctx.file("REPO.bazel", "")

win_toolchain = repository_rule(
    implementation = _win_toolchain_impl,
    doc = "The Visual Studio package depot_tools keeps in a Windows checkout (its headers and libraries), " +
          "in place; empty where there is none.",
    attrs = {
        "build_file": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The overlay BUILD file: the package's headers and libraries as file groups.",
        ),
    },
    # The package is a directory of the machine, not a download: read anew
    # with every server, like the synced trees.
    local = True,
)
