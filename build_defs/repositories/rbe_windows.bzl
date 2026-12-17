# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The Windows workers of Flutter's RBE instance, as an execution platform.

GN's Windows builds compile through reclient on Windows workers of the
instance, which they name by the `platform=` line of a rewrapper
configuration that gclient's use_rbe syncs into the checkout
(flutter/build/rbe/rewrapper-windows-x64.cfg): a comma-separated list of
properties, the workers' container image among them. The file is an
internal package's, and so are its values; a Linux worker's image is a
public one and stands in the root .bazelrc.

So this repository reads the line on the machine and writes a platform,
`:workers` -- Windows on x64, with the line's properties as its
`exec_properties` -- and the root .bazelrc's build:rbe_win names that
platform by its label. The values are then in no file of the repository, on
no command line and in no rc file. What a build prints has a label and no
more: its command, the options `--announce_rc` lists, the execution
platform of a command it shows (`--subcommands`, a failed action under
`--verbose_failures`), toolchain resolution's debug lines; nor are the
values in its build events. Two things do have them, and are not for a
public log under that config: `bazel aquery`, whose `ExecutionInfo` of an
action lists the platform's properties, and an execution log
(`--execution_log_json_file` and its kin).

Where the line is not there to read -- a checkout synced without use_rbe
-- there are no workers to name: `:workers` is then a target that fails,
with the reason, when a build asks for it.
"""

load(":repositories.bzl", "checkout_root")

# The rewrapper configuration of GN's Windows builds.
_CFG = "engine/src/flutter/build/rbe/rewrapper-windows-x64.cfg"

_HEADER = "# The Windows workers of Flutter's RBE instance (build_defs/repositories/rbe_windows.bzl).\n"

_PLATFORM = _HEADER + """# The properties are those of the machine's reclient configuration: not for a log.

package(default_visibility = ["//visibility:public"])

platform(
    name = "workers",
    constraint_values = [
        "@platforms//cpu:x86_64",
        "@platforms//os:windows",
    ],
    exec_properties = %s,
)
"""

_UNAVAILABLE = _HEADER + """# This checkout does not name them: the target fails when a build asks for it.

load(":unavailable.bzl", "unavailable")

package(default_visibility = ["//visibility:public"])

unavailable(name = "workers")
"""

_UNAVAILABLE_BZL = """\"\"\"What stands for the workers' platform in a checkout that does not name them.\"\"\"

def _unavailable_impl(_ctx):
    fail(%s)

unavailable = rule(implementation = _unavailable_impl)
"""

_REASON = ("this checkout does not name the Windows workers of Flutter's RBE instance, so a build " +
           "has none to run on (--config=rbe_win): %s, which gclient's use_rbe syncs, is not there " +
           "or has no `platform=` line") % _CFG

def platform_properties(text):
    """The properties of a rewrapper configuration's `platform=` line.

    Args:
      text: The configuration file's text.

    Returns:
      A dict of the line's properties, in its order; empty without such a line.
    """
    for line in text.splitlines():
        if not line.startswith("platform="):
            continue
        properties = {}
        for item in line[len("platform="):].strip().split(","):
            name, separator, value = item.partition("=")
            if separator and name.strip():
                properties[name.strip()] = value.strip()
        return properties
    return {}

def workers_files(properties):
    """The repository's files for the workers' properties.

    Args:
      properties: What platform_properties read; empty where nothing names the workers.

    Returns:
      A dict of file names and texts: the BUILD file with the platform, or, for no
      properties, with the target that fails and that target's rule.
    """
    if properties:
        return {"BUILD.bazel": _PLATFORM % repr(properties)}
    return {
        "BUILD.bazel": _UNAVAILABLE,
        "unavailable.bzl": _UNAVAILABLE_BZL % repr(_REASON),
    }

def _rbe_windows_impl(rctx):
    cfg = checkout_root(rctx).get_child(_CFG)
    rctx.watch(cfg)
    properties = platform_properties(rctx.read(cfg)) if cfg.exists else {}
    for name, text in workers_files(properties).items():
        rctx.file(name, text)
    rctx.file("REPO.bazel", "")

rbe_windows = repository_rule(
    implementation = _rbe_windows_impl,
    doc = "The Windows workers of Flutter's RBE instance as a platform, from the checkout's reclient " +
          "configuration; a target that fails with the reason where the checkout has none.",
    # A file of the machine, not a download: read anew with every server.
    local = True,
)
