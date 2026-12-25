# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""A pure-Dart package's test, compiled by Bazel and run by the stock `dart test` (dart_test).

`dart test` compiles each test file at run time, in the VM. package:test's
runner has a mode that takes the compile as done -- `--precompiled=<dir>`:
for the test file `<dir>/<path>` it loads the kernel
`<dir>/<path>.vm_test.vm.app.dill`, compiled from a bootstrap that hands
the test's main to test_core's `internalBootstrapVmTest`, with the package
configuration `<dir>/.dart_tool/package_config.json` (test_core's
vm/platform.dart). dart_test writes that bootstrap, compiles it with the
frontend server against the Dart SDK's VM platform kernel (kernel.bzl's
compile_to_kernel, `--target=vm`) and a package configuration over the
package's dependency closure (pub.bzl), and runs the stock runner on it
-- its reporters, `--name`, `--plain-name`, tags, shards.

The runner is package:test's own `bin/test.dart`, compiled once to a
kernel by dart_test_runner (//build_defs/dart:test_runner)
and run as `dart --packages=<its configuration> <runner.dill>
--precompiled=<the runfiles tree> <path>`, not the `dart test` command:
that command is dartdev's, which wants a pubspec.yaml in the working
directory and resolves it with pub -- rewriting .dart_tool/package_config.json
-- before it runs the runner. So nothing is compiled at test time, the
runner included.

The test's package configuration (pub_package_config, runfiles layout)
sits at the runfiles tree's `.dart_tool/package_config.json`, where
precompiled mode reads it for the test's isolate. One dart_test per test
file (dart_tests() declares them over a glob); the test runs from the
runfiles tree's root, so a file the test reads is at its repository path.
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@bazel_skylib//lib:shell.bzl", "shell")
load("@host_platform//:host.bzl", "HOST_DART_SDK", "HOST_OS")
load(
    "//build_defs/dart:kernel.bzl",
    "KERNEL_TOOL_ATTRS",
    "SOURCE_URI_SCHEME",
    "compile_to_kernel",
)
load("//build_defs/dart:pub.bzl", "PubCacheInfo", "PubPackageConfigInfo", "pub_package_config")

# Where test_core's precompiled mode looks for the package configuration.
_PACKAGE_CONFIG = ".dart_tool/package_config.json"

# How the launcher copies a writable directory cheaply: a Mac's cp clones
# the files on APFS (-c: copy-on-write, no space until written -- the
# engine directories are a gigabyte each), GNU cp reflinks where the file
# system can (--reflink=auto) and copies elsewhere.
_CLONE_FLAG = "-c" if HOST_OS == "mac" else "--reflink=auto"

# The launcher's shell function for `writable` (see the attribute): a path
# of the runfiles tree made writable. Its runfiles links are made again from
# the manifest beside the tree (`<test>.runfiles/MANIFEST`: `_main/<path>
# <target>` per file, a directory output as one entry), which an unsandboxed
# test's real runfiles tree needs -- the last run's copies stand there --,
# then a directory is copied beside itself and moved into place: a runfiles
# directory of links with the links followed (cp -RL, as BSD and GNU cp
# both have it); a link to a directory output of the build with that link
# alone followed (-H) and the directory's own links kept -- a framework
# bundle's Versions/Current -> A, which codesign wants as links ("bundle
# format is ambiguous" over their copies). A file's real copy
# is made first, the link removed, the copy made (BSD cp has no
# --remove-destination).
_WRITABLE_FUNCTION = """writable_path() {
  local f="$1" manifest="$root/../MANIFEST" rel target follow
  if [ -f "$manifest" ]; then
    rm -rf "$root/$f"
    while IFS=' ' read -r rel target; do
      rel="${rel#_main/}"
      if [ -n "$target" ]; then
        mkdir -p "$(dirname "$root/$rel")" && ln -sfn "$target" "$root/$rel"
      fi
    done < <(awk -v p="_main/$f" '$1 == p || index($1, p "/") == 1' "$manifest")
  fi
  if [ -d "$root/$f" ]; then
    follow=-L
    if [ -L "$root/$f" ]; then follow=-H; fi
    cp @CLONE@ -R $follow "$root/$f" "$root/$f.writable" && rm -rf "$root/$f" && mv "$root/$f.writable" "$root/$f" && chmod -R u+w "$root/$f"
  elif [ -L "$root/$f" ]; then
    local real
    real="$(readlink -f "$root/$f")" && rm -f "$root/$f" && cp "$real" "$root/$f" && chmod u+w "$root/$f"
  fi
}
"""

ToolEnvironmentInfo = provider(
    doc = "What a test exports for the programs it runs (dart_test's `tools`): variables naming directories of the runfiles, and others.",
    fields = {
        "directories": "Variable name to the Files (directories) it names, joined with ':' in order, each under the runfiles root " +
                       "(LD_LIBRARY_PATH at the runtime sysroot's libraries for a built app to load; Mesa's LIBGL_DRIVERS_PATH).",
        "values": "Variable name to its value, a string in which `$root` is the runfiles root and `$HOME` the test's own " +
                  "home directory (JAVA_HOME at a repository's root; a file: URL into the runfiles; GRADLE_USER_HOME under " +
                  "$HOME). Optional.",
        "setup": "Shell lines the launcher runs after exporting the variables, before the test (a Gradle home's " +
                 "properties file written under $HOME). Optional.",
    },
)

DartTestRunnerInfo = provider(
    doc = "package:test's runner, compiled to a kernel.",
    fields = {
        "kernel": "File: the runner's kernel.",
        "package_config": "File: the runner's package configuration, runfiles layout.",
    },
)

def _dart_test_runner_impl(ctx):
    mains = [f for f in ctx.files.srcs if f.short_path.endswith("/" + ctx.attr.main)]
    if len(mains) != 1:
        fail("%s: srcs should hold one %s, has %d" % (ctx.label, ctx.attr.main, len(mains)))
    kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
    compile_to_kernel(
        ctx,
        main = mains[0],
        out = kernel,
        srcs = depset(ctx.files.srcs, transitive = [ctx.attr.package_config[PubPackageConfigInfo].sources]),
        package_config = ctx.file.package_config,
        platform = ctx.files._vm_platform,
        target = "vm",
    )
    return [
        DefaultInfo(files = depset([kernel])),
        DartTestRunnerInfo(kernel = kernel, package_config = ctx.file.runtime_package_config),
    ]

dart_test_runner = rule(
    implementation = _dart_test_runner_impl,
    doc = "package:test's runner (bin/test.dart) compiled to a kernel, for dart_test to run tests with.",
    attrs = {
        "srcs": attr.label_list(
            allow_files = True,
            mandatory = True,
            doc = "package:test's files (@pub//test:sources).",
        ),
        "main": attr.string(
            default = "bin/test.dart",
            doc = "The runner's entry point among srcs, by its path under the package.",
        ),
        "package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The package configuration for the compile (pub_package_config over `test`, execroot layout).",
        ),
        "runtime_package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The same for the run (runfiles layout).",
        ),
        "_vm_platform": attr.label(
            default = HOST_DART_SDK + "//:vm_platform",
            allow_files = True,
        ),
    } | KERNEL_TOOL_ATTRS,
)

