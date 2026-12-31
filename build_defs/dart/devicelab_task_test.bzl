# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Unit tests of devicelab_task.bzl: a task's commands and its tags."""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(":devicelab_task.bzl", "TASK_RESULT_FILE", "devicelab_task_commands", "devicelab_task_tags")

def _commands_test_impl(ctx):
    env = unittest.begin(ctx)

    # The recipe's two commands, in its order: the packages, then the
    # runner with the task by name. The runner is told not to hand the task
    # to Bazel again, and to leave the task's result among the test's
    # outputs -- and not to write its results file, which it cannot without
    # git.
    asserts.equals(
        env,
        [
            "flutter pub get",
            "dart bin/test_runner.dart test --no-bazel -t gradle_plugin_light_apk_test --task-result-file \"$TEST_UNDECLARED_OUTPUTS_DIR/task_result.json\"",
        ],
        devicelab_task_commands("gradle_plugin_light_apk_test"),
    )
    asserts.equals(env, "task_result.json", TASK_RESULT_FILE)
    for command in devicelab_task_commands("build_aar_module_test"):
        asserts.false(env, "--results-file" in command, command)
    runner = devicelab_task_commands("build_aar_module_test")[-1]
    asserts.true(env, " --no-bazel " in runner, runner)
    asserts.true(env, " -t build_aar_module_test " in runner, runner)
    return unittest.end(env)

_commands_test = unittest.make(_commands_test_impl)

def _tags_test_impl(ctx):
    env = unittest.begin(ctx)

    # A devicelab run: named to run, run every time, on the machine, alone.
    tags = devicelab_task_tags()
    for tag in ["manual", "external", "no-remote-exec", "exclusive"]:
        asserts.true(env, tag in tags, tag)

    # With the network: Gradle's libraries come from it.
    asserts.false(env, "block-network" in tags)

    # The caller's tags come first, and a tag is there once.
    asserts.equals(env, ["flaky-on-bots"] + tags, devicelab_task_tags(["flaky-on-bots"]))
    again = devicelab_task_tags(["manual", "no-cache"])
    asserts.equals(env, ["manual", "no-cache"], again[:2])
    asserts.equals(env, 1, len([tag for tag in again if tag == "manual"]))
    asserts.equals(env, len(tags) + 1, len(again))
    return unittest.end(env)

_tags_test = unittest.make(_tags_test_impl)

def devicelab_task_test_suite(name):
    """The unit tests of devicelab_task.bzl.

    Args:
      name: the suite's name.
    """
    unittest.suite(
        name,
        _commands_test,
        _tags_test,
    )
