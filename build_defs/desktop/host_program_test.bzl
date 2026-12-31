# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""host_program's tests: its script run on a made-up PATH (host_program_test).

The test makes a directory for "the machine" with a program of the script's
name in it, which writes down its arguments and what it sees of the
variables, and runs the script by name:

- with the machine's directory after the script's on PATH, the build's
  library variables set (the test names them itself: LD_LIBRARY_PATH and
  the variables of the libraries its host_program was given): the
  machine's program runs with the arguments as they were given, without
  those variables, and its exit code is the script's;
- with the script's directory twice before the machine's: the same (the
  script does not find itself);
- without the machine's directory: exit code 127 and a line that names the
  program.

The program under test has a name no machine has, so that the last case
finds none.
"""

load("//build_defs/web:browser_launcher.bzl", "BrowserLibrariesInfo")

def _stub_libraries_impl(ctx):
    return [BrowserLibrariesInfo(
        directories = [],
        environment = {variable: ctx.file.directory for variable in ctx.attr.variables},
        fonts = [],
        font_configuration = None,
        xvfb = None,
        xkb = None,
        xkbcomp = None,
        xkb_bin_directory_preload = None,
    )]

host_program_test_libraries = rule(
    implementation = _stub_libraries_impl,
    doc = "Runtime libraries that are nothing but their variables' names, for host_program_test.",
    attrs = {
        "variables": attr.string_list(mandatory = True, doc = "The variables' names."),
        "directory": attr.label(mandatory = True, allow_single_file = True, doc = "Any file: what each variable names."),
    },
)

_TEST = """#!/bin/bash
# {label}: {script} on a made-up PATH.
set -u
root="${{RUNFILES_DIR:-$0.runfiles}}/{workspace}"
script_directory="$root/{directory}"
machine="$TEST_TMPDIR/machine"
record="$TEST_TMPDIR/record"
mkdir -p "$machine"
cat > "$machine/{program}" << 'MACHINE'
#!/bin/bash
{{
  for argument in "$@"; do echo "argument: [$argument]"; done
{reports}
}} > "$HOST_PROGRAM_TEST_RECORD"
exit 7
MACHINE
chmod +x "$machine/{program}"
failed=0
expect() {{
  if [ "$2" != "$3" ]; then
    echo "$1: expected '$3', got '$2'"
    failed=1
  fi
}}
expected="argument: [one]
argument: [two words]
argument: []
{unset_report}"
run() {{
  rm -f "$record"
  env {assignments} HOST_PROGRAM_TEST_RECORD="$record" PATH="$1" /bin/bash -c '{program} one "two words" ""'
  code=$?
}}
run "$script_directory:$machine"
expect "the machine's program after the script's directory: exit code" "$code" 7
expect "the machine's program after the script's directory: what it saw" "$(cat "$record" 2> /dev/null)" "$expected"
run "$script_directory:$script_directory:$machine"
expect "the script's directory twice: exit code" "$code" 7
expect "the script's directory twice: what it saw" "$(cat "$record" 2> /dev/null)" "$expected"
message="$(env PATH="$script_directory" /bin/bash -c '{program} one' 2>&1)"
expect "no such program on the machine: exit code" "$?" 127
case "$message" in
  *"this machine has no {program} on PATH"*) ;;
  *)
    echo "no such program on the machine: the script said '$message'"
    failed=1
    ;;
esac
exit $failed
"""

def _host_program_test_impl(ctx):
    scripts = ctx.attr.program[DefaultInfo].files.to_list()
    if len(scripts) != 1:
        fail("%s: %s should be one script" % (ctx.label, ctx.attr.program.label))
    script = scripts[0]
    variables = ctx.attr.variables
    launcher = ctx.actions.declare_file(ctx.label.name + ".sh")
    ctx.actions.write(launcher, _TEST.format(
        label = ctx.label,
        script = ctx.attr.program.label,
        workspace = ctx.workspace_name,
        directory = script.short_path.rsplit("/", 1)[0],
        program = script.basename,
        reports = "\n".join(["  echo \"%s: ${%s-unset}\"" % (variable, variable) for variable in variables]),
        unset_report = "\n".join(["%s: unset" % variable for variable in variables]),
        assignments = " ".join(["%s=/of/the/build" % variable for variable in variables]),
    ), is_executable = True)
    return [DefaultInfo(executable = launcher, runfiles = ctx.runfiles(files = [script]))]

host_program_test = rule(
    implementation = _host_program_test_impl,
    test = True,
    doc = "Runs a host_program's script on a made-up PATH: it finds the machine's program and not itself, hands on the arguments " +
          "and the exit code, takes the build's library variables out, and says when the machine has no such program.",
    attrs = {
        "program": attr.label(mandatory = True, doc = "The host_program."),
        "variables": attr.string_list(
            mandatory = True,
            allow_empty = False,
            doc = "The variables the script has to take out of the environment, named here and not read from the rule: " +
                  "LD_LIBRARY_PATH and those of the libraries the host_program was given.",
        ),
    },
)