DartTestPreludeInfo = provider(
    doc = "A kernel of the libraries a package's tests share, for their compiles to start from.",
    fields = {"kernel": "File: the prelude's kernel."},
)

def _dart_test_prelude_impl(ctx):
    main = ctx.actions.declare_file(ctx.label.name + ".prelude.dart")
    ctx.actions.write(main, "\n".join([
        "// Generated by dart_test_prelude (build_defs/dart/dart_test.bzl):",
        "// the libraries the tests share, compiled once.",
    ] + ["import '%s';" % uri for uri in ctx.attr.imports] + ["", "void main() {}", ""]))
    kernel = ctx.actions.declare_file(ctx.label.name + ".dill")
    compile_to_kernel(
        ctx,
        main = main,
        out = kernel,
        srcs = depset(
            ctx.files.srcs,
            transitive = [ctx.attr.package_config[PubPackageConfigInfo].sources] +
                         [dep[DefaultInfo].files for dep in ctx.attr.deps],
        ),
        package_config = ctx.file.package_config,
        platform = ctx.files._vm_platform,
        args = ctx.attr.compile_args,
        target = "vm",
    )
    return [
        DefaultInfo(files = depset([kernel])),
        DartTestPreludeInfo(kernel = kernel),
    ]

dart_test_prelude = rule(
    implementation = _dart_test_prelude_impl,
    doc = "The libraries a package's tests share, compiled once for the VM, for their compiles to start from " +
          "(the frontend server's --initialize-from-dill): a tool's whole library in 25 s once rather than per test.",
    attrs = {
        "imports": attr.string_list(
            mandatory = True,
            doc = "The libraries, as the tests import them (`package:flutter_tools/executable.dart`).",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "Other files the imports reach.",
        ),
        "deps": attr.label_list(
            allow_files = True,
            doc = "Other files the compile may read besides the configuration's packages.",
        ),
        "compile_args": attr.string_list(
            doc = "Further frontend server arguments, the same as the tests'.",
        ),
        "package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The package configuration for the compile (pub_package_config, execroot layout).",
        ),
        "_vm_platform": attr.label(
            default = HOST_DART_SDK + "//:vm_platform",
            allow_files = True,
        ),
    } | KERNEL_TOOL_ATTRS,
)

def _dart_vm_kernel_impl(ctx):
    kernel = ctx.actions.declare_file(ctx.attr.out or ctx.label.name + ".dill")
    compile_to_kernel(
        ctx,
        main = ctx.file.main,
        out = kernel,
        srcs = depset(
            ctx.files.srcs,
            transitive = [ctx.attr.package_config[PubPackageConfigInfo].sources] +
                         [dep[DefaultInfo].files for dep in ctx.attr.deps],
        ),
        package_config = ctx.file.package_config,
        platform = ctx.files._vm_platform,
        args = ctx.attr.compile_args,
        target = "vm",
    )
    return [DefaultInfo(files = depset([kernel]))]

dart_vm_kernel = rule(
    implementation = _dart_vm_kernel_impl,
    doc = "A Dart program compiled for the VM against a pub package configuration: a kernel `dart` runs " +
          "(flutter_tools' entry point as bin/cache/flutter_tools.snapshot in the tests' SDK facsimile; the " +
          "SDK's shell script compiles the same entry point with `dart --snapshot` on the first run).",
    attrs = {
        "main": attr.label(
            allow_single_file = [".dart"],
            mandatory = True,
            doc = "The entry point.",
        ),
        "out": attr.string(
            doc = "The kernel's file name; `<name>.dill` by default.",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "Other files the entry point reaches.",
        ),
        "deps": attr.label_list(
            allow_files = True,
            doc = "Other files the compile may read besides the configuration's packages.",
        ),
        "compile_args": attr.string_list(
            doc = "Further frontend server arguments.",
        ),
        "package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The package configuration for the compile (pub_package_config, execroot layout).",
        ),
        "_vm_platform": attr.label(
            default = HOST_DART_SDK + "//:vm_platform",
            allow_files = True,
        ),
    } | KERNEL_TOOL_ATTRS,
)

