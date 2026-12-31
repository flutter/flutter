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
what the build made -- and those can run wherever the flutter tool can
build for Android.

devicelab_task is such a task as a test: the recipe's two commands, run in
dev/devicelab inside the flutter tool's SDK facsimile (a
flutter_tool_facsimile, declared beside the tool; flutter_tool_test.bzl).
The runner and the task find the SDK they drive two directories above
their working directory, and that is the facsimile: its `flutter`, its
`dart`, its engine. The test passes when the runner exits with 0, which it
does when the task succeeded in one of its attempts.

    bazel test --config=prebuilt_engine //dev/devicelab:<task> \\
        --test_env=JAVA_HOME --test_env=ANDROID_HOME

Such a test is a devicelab run and is tagged as one:

- `manual`: no pattern takes it; it runs when it is named.
- `external`: it runs every time. Its Android SDK and its JDK are the
  machine's, and Gradle's libraries come from the network: nothing of that
  is an input Bazel knows.
- `no-remote-exec`: on the machine, for the network and the machine's
  tools.
- `exclusive`: alone. The task's framework starts the SDK's adb server,
  which listens on the machine's port while the test runs and ends with
  it; a task on a builder has the machine to itself, and so here.
- `cpu:4` and `resources:memory:10240`: the tool, a Gradle daemon, a
  Kotlin daemon and the dex compiler at once, as the flutter tool's own
  tests that build for Android.

The runner's results file (`--results-file`, which the recipe passes) is
not written here: the runner asks git for the commit it records, and the
facsimile is no git repository.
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
        "dart bin/test_runner.dart test -t %s" % task,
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
