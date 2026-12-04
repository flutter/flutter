# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""`fetched_archive`: a tool of DEPS downloaded by Bazel, for a checkout without it.

The tools `gclient sync` installs -- the CIPD packages of DEPS (clang, the
prebuilt Dart SDK, gn, ninja, the hermetic Python, ...) and the sysroots its
hooks unpack -- are archives at fixed URLs. Where the checkout lacks a
tool's directory, its `synced_repository` (repositories.bzl) reads the
archive's contents from one of these instead, laid under the same `tree/`
as a fetched source tree (git_deps.bzl).

A repository of its own, like a fetched tree and for the same reason:
`synced_repository` is a local rule, run again at every server start, and a
download made there would be made again each time (the Android SDK is
3.9 GB). This one is fetched only when its pin changes. With its sha256
known (the lock has one for every CIPD package that exists) the download
comes from Bazel's repository cache, and the unpacked directory is kept
once, for every output base, in the repo contents cache (`reproducible`;
git_deps.bzl says the same of a fetched tree).

A sysroot is more than its tarball: `install-sysroot.py`, the gclient hook,
patches the one it unpacks (`PatchAtkVersionHeader`), and engine sources
rely on the patched header. A sysroot unpacked here gets the same patch
(`sysroot = True`), and so does one Bazel downloads whatever the checkout
has (`fetched_sysroot`, for `FLUTTER_BAZEL_FETCH_TOOLCHAINS`).
"""

load(":git_deps.bzl", "FETCHED_STAMP", "FETCHED_TREE_DIRECTORY", "fetch_stamp")

# install-sysroot.py's PatchAtkVersionHeader (flutter/flutter#195883), its
# strings word for word: at-spi2-core's atkversion.h in the Debian sysroots
# lacks G_BEGIN_DECLS/G_END_DECLS, so its functions get C++ linkage in the
# GTK shell's C++ sources, which call them (fl_view_accessible.cc) and no
# longer wrap the include in `extern "C"`. tools/bazel_tools'
# sysroot_patch_test.dart compares these with the script, and fails when the
# script patches anything else.
_ATK_VERSION_HEADER = "usr/include/atk-1.0/atk/atkversion.h"
_ATK_PATCHED = "G_BEGIN_DECLS"
_ATK_BEGIN_ANCHOR = "#include <glib.h>\n"
_ATK_BEGIN_REPLACEMENT = "#include <glib.h>\n\nG_BEGIN_DECLS\n"
_ATK_END_ANCHOR = "#endif /* __ATK_VERSION_H__ */"
_ATK_END_REPLACEMENT = "G_END_DECLS\n\n#endif /* __ATK_VERSION_H__ */"

def _patch_sysroot(rctx, sysroot):
    """Patches an unpacked Debian sysroot as install-sysroot.py patches the one it unpacks.

    Like the script: nothing where the sysroot has no such header or the
    header is patched already, a failure where an anchor is missing.

    Args:
      rctx: the repository context.
      sysroot: the sysroot's directory, relative to the repository's.
    """
    header = rctx.path(sysroot + "/" + _ATK_VERSION_HEADER)
    if not header.exists:
        return
    content = rctx.read(header, watch = "no")
    if _ATK_PATCHED in content:
        return
    for anchor in (_ATK_BEGIN_ANCHOR, _ATK_END_ANCHOR):
        if anchor not in content:
            fail("%s: %s: anchor not found: %s" % (rctx.name, header, anchor))
    content = content.replace(_ATK_BEGIN_ANCHOR, _ATK_BEGIN_REPLACEMENT, 1)
    content = content.replace(_ATK_END_ANCHOR, _ATK_END_REPLACEMENT, 1)
    rctx.file(header, content, executable = False)

def _fetched_archive_impl(rctx):
    # Noted, since it is the build that downloads here and not gclient.
    print("fetched_archive(%s): downloading %s (%s), which is not in the checkout." % (
        rctx.name,
        rctx.attr.path,
        rctx.attr.url,
    ))  # buildifier: disable=print
    download = rctx.download_and_extract(
        url = rctx.attr.url,
        output = FETCHED_TREE_DIRECTORY,
        type = rctx.attr.type,
        sha256 = rctx.attr.sha256,
        canonical_id = rctx.attr.url,
        stripPrefix = rctx.attr.strip_prefix,
    )

    # A CIPD archive's own manifest, which `cipd ensure` does not install.
    rctx.delete(FETCHED_TREE_DIRECTORY + "/.cipdpkg")
    if rctx.attr.sysroot:
        _patch_sysroot(rctx, FETCHED_TREE_DIRECTORY)
    rctx.file("BUILD.bazel", "# A tool of DEPS downloaded by Bazel (build_defs/repositories/fetched_archive.bzl): %s/.\n" % FETCHED_TREE_DIRECTORY)
    rctx.file("REPO.bazel", "")

    # For what reads the tool, as a fetched tree's (git_deps.bzl).
    rctx.file(FETCHED_STAMP, fetch_stamp(rctx, rctx.attr.url))
    if rctx.attr.sha256:
        # Checked against its hash, the archive is the same wherever it is
        # fetched: another output base may take the unpacked directory as
        # it stands (Bazel's repo contents cache, the root .bazelrc).
        return rctx.repo_metadata(reproducible = True)

    # Tell Bazel how to make this fetch reproducible (printed with --verbose).
    attrs = {name: getattr(rctx.attr, name) for name in _ATTRS if getattr(rctx.attr, name)}
    attrs["name"] = rctx.name
    attrs["sha256"] = download.sha256
    return attrs

_ATTRS = {
    "path": attr.string(
        mandatory = True,
        doc = "The tool's directory as DEPS (or the sysroot hooks) name it, for messages.",
    ),
    "url": attr.string(
        mandatory = True,
        doc = "The archive: a CIPD package's download URL (repositories.bzl's cipd_download_url), a sysroot's tarball.",
    ),
    "type": attr.string(
        default = "zip",
        doc = "The archive's type, as download_and_extract takes it (`zip`, `tar.xz`).",
    ),
    "sha256": attr.string(
        doc = "The archive's sha256; without it the download is unverified and not shared through the repository cache.",
    ),
    "strip_prefix": attr.string(
        doc = "A directory of the archive that becomes the tree (the Mac's JDK bundle: `Contents/Home`).",
    ),
    "sysroot": attr.bool(
        doc = "The archive is a Debian sysroot: patched after unpacking, as install-sysroot.py patches the one it unpacks.",
    ),
}

fetched_archive = repository_rule(
    implementation = _fetched_archive_impl,
    doc = "A tool of DEPS (a CIPD package, a sysroot tarball) downloaded and unpacked: for a checkout " +
          "that has no such directory.",
    attrs = _ATTRS,
)

def _fetched_sysroot_impl(rctx):
    rctx.download_and_extract(
        url = rctx.attr.url,
        type = "tar.xz",
        sha256 = rctx.attr.sha256,
        canonical_id = rctx.attr.url,
    )
    _patch_sysroot(rctx, ".")
    rctx.file("BUILD.bazel", rctx.read(rctx.attr.build_file), executable = False)

    # Checked against its hash and patched the same way everywhere.
    return rctx.repo_metadata(reproducible = True)

fetched_sysroot = repository_rule(
    implementation = _fetched_sysroot_impl,
    doc = "A Debian sysroot downloaded, unpacked and patched as install-sysroot.py does it, under an " +
          "overlay BUILD file: the repository itself, whatever the checkout has (FLUTTER_BAZEL_FETCH_TOOLCHAINS).",
    attrs = {
        "url": attr.string(
            mandatory = True,
            doc = "The sysroot's tarball (a .tar.xz), as install-sysroot.py downloads it.",
        ),
        "sha256": attr.string(
            mandatory = True,
            doc = "The tarball's sha256 (sysroots.json's Sha256Sum).",
        ),
        "build_file": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The overlay BUILD file for the repository's root.",
        ),
    },
)