# What a test that runs in the repository's layout -- the runfiles tree as
# FLUTTER_ROOT, with what it reads of the SDK's cache, the tool and the
# programs it runs: the tests' SDK facsimile -- is given, as attributes:
# dart_test's, and flutter_tool_test's (flutter_tool_test.bzl), whose
# launchers begin alike (sdk_facsimile_environment) over the same runfiles
# (sdk_facsimile_runfiles).
SDK_FACSIMILE_ATTRS = {
    "data": attr.label_list(
        allow_files = True,
        doc = "What the test reads at run time, at its repository path under the runfiles root.",
    ),
    "cache": attr.label_keyed_string_dict(
        allow_files = True,
        doc = "What the test reads of the Flutter SDK's cache (FLUTTER_ROOT/bin/cache): each " +
              "target's files, at their paths within their repository (this repository's: within " +
              "their package), under the directory named (`dart-sdk`); flutter_sdk_cache.bzl.",
    ),
    "pub_cache": attr.label(
        providers = [PubCacheInfo],
        doc = "A pub cache (pub_cache) laid in the runfiles tree as .pub-cache, PUB_CACHE for the " +
              "test: for a test that resolves a project of its own with the real pub.",
    ),
    "cache_files": attr.label_keyed_string_dict(
        allow_files = True,
        doc = "Single files (or directory artifacts) of the SDK's cache, each at the path named under " +
              "bin/cache (`engine.stamp`, which the tool's bootstrap writes; `artifacts/engine/linux-x64`, " +
              "a bundle_directory).",
    ),
    "sdk_files": attr.label_keyed_string_dict(
        allow_files = True,
        doc = "Single files of the SDK laid at the path named under FLUTTER_ROOT in place of the " +
              "repository's own (`bin/flutter`: a launcher of the tool Bazel compiled, where the " +
              "repository's script would bootstrap from the network).",
    ),
    "sdk_trees": attr.label_keyed_string_dict(
        allow_files = True,
        doc = "Trees of the SDK laid under the directory named of FLUTTER_ROOT, each target's files " +
              "at their paths within their repository, as `cache` lays them under bin/cache " +
              "(`@pub_workspace//:pubspecs` at the root: every workspace member's pubspec, for a " +
              "test that runs pub in a member).",
    ),
    "browser": attr.label(
        allow_single_file = True,
        doc = "A browser's executable, exported as CHROME_EXECUTABLE: a browser_launcher " +
              "(//build_defs/web:browser_launcher.bzl; Chrome for Testing at the web engine's pinned version with " +
              "the build's libraries), or the executable itself with `browser_files` carrying its directory.",
    ),
    "browser_files": attr.label_list(
        allow_files = True,
        doc = "The browser's directory, whole (`@chrome//:chrome`): the executable loads its libraries and " +
              "resources from beside itself.",
    ),
    "browser_driver": attr.label(
        allow_single_file = True,
        doc = "The browser's WebDriver executable (a browser_launcher of `@chrome//:chromedriver`, " +
              "or the executable); its directory goes first on PATH, where the web-server device's tests spawn `chromedriver`.",
    ),
    "tools": attr.label_list(
        allow_files = True,
        doc = "Programs the test (or the tool under test) runs by name: each target's files' directories go first " +
              "on PATH, and a target's ToolEnvironmentInfo is exported (//build_defs/desktop:build_tools.bzl's " +
              "linux_build_tools: cmake, ninja, pkg-config and the compilers `flutter build linux` runs).",
    ),
    "display": attr.label(
        allow_single_file = True,
        doc = "An X server taking -displayfd (a display_launcher's Xvfb, //build_defs/web:browser_launcher.bzl): " +
              "started before the test with a screen of its own, DISPLAY exported, stopped after -- for a test " +
              "that runs a desktop app, as xvfb-run would.",
    ),
    "writable": attr.string_list(
        doc = "Paths under FLUTTER_ROOT the tool under test rewrites in place (`pubspec.lock`: pub " +
              "touches the workspace's lock when it resolves a member), copied over their runfiles " +
              "symlinks when the test starts so that the sources stay as they are -- a file, or a whole " +
              "directory (an Xcode project the tool migrates), its links followed -- which also " +
              "serves a script that resolves its own symlink to find FLUTTER_ROOT (xcode_backend.sh), " +
              "and a package the tool wants in one place with its links resolved (an extension's).",
    ),
    "host_tools": attr.bool(
        default = False,
        doc = "Whether the test runs programs of the host by name. On a Mac its PATH then ends in /usr/sbin and " +
              "/sbin, where the system keeps sysctl and its like and which Bazel's test PATH leaves out.",
    ),
    "resolved_tmpdir": attr.bool(
        default = False,
        doc = "Whether TMPDIR is exported with its symbolic links resolved. A Mac's Bazel passes the host's " +
              "through (/var/folders/..., where /var is /private/var), and the tool's tests are written for " +
              "that path (test/src/fs_safety.dart; the Swift Package Manager tests allow `[/private]*` " +
              "before it in Xcode's output, which prints /private/var as /var) -- except tests that compare " +
              "paths under it with ones the tool has resolved (the widget previewer resolves its project " +
              "root): those resolve it. Linux's tests get no TMPDIR and use the sandbox's own /tmp.",
    ),
    "runtime_package_config": attr.label(
        allow_single_file = True,
        mandatory = True,
        providers = [PubPackageConfigInfo],
        doc = "The package configuration for the run (pub_package_config, runfiles layout, " +
              "written for `<this package>/.dart_tool/package_config.json`, where the run " +
              "places it): the test's packages and package:test's.",
    ),
    # The command-line SDK: `dart` with the snapshots and libraries it loads.
    "_sdk": attr.label(
        default = HOST_DART_SDK + "//:dart",
        allow_files = True,
    ),
}

