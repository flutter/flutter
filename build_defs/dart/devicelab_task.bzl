# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A devicelab task that needs no device, as a test (devicelab_task).

dev/devicelab's tasks are programs CI runs one to a builder, through the
package's runner: the devicelab recipe runs `flutter pub get` in
dev/devicelab and then `dart bin/test_runner.dart test -t <task>` there.
The runner starts bin/tasks/<task>.dart, takes its result over the VM
service, runs a failed task again (twice), and says in its last lines
whether the result was flaky. Most tasks drive a phone. Some need none --
the ones that build an app, a plugin or a module with Gradle and look at
what the build made, and the ones that build and run a Linux desktop app
-- and those can run wherever the flutter tool can build for Android, or
for the Linux desktop.

devicelab_task is such a task as a test: the recipe's two commands, run in
dev/devicelab inside the flutter tool's SDK facsimile (a
flutter_tool_facsimile, declared beside the tool; flutter_tool_test.bzl).
The runner and the task find the SDK they drive two directories above
their working directory, and that is the facsimile: its `flutter`, its
`dart`, its engine. The test passes when the runner exits with 0, which it
does when the task succeeded in one of its attempts.

    bazel test --config=prebuilt_engine //dev/devicelab:<task> \\
        --test_env=JAVA_HOME --test_env=ANDROID_HOME

(The two variables are an Android task's; a desktop task needs neither.)

Such a test is a devicelab run and is tagged as one:

- `manual`: no pattern takes it; it runs when it is named.
- `external`: it runs every time. It reads what is no input Bazel knows:
  the network (Gradle's libraries, pub's packages) and programs of the
  machine (an Android task's SDK and JDK; a D-Bus daemon and a window
  manager for two of the desktop tasks).
- `no-remote-exec`: on the machine, for the network and the machine's
  tools.
- `exclusive`: alone. A task on a builder has the machine to itself, and
  so here: an Android task's framework starts the SDK's adb server, which
  listens on the machine's port while the test runs and ends with it, and
  a desktop task waits for a window and for lines of output, which a
  loaded machine delays.
- `cpu:4` and `resources:memory:10240`: the tool, a Gradle daemon, a
  Kotlin daemon and the dex compiler at once, as the flutter tool's own
  tests that build for Android; a desktop task gets the same.

The runner's results file (`--results-file`, which the recipe passes) is
not written here: the runner asks git for the commit it records, and the
facsimile is no git repository. The test leaves the task's result among its
outputs instead (the runner's `--task-result-file`), and the run that
started the test makes the results file of it: dev/devicelab's runner hands
a task that has a test to Bazel (lib/framework/bazel_tasks.dart, through
dev/bots' devicelab_bazel.dart), in the checkout, where git answers.
"""

load(":flutter_tool_test.bzl", "flutter_tool_facsimile_test")

# What every task is tagged with; see above.
_TAGS = [
    "cpu:4",
    "exclusive",
    "external",
    "manual",
    "no-remote-exec",
    "resources:memory:10240",
]

# The file a task's test leaves the task's result in, among its outputs
# (dev/bots' devicelab_bazel.dart reads it by this name).
TASK_RESULT_FILE = "task_result.json"

def devicelab_task_commands(task):
    """The commands of a task's run: the devicelab recipe's own.

    Args:
      task: the task's name (bin/tasks/<task>.dart).

    Returns:
      The lines of the test's launcher, run in dev/devicelab.
    """
    if not task or "/" in task or " " in task or task.endswith(".dart"):
        fail("a devicelab task is named as the runner's -t names it, not \"%s\"" % task)
    return [
        # The workspace's packages, resolved from the facsimile's pub cache:
        # the runner is a program of a workspace member.
        "flutter pub get",
        # The runner, as the recipe starts it -- and told two things a run
        # inside a test needs: not to hand the task to Bazel again, and to
        # leave the task's result among the test's outputs, for the run that
        # started the test (dev/bots' devicelab_bazel.dart) to make the
        # results file of. The runner cannot write that file here: it asks
        # git for the commit it records, and the facsimile is no checkout.
        "dart bin/test_runner.dart test --no-bazel -t %s --task-result-file \"$TEST_UNDECLARED_OUTPUTS_DIR/%s\"" % (task, TASK_RESULT_FILE),
    ]

def devicelab_task_tags(tags = []):
    """The tags of a task's test: the caller's, then a devicelab run's.

    Args:
      tags: the caller's tags.

    Returns:
      The test's tags, each once.
    """
    return list(tags) + [tag for tag in _TAGS if tag not in tags]

def devicelab_task(name, facsimile, data = [], tags = [], **kwargs):
    """A devicelab task that needs no device, as a test.

    Args:
      name: the task's name, as the runner's -t names it
        (bin/tasks/<name>.dart); the test's name.
      facsimile: the SDK facsimile the task runs in (a
        flutter_tool_facsimile with what the task builds for: the Android
        SDK, a JDK).
      data: what the task reads of the repository besides the SDK and the
        devicelab package: a project under dev/integration_tests it builds.
      tags: more tags.
      **kwargs: passed on to the test (flaky, visibility).
    """
    flutter_tool_facsimile_test(
        name = name,
        size = "enormous",
        commands = devicelab_task_commands(name),
        data = ["//dev/devicelab:sources"] + data,
        facsimile = facsimile,
        project = "dev/devicelab",
        tags = devicelab_task_tags(tags),
        target_compatible_with = ["@platforms//os:linux"],
        **kwargs
    )
