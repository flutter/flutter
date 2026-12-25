# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of objc_library.bzl: the output group that a build of the compiles alone asks for."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

def _compilation_outputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    # What the target's compiles write, as the actions themselves name it.
    objects = sorted([
        output.path
        for action in analysistest.target_actions(env)
        if action.mnemonic == "ObjcCompile"
        for output in action.outputs.to_list()
        if output.extension == "o"
    ])
    asserts.true(env, objects, "the subject has an Objective-C compile")

    # cc_library's group of the name holds exactly those, so that a build
    # of --output_groups=compilation_outputs runs every compile of the
    # target (and with it whatever makes the headers the compile reads)
    # and no link.
    groups = target[OutputGroupInfo] if OutputGroupInfo in target else struct()
    group = getattr(groups, "compilation_outputs", depset())
    asserts.equals(env, objects, sorted([file.path for file in group.to_list()]))
    return analysistest.end(env)

_compilation_outputs_test = analysistest.make(_compilation_outputs_test_impl)

def objc_library_test_suite(name, subject):
    """The unit tests of objc_library.bzl, on the hosts that compile Objective-C.

    Args:
      name: name of the test suite.
      subject: a flutter_objc_library with a source of its own.
    """
    _compilation_outputs_test(
        name = name + "_compilation_outputs",
        target_compatible_with = ["@platforms//os:macos"],
        target_under_test = subject,
    )
    native.test_suite(
        name = name,
        tests = [":%s_compilation_outputs" % name],
    )