def sdk_facsimile_environment(ctx):
    """The start of a test's launcher: the runfiles tree made the SDK facsimile SDK_FACSIMILE_ATTRS describe.

    Args:
      ctx: the context of a rule with SDK_FACSIMILE_ATTRS.

    Returns:
      The script up to the test's own lines, which begin in the runfiles
      root (`$root`); and what its last command starts with: `exec `, or
      nothing where the script has a display to stop afterwards.
    """

    # The programs the test runs by name (`tools`): their directories first
    # on PATH, and the variables they ask the test to export.
    tool_directories = []
    tool_variables = {}
    tool_values = {}
    tool_setup = []
    for tool in ctx.attr.tools:
        for file in tool[DefaultInfo].files.to_list():
            directory = paths.dirname(file.short_path)
            if directory not in tool_directories:
                tool_directories.append(directory)
        if ToolEnvironmentInfo in tool:
            for variable, files in tool[ToolEnvironmentInfo].directories.items():
                tool_variables.setdefault(variable, []).extend(files)
            if hasattr(tool[ToolEnvironmentInfo], "values") and tool[ToolEnvironmentInfo].values:
                tool_values |= tool[ToolEnvironmentInfo].values
            if hasattr(tool[ToolEnvironmentInfo], "setup") and tool[ToolEnvironmentInfo].setup:
                tool_setup.extend(tool[ToolEnvironmentInfo].setup)
    tools_env = "".join(["export PATH=\"$root/%s:$PATH\"\n" % directory for directory in tool_directories]) + "".join([
        "export %s=\"%s\"\n" % (variable, ":".join(["$root/" + f.short_path for f in files]))
        for variable, files in tool_variables.items()
    ]) + "".join([
        "export %s=\"%s\"\n" % (variable, value)
        for variable, value in tool_values.items()
    ]) + "".join([line + "\n" for line in tool_setup])

    # An X display of the test's own (`display`, an X server taking
    # -displayfd): started before the test, DISPLAY exported, stopped after
    # -- what xvfb-run does for the tests that run a desktop app.
    if ctx.file.display:
        display_env = """display_files="${{TEST_TMPDIR:-$(mktemp -d)}}/display"
mkdir -p "$display_files"
"$root/{display}" -displayfd 3 -screen 0 1280x800x24 -ac -nolisten tcp 3>"$display_files/number" 2>"$display_files/log" &
display_pid=$!
for _ in $(seq 1 200); do [ -s "$display_files/number" ] && break; sleep 0.1; done
[ -s "$display_files/number" ] || {{ echo "{display} reported no display:" >&2; cat "$display_files/log" >&2; exit 1; }}
export DISPLAY=":$(tr -d '\n' < "$display_files/number")"
trap 'kill "$display_pid" 2>/dev/null' EXIT
""".format(display = ctx.file.display.short_path)
        run = ""
    else:
        display_env = ""
        run = "exec "

    # On a Mac, `security` (and so codesign, xcodebuild, and the tool's
    # code-signing lookup) reads the user's keychain search list from
    # ~/Library/Preferences/com.apple.security.plist: under a home of the
    # test's own it sees the System keychain alone, never the login keychain
    # with the developer's identity, so `flutter create` writes no
    # DEVELOPMENT_TEAM and a device build has nothing to sign with (and of a
    # failed device build of a project without a team the tool prints its
    # development-team hint in place of Xcode's output:
    # flutter_build_with_compilation_error_test's ios case).
    # The developer's search list, copied into the test's home, for the tests
    # that build with Xcode outside the sandbox -- they then see the keychains
    # a shell of the developer's sees; the keychains themselves stay
    # where they are. Bazel's test environment carries no HOME, so the
    # developer's home is the account's (dscl's NFSHomeDirectory), and
    # `security` writes the list into an existing ~/Library/Preferences only.
    keychain_env = ""
    if HOST_OS == "mac" and "no-sandbox" in ctx.attr.tags:
        keychain_env = (
            "# The developer's keychain search list, in the test's home (see dart_test.bzl).\n" +
            "if [ -z \"$real_home\" ]; then\n" +
            "  real_home=\"$(/usr/bin/dscl . -read \"/Users/$(/usr/bin/id -un)\" NFSHomeDirectory 2>/dev/null | /usr/bin/sed -e 's/^NFSHomeDirectory: //' || true)\"\n" +
            "fi\n" +
            "if [ -n \"$real_home\" ] && [ -d \"$real_home\" ]; then\n" +
            "  keychains=()\n" +
            "  while IFS= read -r keychain; do\n" +
            "    if [ -n \"$keychain\" ]; then keychains+=(\"$keychain\"); fi\n" +
            "  done < <(HOME=\"$real_home\" /usr/bin/security list-keychains -d user 2>/dev/null | sed -e 's/^[[:space:]]*\"//' -e 's/\"[[:space:]]*$//' || true)\n" +
            "  if [ -n \"${keychains[@]+x}\" ]; then\n" +
            "    mkdir -p \"$HOME/Library/Preferences\"\n" +
            "    /usr/bin/security list-keychains -d user -s \"${keychains[@]}\" 2>/dev/null || true\n" +
            "  fi\n" +
            "fi\n"
        )
    return """#!/bin/bash
set -euo pipefail
root="$PWD"
# The repository's root, for tests that find it there (flutter_tools' read
# FLUTTER_ROOT before deriving it from the script's path): the runfiles
# tree, whose layout is the repository's.
export FLUTTER_ROOT="$root"
{tmpdir_env}# The SDK cache's directory, for a tool under test that writes there
# (Cache.lock opens bin/cache/lockfile); what tests read of it is laid
# in by `cache` and `cache_files`.
mkdir -p "$root/bin/cache"
{pub_cache_env}{tool_env}{host_env}{browser_env}{tools_env}{display_env}{writable}""".format(
        tools_env = tools_env,
        display_env = display_env,
        # A pub cache of the rule's own for a test that runs pub (pub_cache),
        # in the runfiles tree; pub writes nothing to it that is already
        # there.
        pub_cache_env = "export PUB_CACHE=\"$root/.pub-cache\"\n" if ctx.attr.pub_cache else "",
        # When the facsimile holds the tool (sdk_files): the SDK's bin on
        # PATH, as a developer's shell has it (integration tests run
        # `flutter` by name) -- and on a Mac, after it, where the host's
        # CocoaPods is (`pod`, which the tool's Apple builds run: a brew
        # install's /opt/homebrew/bin on Apple silicon or /usr/local/bin
        # on Intel, a gem install's /usr/local/bin; Bazel's test PATH has
        # neither) -- and a home of the test's own for the tool's
        # settings and analytics (`flutter config --enable-...` writes
        # them there; the developer's are not read).
        tool_env = (("export PATH=\"$root/bin:$PATH%s\"\n" % (":/opt/homebrew/bin:/usr/local/bin" if HOST_OS == "mac" else "")) +
                    "real_home=\"${HOME:-}\"\n" +
                    "export HOME=\"${TEST_TMPDIR:-$(mktemp -d)}/home\"\n" +
                    "mkdir -p \"$HOME\"\n" +
                    keychain_env) if [p for p in ctx.attr.sdk_files.values() if p.startswith("bin/")] else "",
        # A test that runs programs of the host by name (host_tools): on
        # a Mac the system's own are in four directories, and Bazel's
        # test PATH has /bin and /usr/bin of them; /usr/sbin and /sbin
        # follow it here (sysctl, which bin/internal/update_dart_sdk.sh
        # asks for the processor: dev/tools' update_dart_sdk_test).
        host_env = "export PATH=\"$PATH:/usr/sbin:/sbin\"\n" if HOST_OS == "mac" and ctx.attr.host_tools else "",
        # The temporary directory with its symbolic links resolved, for
        # the tests that want it so (resolved_tmpdir); the others get the
        # host's as Bazel passes it.
        tmpdir_env = ("# The temporary directory with its symbolic links resolved (resolved_tmpdir).\n" +
                      "if [ -n \"${TMPDIR:-}\" ] && [ -d \"$TMPDIR\" ]; then export TMPDIR=\"$(cd \"$TMPDIR\" && pwd -P)\"; fi\n") if ctx.attr.resolved_tmpdir else "",
        # The browser the test drives, by the variable the tool and the web
        # engine's test runner both read, and its driver's directory on
        # PATH (the web-server device's tests spawn `chromedriver`). A
        # file of another repository lies under `../<repository>/`, which
        # short_path says.
        browser_env = ("export CHROME_EXECUTABLE=\"$root/%s\"\n" % ctx.file.browser.short_path if ctx.file.browser else "") +
                      ("export PATH=\"$root/%s:$PATH\"\n" % paths.dirname(ctx.file.browser_driver.short_path) if ctx.file.browser_driver else ""),
        # Files the tool rewrites in place (pub touches the workspace's
        # lock), copied over their symlinks into the writable runfiles
        # tree so that the source stays as it is -- or whole directories
        # of them (an Xcode project the tool migrates), their trees
        # copied with the links followed. An unsandboxed test runs in
        # the real runfiles tree, where the last run's copies would
        # stand: each path's links are made again from the runfiles
        # manifest first (every file of the tree, or a directory output
        # as one entry), so that a run starts from the sources as they
        # are.
        writable = (_WRITABLE_FUNCTION.replace("@CLONE@", _CLONE_FLAG) if ctx.attr.writable else "") + "".join([
            "writable_path \"{f}\"\n".format(f = f)
            for f in ctx.attr.writable
        ]),
    ), run

