# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of a Windows host's install: its manifest and its batch file (install.bzl)."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":install.bzl", "install_batch_file", "install_manifest")

_MANIFEST = "engine/src/flutter/ci/builders/windows_host_debug.install.json"

def _manifest_test_impl(ctx):
    env = unittest.begin(ctx)

    # What install_files.py reads: the entries in order, each with its kind,
    # and where the runfiles tree has them.
    asserts.equals(
        env,
        {
            "name": "windows_host_debug",
            "manifest": _MANIFEST,
            "default": "engine/src/out/ci/host_debug",
            "staging": "windows_host_debug.files",
            "entries": [
                ["file", "zip_archives/windows-x64/artifacts.zip"],
                ["directory", "gen/dart-pkg/sky_engine"],
                ["file", "flutter_windows.dll"],
            ],
        },
        json.decode(install_manifest(
            name = "windows_host_debug",
            manifest = _MANIFEST,
            default = "engine/src/out/ci/host_debug",
            staging = "windows_host_debug.files",
            kinds = [
                ("file", "zip_archives/windows-x64/artifacts.zip"),
                ("directory", "gen/dart-pkg/sky_engine"),
                ("file", "flutter_windows.dll"),
            ],
        )),
    )

    # The targets file is named when an entry is a symlink, and not otherwise.
    with_link = json.decode(install_manifest(
        name = "a",
        manifest = "pkg/a.install.json",
        default = "engine/src/out/host_debug",
        staging = "a.files",
        kinds = [("file", "A/Versions/A/A"), ("symlink", "A/Versions/Current")],
        symlink_targets = "a.files/symlink_targets",
    ))
    asserts.equals(env, "a.files/symlink_targets", with_link["symlink_targets"])
    asserts.equals(env, [["file", "A/Versions/A/A"], ["symlink", "A/Versions/Current"]], with_link["entries"])
    without_link = json.decode(install_manifest(
        name = "a",
        manifest = "pkg/a.install.json",
        default = "engine/src/out/host_debug",
        staging = "a.files",
        kinds = [],
    ))
    asserts.false(env, "symlink_targets" in without_link)
    asserts.equals(env, [], without_link["entries"])

    # The file ends with a line end.
    asserts.true(env, install_manifest(
        name = "a",
        manifest = "pkg/a.install.json",
        default = "d",
        staging = "a.files",
        kinds = [],
    ).endswith("}\n"))
    return unittest.end(env)

_manifest_test = unittest.make(_manifest_test_impl)

def _batch_file_test_impl(ctx):
    env = unittest.begin(ctx)

    # One command: the interpreter, the program and the manifest by their
    # places in the batch file's own runfiles tree, the arguments of `bazel
    # run` after them, and the command's exit code; cmd.exe's line ends. A
    # file of another repository is reached through `..`, as its runfiles
    # path says.
    root = "\"%~dp0windows_host_debug.bat.runfiles\\_main\\"
    asserts.equals(
        env,
        "@echo off\r\n" +
        root + "..\\cpython3\\bin\\python3.exe\" -B " +
        root + "build_defs\\dist\\install_files.py\" " +
        root + "engine\\src\\flutter\\ci\\builders\\windows_host_debug.install.json\" %*\r\n" +
        "exit /b %ERRORLEVEL%\r\n",
        install_batch_file(
            executable = "windows_host_debug.bat",
            workspace = "_main",
            python = "../cpython3/bin/python3.exe",
            program = "build_defs/dist/install_files.py",
            manifest = _MANIFEST,
        ),
    )
    return unittest.end(env)

_batch_file_test = unittest.make(_batch_file_test_impl)

def install_test_suite(name):
    unittest.suite(
        name,
        _manifest_test,
        _batch_file_test,
    )
