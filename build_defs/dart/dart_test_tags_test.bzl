# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of dart_test.bzl's dart_test_tags: where a file of a dart_tests suite runs, and whether it has the network."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":dart_test.bzl", "dart_test_tags")

_A = "test/a_test.dart"
_B = "test/b_test.dart"

def _hermetic_suite_test_impl(ctx):
    env = unittest.begin(ctx)

    # A suite that says nothing: every file may run on a worker, without the
    # network.
    asserts.equals(env, ["block-network"], dart_test_tags(_A))
    asserts.equals(env, ["block-network"], dart_test_tags(_A, network = []))

    # The suite's own tags come first.
    asserts.equals(env, ["manual", "block-network"], dart_test_tags(_A, tags = ["manual"]))
    return unittest.end(env)

_hermetic_suite_test = unittest.make(_hermetic_suite_test_impl)

def _network_suite_test_impl(ctx):
    env = unittest.begin(ctx)

    # `network = True`: every file on the machine, with the network.
    asserts.equals(env, ["no-remote-exec"], dart_test_tags(_A, network = True))
    asserts.equals(env, ["manual", "no-remote-exec"], dart_test_tags(_A, tags = ["manual"], network = True))
    return unittest.end(env)

_network_suite_test = unittest.make(_network_suite_test_impl)

def _network_files_test_impl(ctx):
    env = unittest.begin(ctx)

    # `network` names files: those alone are on the machine with the
    # network; the suite's other files stay hermetic.
    asserts.equals(env, ["no-remote-exec"], dart_test_tags(_B, network = [_B]))
    asserts.equals(env, ["block-network"], dart_test_tags(_A, network = [_B]))
    asserts.equals(env, ["manual", "no-remote-exec"], dart_test_tags(_B, tags = ["manual"], network = [_B]))
    return unittest.end(env)

_network_files_test = unittest.make(_network_files_test_impl)

def _local_suite_test_impl(ctx):
    env = unittest.begin(ctx)

    # A suite with a browser, a display or tools of the host: every file on
    # the machine, and the network as `network` says.
    asserts.equals(env, ["no-remote-exec", "block-network"], dart_test_tags(_A, local = True))
    asserts.equals(env, ["no-remote-exec"], dart_test_tags(_A, network = True, local = True))
    asserts.equals(env, ["no-remote-exec"], dart_test_tags(_B, network = [_B], local = True))
    asserts.equals(env, ["no-remote-exec", "block-network"], dart_test_tags(_A, network = [_B], local = True))
    return unittest.end(env)

_local_suite_test = unittest.make(_local_suite_test_impl)

def _host_and_unsandboxed_test_impl(ctx):
    env = unittest.begin(ctx)

    # A `host` file stays on the machine, without the network; the others
    # do not.
    asserts.equals(env, ["block-network", "no-remote-exec"], dart_test_tags(_A, host = [_A]))
    asserts.equals(env, ["block-network"], dart_test_tags(_B, host = [_A]))

    # So does an unsandboxed one, outside the sandbox.
    asserts.equals(env, ["block-network", "no-sandbox", "no-remote-exec"], dart_test_tags(_A, unsandboxed = [_A]))
    asserts.equals(env, ["no-remote-exec", "no-sandbox"], dart_test_tags(_A, network = True, unsandboxed = [_A]))

    # A file named twice over is tagged once.
    asserts.equals(env, ["no-remote-exec"], dart_test_tags(_A, network = [_A], host = [_A]))
    asserts.equals(env, ["no-remote-exec", "block-network"], dart_test_tags(_A, local = True, host = [_A]))
    return unittest.end(env)

_host_and_unsandboxed_test = unittest.make(_host_and_unsandboxed_test_impl)

def dart_test_tags_test_suite(name):
    """The unit tests of dart_test_tags.

    Args:
      name: the suite's name.
    """
    unittest.suite(
        name,
        _hermetic_suite_test,
        _network_suite_test,
        _network_files_test,
        _local_suite_test,
        _host_and_unsandboxed_test,
    )