def sdk_facsimile_runfiles(ctx, files, symlinks = {}):
    """The runfiles of a test in the SDK facsimile SDK_FACSIMILE_ATTRS describe.

    Args:
      ctx: the context of a rule with SDK_FACSIMILE_ATTRS.
      files: the rule's own files, at their repository paths.
      symlinks: the rule's own files that lie elsewhere in the runfiles
        than at their repository paths: path under the workspace's
        runfiles to File.

    Returns:
      The runfiles: those files, the data, the SDK, the cache's paths, the
      runtime package configuration at this package's .dart_tool/ with its
      packages, and the runfiles of the browser, the tools and the display.
    """

    # The SDK cache's paths under FLUTTER_ROOT/bin/cache (as flutter_test lays
    # them): each tree's files at their paths within their repository -- or,
    # for this repository's, within their package -- under the directory
    # named; each file at the path named. sdk_trees the same under
    # FLUTTER_ROOT itself, where the runfiles tree's own files win (a
    # workspace member's pubspec among the data, and again in
    # @pub_workspace).
    runtime = ctx.attr.runtime_package_config
    regular = files + ctx.files.data + ctx.files._sdk
    present = {}
    if ctx.attr.sdk_trees:
        present = {file.short_path: True for file in regular + runtime[PubPackageConfigInfo].sources.to_list()}
        for dep in ctx.attr.data:
            for file in dep[DefaultInfo].default_runfiles.files.to_list():
                present[file.short_path] = True
    cache = {}

    def lay(target, directory, unless_present = False):
        for file in target[DefaultInfo].files.to_list():
            path = file.short_path
            if path.startswith("../"):
                path = path.split("/", 2)[2]
            if target.label.package:
                path = paths.relativize(path, target.label.package)
            path = paths.join(directory, path) if directory else path
            if unless_present and path in present:
                continue
            cache[path] = file

    for target, directory in ctx.attr.cache.items():
        lay(target, paths.join("bin/cache", directory))
    for target, directory in ctx.attr.sdk_trees.items():
        lay(target, directory, unless_present = True)
    for target, path in ctx.attr.cache_files.items():
        files = target[DefaultInfo].files.to_list()
        if len(files) != 1:
            fail("%s: cache_files: %s should be one file" % (ctx.label, target.label))
        cache[paths.join("bin/cache", path)] = files[0]
    for target, path in ctx.attr.sdk_files.items():
        files = target[DefaultInfo].files.to_list()
        if len(files) != 1:
            fail("%s: sdk_files: %s should be one file" % (ctx.label, target.label))
        cache[path] = files[0]
    if ctx.attr.pub_cache:
        for path, file in ctx.attr.pub_cache[PubCacheInfo].entries.items():
            cache[paths.join(".pub-cache", path)] = file
    runfiles = ctx.runfiles(
        files = regular + ctx.files.browser + ctx.files.browser_files + ctx.files.browser_driver + ctx.files.tools + ctx.files.display,
        # The runtime configuration at the package's .dart_tool/, where `dart
        # test --precompiled` reads it from the working directory and a tool
        # under test looks for its own (flutter_tools' template images);
        # pub_package_config writes its root URIs for that location.
        symlinks = {paths.join(ctx.label.package, _PACKAGE_CONFIG): ctx.file.runtime_package_config} | cache | symlinks,
        # The test's packages, for what it reads of them at run time.
        transitive_files = runtime[PubPackageConfigInfo].sources,
    )
    for dep in ctx.attr.data:
        runfiles = runfiles.merge(dep[DefaultInfo].default_runfiles)

    # A browser_launcher's runfiles: the browser's (or the driver's)
    # directory and the libraries its script puts on LD_LIBRARY_PATH; the
    # tools' and the display's likewise.
    for target in [ctx.attr.browser, ctx.attr.browser_driver, ctx.attr.display] + ctx.attr.tools:
        if target:
            runfiles = runfiles.merge(target[DefaultInfo].default_runfiles)
    return runfiles

