# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A program of the machine, by name on a test's PATH, on the machine's own libraries (host_program).

A test that runs the flutter tool for the Linux desktop has the build's
runtime libraries first for every program it starts (linux_build_tools'
ToolEnvironmentInfo: LD_LIBRARY_PATH at the runtime sysroot, and Mesa's,
GLVND's and GIO's variables): what the build brings runs on what the build
brings. Two devicelab tasks start a program the build does not bring, by
name -- a D-Bus session daemon, a window manager. That program is the
machine's, linked against the machine's libraries, and on the sysroot's it
does not start (dbus-daemon: "version `LIBDBUS_PRIVATE_...' not found").

host_program writes a script in the program's name, for a test's `tools`.
The script takes the build's library variables out of the environment and
runs the machine's program of that name: the first on PATH that is not the
script itself. What that program starts in turn -- the services a D-Bus
daemon activates -- runs without the build's libraries too. On a machine
without the program the script says so and exits with 127.

    host_program(name = "host_dbus_daemon", program = "dbus-daemon")
    flutter_tool_facsimile(..., tools = [":linux_build_tools", ":host_dbus_daemon"])

The target's file is the script, at `<name>/bin/<program>`.
"""

load("//build_defs/web:browser_launcher.bzl", "BrowserLibrariesInfo")

def _variables(libraries):
    """The variables the script takes out of the environment: LD_LIBRARY_PATH, and the libraries' own."""
    return ["LD_LIBRARY_PATH"] + sorted(libraries.environment.keys())

def _host_program_impl(ctx):
    program = ctx.attr.program
    if not program or "/" in program or " " in program:
        fail("%s: a program is named as PATH finds it, not \"%s\"" % (ctx.label, program))
    script = ctx.actions.declare_file("%s/bin/%s" % (ctx.label.name, program))
    ctx.actions.write(script, """#!/bin/bash
# {label}: the machine's {program}, on the machine's libraries.
found=""
IFS=: read -ra directories <<< "${{PATH:-}}"
for directory in "${{directories[@]}}"; do
  candidate="${{directory:-.}}/{program}"
  if [ -f "$candidate" ] && [ -x "$candidate" ] && ! [ "$candidate" -ef "$0" ]; then
    found="$candidate"
    break
  fi
done
if [ -z "$found" ]; then
  echo "{label}: this machine has no {program} on PATH" >&2
  exit 127
fi
unset {variables}
exec "$found" "$@"
""".format(
        label = ctx.label,
        program = program,
        variables = " ".join(_variables(ctx.attr.libraries[BrowserLibrariesInfo])),
    ), is_executable = True)
    return [DefaultInfo(files = depset([script]), runfiles = ctx.runfiles(files = [script]))]

host_program = rule(
    implementation = _host_program_impl,
    doc = "A script in a program's name that runs the machine's program of that name without the build's library variables, for a test's PATH.",
    attrs = {
        "program": attr.string(mandatory = True, doc = "The program's name, as PATH finds it (`dbus-daemon`)."),
        "libraries": attr.label(
            default = "//build_defs/web:browser_libraries",
            providers = [BrowserLibrariesInfo],
            doc = "The build's runtime libraries, whose variables the script unsets (a browser_libraries, through the label flag).",
        ),
    },
)
