# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of a Windows test's batch file: batch_launcher.bzl, checkout_script_test.bzl's words for it, and the name a suite's binary is run under."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":batch_launcher.bzl", "batch_launcher", "batch_path", "batch_word")
load(":checkout_script_test.bzl", "checkout_script_batch_words")
load(":testing.bzl", "executable_file_name")

_PYTHON = "../cpython3/bin/python3"
_RUNNER = "build_defs/testing/checkout_script_run.py"

def _batch_file_test_impl(ctx):
    env = unittest.begin(ctx)

    # A word is quoted, whatever it holds; a program's path has backslashes.
    asserts.equals(env, "\"a b\"", batch_word("a b"))
    asserts.equals(env, "\"--flag=x\"", batch_word("--flag=x"))
    asserts.equals(env, "..\\cpython3\\bin\\python3", batch_path(_PYTHON))

    # One command, the test's own arguments after its words, and the
    # command's exit code; cmd.exe's line ends.
    asserts.equals(
        env,
        "@echo off\r\n\"bin\\python3\" \"-B\" \"run.py\" \"--flag=a b\" %*\r\nexit /b %ERRORLEVEL%\r\n",
        batch_launcher([batch_path("bin/python3"), "-B", "run.py", "--flag=a b"]),
    )
    return unittest.end(env)

_batch_file_test = unittest.make(_batch_file_test_impl)

def _view_words_test_impl(ctx):
    env = unittest.begin(ctx)

    # Python and the program by their paths as cmd.exe wants them; the
    # script and the build directory as runfiles paths; {variant} expanded,
    # the view's placeholders left to the program.
    asserts.equals(
        env,
        [
            "..\\cpython3\\bin\\python3",
            "-B",
            "build_defs\\testing\\checkout_script_run.py",
            "engine/src/flutter/tools/font_subset/test.py",
            "engine/src/out/host_debug_unopt",
            "--variant",
            "host_debug_unopt",
            "--out={build_directory}/gen",
            "{engine_src}/flutter",
        ],
        checkout_script_batch_words(
            python = _PYTHON,
            runner = _RUNNER,
            script = "engine/src/flutter/tools/font_subset/test.py",
            build_directory = "engine/src/out/host_debug_unopt",
            arguments = ["--variant", "{variant}", "--out={build_directory}/gen", "{engine_src}/flutter"],
            variant = "host_debug_unopt",
            in_checkout = False,
        ),
    )

    # A script without arguments.
    asserts.equals(
        env,
        [
            "..\\cpython3\\bin\\python3",
            "-B",
            "build_defs\\testing\\checkout_script_run.py",
            "build_defs/dist/archive_checksum_test.py",
            "engine/src/out/host_release",
        ],
        checkout_script_batch_words(
            python = _PYTHON,
            runner = _RUNNER,
            script = "build_defs/dist/archive_checksum_test.py",
            build_directory = "engine/src/out/host_release",
            arguments = [],
            variant = "host_release",
            in_checkout = False,
        ),
    )
    return unittest.end(env)

_view_words_test = unittest.make(_view_words_test_impl)

def _in_checkout_words_test_impl(ctx):
    env = unittest.begin(ctx)

    # The program's own option comes ahead of the script.
    asserts.equals(
        env,
        [
            "..\\cpython3\\bin\\python3",
            "-B",
            "build_defs\\testing\\checkout_script_run.py",
            "--in-checkout",
            "engine/src/flutter/tools/gn_test.py",
            "engine/src/out/host_debug_unopt",
            "-v",
        ],
        checkout_script_batch_words(
            python = _PYTHON,
            runner = _RUNNER,
            script = "engine/src/flutter/tools/gn_test.py",
            build_directory = "engine/src/out/host_debug_unopt",
            arguments = ["-v"],
            variant = "host_debug_unopt",
            in_checkout = True,
        ),
    )
    return unittest.end(env)

_in_checkout_words_test = unittest.make(_in_checkout_words_test_impl)

def _executable_file_name_test_impl(ctx):
    env = unittest.begin(ctx)

    # GN's name of a suite's executable (flutter_cc_test's executable_name)
    # with the extension the binary has: Windows', and none elsewhere.
    asserts.equals(env, "flutter_windows_unittests.exe", executable_file_name("flutter_windows_unittests", "exe"))
    asserts.equals(env, "flutter_windows_unittests", executable_file_name("flutter_windows_unittests", ""))
    return unittest.end(env)

_executable_file_name_test = unittest.make(_executable_file_name_test_impl)

def batch_launcher_test_suite(name):
    unittest.suite(
        name,
        _batch_file_test,
        _view_words_test,
        _in_checkout_words_test,
        _executable_file_name_test,
    )