def _dart_test_impl(ctx):
    test = ctx.file.test
    if test.dirname != ctx.label.package and not test.dirname.startswith(ctx.label.package + "/"):
        fail("%s: the test %s must be in this package: the kernel is written beside it" % (ctx.label, test.short_path))

    # test_core's names: `<test>.vm_test.dart` beside the test, its kernel
    # `<test>.vm_test.vm.app.dill` (the `.dart` of the test's name kept).
    # Those are named for the file, not the target: a second target of the
    # same file (dart_tests' `suffix`) would declare the same two outputs,
    # and Bazel refuses two different actions for one output as soon as both
    # targets are in a build. Such a target (`own_outputs`) declares them
    # under a directory of its own name, and its runfiles lay the kernel
    # beside the test, where the runner looks for it.
    relative = test.short_path[len(ctx.label.package) + 1:] if ctx.label.package else test.short_path
    outputs = ctx.label.name + ".precompiled/" if ctx.attr.own_outputs else ""
    bootstrap = ctx.actions.declare_file(outputs + relative + ".vm_test.dart")
    ctx.actions.write(bootstrap, "\n".join([
        "// Generated by dart_test (build_defs/dart/dart_test.bzl):",
        "// %s under `dart test --precompiled`." % test.short_path,
        "import 'dart:isolate';",
        "",
        "import 'package:test_core/src/bootstrap/vm.dart';",
        "",
        "import '%s:///%s' as test;" % (SOURCE_URI_SCHEME, test.path),
        "",
        "void main(List<String> _, SendPort sendPort) {",
        "  internalBootstrapVmTest(() => test.main, sendPort);",
        "}",
        "",
    ]))
    kernel = ctx.actions.declare_file(outputs + relative + ".vm_test.vm.app.dill")
    prelude = ctx.attr.prelude[DartTestPreludeInfo].kernel if ctx.attr.prelude else None
    compile_to_kernel(
        ctx,
        main = bootstrap,
        out = kernel,
        srcs = depset(
            [test] + ctx.files.srcs,
            transitive = [ctx.attr.package_config[PubPackageConfigInfo].sources] +
                         [dep[DefaultInfo].files for dep in ctx.attr.deps],
        ),
        package_config = ctx.file.package_config,
        platform = ctx.files._vm_platform,
        args = ctx.attr.compile_args + (
            # Start from the prelude's kernel: the frontend server's
            # incremental mode, initialized from it, reuses its libraries.
            ["--incremental", "--initialize-from-dill", prelude.path] if prelude else []
        ),
        extra_inputs = [prelude] if prelude else [],
        target = "vm",
    )

    dart = [f for f in ctx.files._sdk if f.short_path.endswith("/bin/dart")]
    if len(dart) != 1:
        fail("%s: the SDK should hold one bin/dart" % ctx.label)
    runner = ctx.attr._runner[DartTestRunnerInfo]

    environment, run = sdk_facsimile_environment(ctx)
    launcher = ctx.actions.declare_file(ctx.label.name + ".launcher.sh")

    # The working directory: the BUILD file's package, which is the pub
    # package's root when the file sits there (dev/snippets) -- `dart test`
    # runs from the package, and tests read `data/`, `test/fixtures/` relative
    # to it. The kernel sits beside the test, so --precompiled is the same
    # directory.
    ctx.actions.write(
        output = launcher,
        content = environment + """cd "{package}"
# The runner's JSON reporter to Bazel's undeclared outputs
# (test.outputs/test_results.json), as `dart test --file-reporter=json:`
# writes it, for dev/bots' ResultDB reporting of a shard under Bazel
# (test.dart --bazel). An array that may be empty, as bash 3.2 allows it.
results=()
if [ -n "${{TEST_UNDECLARED_OUTPUTS_DIR:-}}" ]; then
  results=("--file-reporter=json:$TEST_UNDECLARED_OUTPUTS_DIR/test_results.json")
fi
{run}"$root/{dart}" --packages="$root/{runner_config}" "$root/{runner}" --precompiled="$PWD" {args} ${{results[@]+"${{results[@]}}"}} "{test}" "$@"
""".format(
            run = run,
            package = ctx.label.package or ".",
            dart = dart[0].short_path,
            runner_config = runner.package_config.short_path,
            runner = runner.kernel.short_path,
            # Each argument as one shell word (a `--name` regular expression
            # has spaces and parentheses).
            args = " ".join([shell.quote(arg) for arg in ctx.attr.runner_args]),
            test = relative,
        ),
        is_executable = True,
    )
    if ctx.attr.own_outputs:
        runfiles = sdk_facsimile_runfiles(
            ctx,
            [test, runner.kernel, runner.package_config],
            symlinks = {paths.join(ctx.label.package, relative + ".vm_test.vm.app.dill"): kernel},
        )
    else:
        runfiles = sdk_facsimile_runfiles(ctx, [kernel, test, runner.kernel, runner.package_config])
    return [DefaultInfo(executable = launcher, runfiles = runfiles)]

