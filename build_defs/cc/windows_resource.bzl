# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""windows_resource: a resource script compiled for a Windows link, as GN's `rc` tool compiles one.

GN's toolchain for Windows compiles the resource scripts (`.rc`) among a
target's sources and links the results (`.res`) into the target:

    rc.exe /nologo <the target's defines> <its include directories> /fo<out>.res <script>

(build/toolchain/win, through tool_wrapper.py's rc-wrapper). `rc.exe` is the
Windows SDK's, a program of a Windows host. This rule makes the `.res` in
two steps, with programs the clang package has on a Windows host and on a
Linux one:

1. The script goes through the C preprocessor: the cc toolchain's compiler
   (clang-cl) with the toolchain's own flags of a C compile -- the Visual
   Studio package as `/winsysroot`, the defines GN gives every target of a
   Windows build, the mode's -- and the include directories and defines of
   `deps`. `RC_INVOKED` is defined, as Microsoft's compiler defines it and
   the SDK's headers ask. `_WIN64` is undefined: Microsoft's resource
   compiler defines `_WIN32` and not `_WIN64`, whatever it builds for, so
   a script that asks (SwiftShader's driver's, for the "32-bit" or
   "64-bit" of its description) is answered as in GN's build -- whose DLL
   on a Windows CI machine says "32-bit", and has the two resources this
   rule makes of the script, byte for byte (the two builds' DLLs were set
   side by side there, below). The C compiler's other
   macros (`_MSC_VER`, `_M_X64`) stay defined, which Microsoft's resource
   compiler has not: a script that asks for one of them is answered here
   and not there.
2. `llvm-rc` compiles the preprocessed text (`-no-preprocess`). Its options
   are spelled with a dash and the file follows `--`: on a host whose paths
   begin with a slash it would take one for an option.

lld-link takes a `.res` among its inputs; `flutter_shared_library`
(shared_library.bzl) gives its DLL the ones of its `windows_resources`.
What the two builds leave in a DLL was set side by side on a Windows CI
machine while it had both: SwiftShader's driver came out with the same two
resources, byte for byte (engine/src/flutter/build/bazel/docs/toolchains.md).
"""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

def preprocess_arguments(script, output):
    """The preprocessor's arguments after the toolchain's own flags of a C compile.

    Args:
      script: the resource script's path.
      output: the path of the preprocessed text.

    Returns:
      The arguments: `_WIN64` undefined, as Microsoft's resource compiler
      has it; the output of a preprocessor's run alone
      (`/P`, `/Fi`); the script as C, which its name does not say (`/TC`).
    """
    return ["/U_WIN64", "/P", "/Fi" + output, "/TC", script]

def compile_arguments(preprocessed, output):
    """llvm-rc's arguments.

    Args:
      preprocessed: the path of the preprocessed script.
      output: the `.res` file's path.

    Returns:
      The arguments: options with a dash, and the file after `--`, so that
      no path that begins with a slash is read as an option.
    """
    return ["-no-preprocess", "-FO", output, "--", preprocessed]

def resource_compiler(tools):
    """llvm-rc among the files of a clang package's `rc_files`.

    Args:
      tools: the group's files (anything with a `basename`): on Linux the
        program and the multicall binary it is a link to, on Windows the
        program.

    Returns:
      The program's file, or None where the group has not exactly one (the
      group of a host that builds nothing for Windows is empty).
    """
    programs = [tool for tool in tools if tool.basename in ("llvm-rc", "llvm-rc.exe")]
    return programs[0] if len(programs) == 1 else None

def _windows_resource_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx)

    # No `/showIncludes` (the toolchain's parse_showincludes): Bazel reads
    # those notes of a C++ compile, and would print them of this action.
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features + ["parse_showincludes"],
    )
    tools = ctx.files._llvm_rc
    llvm_rc = resource_compiler(tools)
    if not llvm_rc:
        fail("%s: no llvm-rc for the machine that builds (//engine/src/flutter/build/bazel/toolchains:llvm_rc)" % ctx.label)
    compilation_context = cc_common.merge_cc_infos(
        cc_infos = [dep[CcInfo] for dep in ctx.attr.deps if CcInfo in dep],
    ).compilation_context
    script = ctx.file.src
    preprocessed = ctx.actions.declare_file(ctx.label.name + ".preprocessed.rc")
    resource = ctx.actions.declare_file(ctx.label.name + ".res")

    variables = cc_common.create_compile_variables(
        cc_toolchain = cc_toolchain,
        feature_configuration = feature_configuration,
        include_directories = compilation_context.includes,
        quote_include_directories = compilation_context.quote_includes,
        system_include_directories = compilation_context.system_includes,
        preprocessor_defines = depset(
            ["RC_INVOKED"] + ctx.attr.defines,
            transitive = [compilation_context.defines],
        ),
    )
    arguments = ctx.actions.args()
    arguments.add_all(cc_common.get_memory_inefficient_command_line(
        feature_configuration = feature_configuration,
        action_name = ACTION_NAMES.c_compile,
        variables = variables,
    ))
    arguments.add_all(preprocess_arguments(script.path, preprocessed.path))
    ctx.actions.run(
        mnemonic = "RcPreprocess",
        progress_message = "Preprocessing resource script %{input}",
        executable = cc_common.get_tool_for_action(
            feature_configuration = feature_configuration,
            action_name = ACTION_NAMES.c_compile,
        ),
        arguments = [arguments],
        env = cc_common.get_environment_variables(
            feature_configuration = feature_configuration,
            action_name = ACTION_NAMES.c_compile,
            variables = variables,
        ),
        inputs = depset(
            [script],
            transitive = [compilation_context.headers, cc_toolchain.all_files],
        ),
        outputs = [preprocessed],
    )
    ctx.actions.run(
        mnemonic = "RcCompile",
        progress_message = "Compiling resource script %{output}",
        executable = llvm_rc,
        arguments = compile_arguments(preprocessed.path, resource.path),
        inputs = [preprocessed],
        tools = tools,
        outputs = [resource],
    )
    return [DefaultInfo(files = depset([resource]))]

windows_resource = rule(
    implementation = _windows_resource_impl,
    doc = "A resource script (.rc) compiled to a .res for a Windows link: GN's rc tool, with the cc toolchain's " +
          "compiler as the preprocessor and llvm-rc as the resource compiler.",
    attrs = {
        "src": attr.label(
            mandatory = True,
            allow_single_file = [".rc"],
            doc = "The resource script: a file of the tree, or a target that writes it as its one output (an action).",
        ),
        "deps": attr.label_list(
            allow_files = True,
            doc = "What the script's target depends on: the include directories, defines and headers of its C++ dependencies are the preprocessor's, as GN's rc tool has the target's. (A dependency that is no C++ target -- a linker script among a library's deps -- has none.)",
        ),
        "defines": attr.string_list(
            doc = "The target's own defines.",
        ),
        "_llvm_rc": attr.label(
            default = "//engine/src/flutter/build/bazel/toolchains:llvm_rc",
            cfg = "exec",
            allow_files = True,
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)
