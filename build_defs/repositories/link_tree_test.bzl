# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of repositories.bzl's link_tree: which entries of a tree a repository links."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":repositories.bzl", "link_tree")

def _file(name):
    return struct(name = name, children = None)

def _directory(name, children):
    return struct(name = name, children = children)

def _path(entry):
    """What link_tree reads of a path: its name, its kind, its entries."""

    def readdir(watch = "auto"):  # buildifier: disable=unused-variable
        return [_path(child) for child in entry.children]

    def get_child(relative):
        found = entry
        for part in relative.split("/"):
            found = [child for child in found.children if child.name == part][0]
        return _path(found)

    return struct(
        basename = entry.name,
        is_dir = entry.children != None,
        readdir = readdir,
        get_child = get_child,
    )

def _links(tree, overlaying, packages = []):
    """The paths link_tree links for `tree`, in its order."""
    links = []
    rctx = struct(symlink = lambda target, link: links.append(link))
    link_tree(rctx, _path(tree), overlaying, [], {}, packages)
    return links

# A tree as a checkout holds one: its git directory beside its files.
_TREE = _directory("angle", [
    _directory(".git", [_file("HEAD"), _file("BUILD")]),
    _file(".gitignore"),
    _file("BUILD.bazel"),
    _file("BUILD.gn"),
    _file("WORKSPACE"),
    _directory("src", [_file("commit_id.py")]),
])

def _root_test_impl(ctx):
    env = unittest.begin(ctx)

    # The root's entries one by one, the git directory not among them --
    # though a file in it has a build file's name -- nor the upstream Bazel
    # files an overlay replaces. A file that only begins like it stays.
    asserts.equals(env, [".gitignore", "BUILD.gn", "src"], _links(_TREE, True))

    # Without an overlay the upstream build file is the repository's; the
    # git directory and the other repository's boundary are still left out.
    asserts.equals(env, [".gitignore", "BUILD.bazel", "BUILD.gn", "src"], _links(_TREE, False))
    return unittest.end(env)

_root_test = unittest.make(_root_test_impl)

# A tree with trees nested in it: one in a directory that becomes a package
# (re-created, its entries linked one by one), one in a directory linked
# whole. A nested tree's `.git` may be a file that names the directory.
_NESTED = _directory("tree", [
    _directory(".git", [_file("HEAD")]),
    _directory("third_party", [
        _directory("package", [_file(".git"), _file("package.cc")]),
        _directory("whole", [_directory(".git", [_file("HEAD")]), _file("whole.cc")]),
    ]),
    _file("tree.cc"),
])

def _nested_test_impl(ctx):
    env = unittest.begin(ctx)

    # Listed directories are popped last first: the package's entries, then
    # its neighbours. `third_party/whole` is one link, and what is inside
    # it, its `.git` too, is reached through that link.
    asserts.equals(
        env,
        ["tree.cc", "third_party/whole", "third_party/package/package.cc"],
        _links(_NESTED, True, ["third_party/package"]),
    )
    return unittest.end(env)

_nested_test = unittest.make(_nested_test_impl)

def link_tree_test_suite(name):
    """The suite of this file's tests.

    Args:
      name: The suite's name.
    """
    unittest.suite(name, _root_test, _nested_test)