dart_test = rule(
    implementation = _dart_test_impl,
    test = True,
    doc = "A test file of a pure-Dart package, compiled by the frontend server and run by `dart test --precompiled`.",
    attrs = {
        "test": attr.label(
            allow_single_file = [".dart"],
            mandatory = True,
            doc = "The test file, in this package.",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "Other files of the test directory it imports (helpers beside it).",
        ),
        "deps": attr.label_list(
            allow_files = True,
            doc = "Other files the compile may read besides the configuration's packages.",
        ),
        "prelude": attr.label(
            providers = [DartTestPreludeInfo],
            doc = "The kernel the compile starts from (dart_test_prelude), compiled with the same " +
                  "configuration and arguments; none compiles the test from scratch.",
        ),
        "compile_args": attr.string_list(
            doc = "Further frontend server arguments for the compile.",
        ),
        "runner_args": attr.string_list(
            doc = "Further runner arguments (`--reporter=expanded`), before the test's path; " +
                  "the test's own `args` follow it.",
        ),
        "own_outputs": attr.bool(
            doc = "Declare the test's bootstrap and kernel under a directory named for the target rather than " +
                  "beside the test file, and lay the kernel beside the test in the runfiles: for a second target " +
                  "of a file in the package (dart_tests' `suffix`), whose outputs would otherwise be the first's.",
        ),
        "package_config": attr.label(
            allow_single_file = True,
            mandatory = True,
            providers = [PubPackageConfigInfo],
            doc = "The package configuration for the compile (pub_package_config, execroot layout).",
        ),
        "_vm_platform": attr.label(
            default = HOST_DART_SDK + "//:vm_platform",
            allow_files = True,
        ),
        "_runner": attr.label(
            default = "//build_defs/dart:test_runner",
            providers = [DartTestRunnerInfo],
        ),
    } | SDK_FACSIMILE_ATTRS | KERNEL_TOOL_ATTRS,
)

def dart_test_tags(test, tags = [], network = False, local = False, unsandboxed = [], host = []):
    """The tags of one test file of a dart_tests suite: where it runs, and whether it has the network.

    Off the remote workers (build:rbe), which have no network, no browser's
    display and nothing of the host: a test that may reach the network,
    drives a browser or a display, runs a tool of the host, or runs outside
    the sandbox (`no-remote-exec`). The rest -- the hermetic Dart tests --
    run there. A test that may not reach the network is `block-network`
    wherever it runs.

    Args:
      test: the test file.
      tags: the suite's tags.
      network: dart_tests' `network`: True for every file of the suite, or
        the list of the files that may reach the network.
      local: whether every file of the suite stays on the machine for what
        the suite gives its tests: a browser, a display, tools of the host.
      unsandboxed: dart_tests' `unsandboxed` files.
      host: dart_tests' `host` files.

    Returns:
      the file's tags, the suite's own first.
    """
    suite_network = network == True
    on_network = suite_network or (type(network) == type([]) and test in network)
    suite_local = local or suite_network
    result = list(tags)
    if suite_local:
        result.append("no-remote-exec")
    if not on_network:
        result.append("block-network")
    if test in unsandboxed:
        result.append("no-sandbox")
    if not suite_local and (on_network or test in unsandboxed or test in host):
        result.append("no-remote-exec")
    return result

def dart_tests(name, tests, size = "medium", tags = [], network = False, large = [], sizes = {}, flaky = [], cases = {}, unsandboxed = [], resolved_tmpdir = [], host = [], runner_args = [], suffix = "", **kwargs):
    """One dart_test per test file, and a test_suite of them.

    Args:
      name: the suite's name.
      tests: the test files (a glob of `*_test.dart`).
      size: each test's size.
      tags: each test's tags.
      network: whether the tests may reach the network; `block-network`
        otherwise. True for every file of the suite, or the list of the
        files that may: only those stay on the machine (`no-remote-exec`)
        and unblocked, the suite's other files are hermetic.
      large: test files given the large size (a 15-minute timeout rather
        than medium's 5) whatever `size` says: the few that run the real
        pub or the analyzer over whole projects.
      sizes: test files given a size of their own (`enormous`, an hour:
        create_test, which creates, analyzes and tests some hundred
        projects through the tool).
      flaky: test files Bazel retries (a test with a timeout of its own
        inside, which a loaded machine overruns).
      cases: test files to a regular expression of the cases to run of them
        (`dart test --name`), for a file whose other cases want what the
        host cannot give (the apk cases of two native-asset files: Android's
        artifacts, SDK and Gradle); the rest run whole.
      unsandboxed: test files run outside Bazel's sandbox (`no-sandbox`): the
        tool's Apple builds run xcodebuild, which runs sandbox-exec itself,
        and a sandbox inside the sandbox is refused.
      resolved_tmpdir: test files given TMPDIR with its symbolic links
        resolved (dart_test's resolved_tmpdir): the tool's widget_preview
        tests.
      host: test files that run on the machine alone, never on a remote
        worker (`no-remote-exec`) when the rest of the suite does
        (build:rbe): those that run a program of the host by name
        (dev/tools' engine-version tests run `git`, which a worker's image
        lacks) or time themselves against the machine (devicelab's
        runner_test starts thirty Dart VMs at once and gives them a minute,
        which two vCPUs overrun). They get dart_test's host_tools: on a
        Mac, the system's /usr/sbin and /sbin on PATH.
      runner_args: further runner arguments for every file.
      suffix: appended to each file's target name (which is the file's path
        otherwise), for a second suite over some of the same files: the
        tool's apple_signed_shard, which runs whole two files whose other
        cases the apple shard runs. Its targets get dart_test's
        own_outputs, so that a file's two targets can be in one build.
      **kwargs: dart_test's attributes, the same for every file.
    """

    for test in (network if type(network) == type([]) else []):
        if test not in tests:
            fail("dart_tests %s: `network` names %s, which is not one of the suite's tests" % (name, test))

    # A suite whose tests drive a browser or a display, or run tools of the
    # host, stays off the remote workers whole (dart_test_tags).
    local = any([kwargs.get(key) for key in ("browser", "browser_driver", "browser_files", "display", "tools")])
    targets = []
    for test in tests:
        test_name = test.removesuffix(".dart").replace("/", "_") + suffix
        dart_test(
            name = test_name,
            test = test,
            size = sizes.get(test, "large" if test in large else size),
            tags = dart_test_tags(test, tags, network, local, unsandboxed, host),
            flaky = test in flaky,
            resolved_tmpdir = test in resolved_tmpdir,
            host_tools = test in host,
            runner_args = runner_args + (["--name=" + cases[test]] if test in cases else []),
            # A suite with a suffix is a second suite over files that may
            # have targets already: its targets keep their compiles' outputs
            # apart from those.
            own_outputs = suffix != "",
            **kwargs
        )
        targets.append(":" + test_name)
    native.test_suite(name = name, tests = targets, tags = tags)

def dart_package_tests(
        name,
        package,
        tests,
        srcs = [],
        data = [],
        packages = {},
        roots = [],
        dev_roots = None,
        without = [],
        imports = [],
        compile_args = [],
        **kwargs):
    """A pure-Dart package's tests, from the BUILD file of the package itself: the configurations and one dart_test per file.

    Args:
      name: the suite's name.
      package: the package's name (its pubspec's); its files are this
        package's `sources` filegroup.
      tests: the test files (a glob of `test/**/*_test.dart`).
      srcs: the test tree's other Dart files, which tests import.
      data: what the tests read at run time.
      packages: workspace packages the tests reach besides the package
        itself: each one's files to its name, as pub_package_config takes
        them.
      roots: packages whose dependencies the configurations cover besides
        the package and `test` (whose runner runs the tests).
      dev_roots: packages whose dev dependencies they cover; the package
        itself by default.
      without: packages of the closure left out.
      imports: libraries the tests share, compiled once into a prelude the
        tests' compiles start from (`package:<package>/<package>.dart`);
        none compiles each test from scratch.
      compile_args: further frontend server arguments, for the prelude and
        the tests alike.
      **kwargs: dart_tests' other arguments (size, large, sizes, flaky, cases, unsandboxed, resolved_tmpdir,
        host, suffix, tags, network, runner_args, deps, cache, cache_files, sdk_files, sdk_trees, writable,
        pub_cache, browser, browser_files, browser_driver, tools, display).
    """
    workspace_packages = {":sources": package} | packages
    config_roots = [package, "test"] + roots
    config_dev_roots = [package] if dev_roots == None else dev_roots
    pub_package_config(
        name = name + "_package_config",
        out = name + "_package_config.json",
        dev_roots = config_dev_roots,
        packages = workspace_packages,
        roots = config_roots,
        without = without,
    )
    pub_package_config(
        name = name + "_runtime_package_config",
        out = name + "_runtime_package_config.json",
        dev_roots = config_dev_roots,
        layout = "runfiles",
        location = paths.join(native.package_name(), ".dart_tool/package_config.json"),
        packages = workspace_packages,
        roots = config_roots,
        without = without,
    )
    prelude = None
    if imports:
        dart_test_prelude(
            name = name + "_prelude",
            imports = imports,
            compile_args = compile_args,
            package_config = ":" + name + "_package_config",
        )
        prelude = ":" + name + "_prelude"
    dart_tests(
        name = name,
        tests = tests,
        srcs = srcs,
        data = data,
        compile_args = compile_args,
        prelude = prelude,
        package_config = ":" + name + "_package_config",
        runtime_package_config = ":" + name + "_runtime_package_config",
        **kwargs
    )
