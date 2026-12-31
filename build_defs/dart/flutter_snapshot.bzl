# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""GN's flutter_snapshot (build/dart/internal/flutter_snapshot.gni): a Flutter app's kernel and snapshot.

The template compiles an app's entry point to kernel with the frontend
server (flutter_frontend_server: `--no-link-platform` in the JIT modes,
`--aot --tfa` in profile and release; `-Ddart.vm.product=true` for a
product build, `-Ddart.vm.profile=true` in profile) and runs gen_snapshot
over the kernel: in the JIT modes an application snapshot
(`--snapshot_kind=app`, the isolate's data and instructions beside the
kernel, with `--enable_asserts` in an unoptimized debug build), in the AOT
modes an assembly snapshot for iOS, macOS and Windows
(`--snapshot_kind=app-aot-assembly`, `ios/snapshot_assembly.S`), which it
links into a dylib named after the target -- on Windows into a DLL, of an
object the compiler makes of the assembly outside the toolchain's own
compiles (aot_assembly_object, below) -- or an ELF for Android and for
Linux. It has two users. The iOS scenario app (testing/ios_scenario_app),
which this macro is for: the JIT files are copied into
App.framework/flutter_assets, the assembly compiled into App.framework's
dylib. And the VM service isolate (shell/vmservice), whose package is
hand-written over the rules here and in snapshot.bzl, in every shape the
template has.

Here: `_<name>_kernel` is a dart_kernel (kernel.bzl) writing kernel_blob.bin;
`_<name>_jit_snapshot` the application snapshot, compatible in the JIT
modes; `_<name>_aot_snapshot` the iOS assembly, compatible in the AOT modes
on iOS -- GN's one `_<name>_snapshot` target with mode-dependent outputs is
two rules with fixed outputs, and `_<name>_snapshot` an alias of the mode's;
`<name>` the group over the kernel and the snapshot. GN writes the assembly
into the `ios/` subdirectory of the app's gen dir, which here is the ios
package's own directory: the assembly is `<name>.snapshot_assembly.S` of
this package instead, and the package that compiles it names it so. The
dylib the template links of the assembly (`lib<name>.dylib` at the build
root, with VMService.framework's install name whoever invokes it) and the
ELFs (`android/libs/<abi>/libapp.so`, Linux's at the build root) have no
user in the scenario app -- it compiles the assembly into its own dylib --
and are not declared.

gen_snapshot is the wrapped Dart build's host tool for the target
(dart_wrap:gen_snapshot_host: GN's compiled_action runs the host
toolchain's gen_snapshot, built to emit the target's snapshots).

On Windows the assembly is not a source of the library, as it is on the
Apple platforms: GN's toolchain there hands an assembly source to its
`asm` tool (Microsoft's assembler, for an x64 target), and the template
has an action of its own run clang-cl over this one (build/raw_command.py)
-- the target's triple, `/c`, the object's name and the assembly, with none
of the flags the build's compiles have -- and links the object alone into
the DLL, `/NOENTRY` and without the delay-load flags of every other Windows
link (the DLL holds data and links neither the C runtime nor kernel32,
which lld-link's delay-load helper needs). aot_assembly_object is that
action, with the cc toolchain's compiler; the DLL is a cc_binary of the
package that has the snapshot, over the object, with the toolchain's
`delay_loads` feature off (shell/vmservice).
"""

load("@bazel_skylib//lib:paths.bzl", "paths")
load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load("@rules_cc//cc:find_cc_toolchain.bzl", "find_cc_toolchain", "use_cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("//build_defs/dart:kernel.bzl", "dart_kernel")

_AOT_MODES = [
    "//engine/src/flutter/common:runtime_mode_profile",
    "//engine/src/flutter/common:runtime_mode_release",
]

_JIT_MODES = [
    "//engine/src/flutter/common:runtime_mode_debug",
    "//engine/src/flutter/common:runtime_mode_jit_release",
]

_PROFILE_MODE = "//engine/src/flutter/common:runtime_mode_profile"

def _gen_snapshot_attr():
    return attr.label(
        default = "//engine/src/flutter/build/bazel/dart_wrap:gen_snapshot_host",
        allow_single_file = True,
        executable = True,
        cfg = "target",
    )

def _app_jit_snapshot_impl(ctx):
    # GN: gen_snapshot [--enable_asserts] --snapshot_kind=app
    # --snapshot_data=<data> --snapshot_text=<instructions> <kernel>, with
    # the engine's VM and isolate snapshots among the inputs (an ordering
    # dependency on generate_snapshot_bin, kept as inputs here).
    args = ctx.actions.args()
    if ctx.attr.enable_asserts:
        args.add("--enable_asserts")
    args.add("--snapshot_kind=app")
    args.add(ctx.outputs.data, format = "--snapshot_data=%s")
    args.add(ctx.outputs.instructions, format = "--snapshot_text=%s")
    args.add(ctx.file.kernel)
    ctx.actions.run(
        executable = ctx.executable._gen_snapshot,
        arguments = [args],
        inputs = [ctx.file.kernel] + ctx.files.engine_snapshots,
        outputs = [ctx.outputs.data, ctx.outputs.instructions],
        mnemonic = "GenAppSnapshot",
        progress_message = "Generating the application snapshot %{label}",
    )
    return [DefaultInfo(files = depset([ctx.outputs.data, ctx.outputs.instructions]))]

app_jit_snapshot = rule(
    implementation = _app_jit_snapshot_impl,
    doc = "flutter_snapshot's JIT half: gen_snapshot --snapshot_kind=app over a kernel.",
    attrs = {
        "kernel": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The kernel file.",
        ),
        "data": attr.output(
            mandatory = True,
            doc = "The isolate snapshot's data (GN's isolate_snapshot_data).",
        ),
        "instructions": attr.output(
            mandatory = True,
            doc = "The isolate snapshot's instructions (GN's isolate_snapshot_instr).",
        ),
        "engine_snapshots": attr.label_list(
            allow_files = True,
            doc = "The engine's VM and isolate snapshots (GN's inputs: generate_snapshot_bin's " +
                  "vm_isolate_snapshot.bin and isolate_snapshot.bin).",
        ),
        "enable_asserts": attr.bool(
            doc = "--enable_asserts: GN passes it in an unoptimized (is_debug) build of the debug runtime mode.",
        ),
        "_gen_snapshot": _gen_snapshot_attr(),
    },
)

def _aot_assembly_snapshot_impl(ctx):
    # GN: gen_snapshot --deterministic --snapshot_kind=app-aot-assembly
    # --assembly=<assembly> <kernel>.
    args = ctx.actions.args()
    args.add("--deterministic")
    args.add("--snapshot_kind=app-aot-assembly")
    args.add(ctx.outputs.assembly, format = "--assembly=%s")
    args.add(ctx.file.kernel)
    ctx.actions.run(
        executable = ctx.executable._gen_snapshot,
        arguments = [args],
        inputs = [ctx.file.kernel],
        outputs = [ctx.outputs.assembly],
        mnemonic = "GenAotAssemblySnapshot",
        progress_message = "Generating the AOT assembly snapshot %{label}",
    )
    return [DefaultInfo(files = depset([ctx.outputs.assembly]))]

aot_assembly_snapshot = rule(
    implementation = _aot_assembly_snapshot_impl,
    doc = "flutter_snapshot's AOT half on iOS, macOS and Windows: gen_snapshot --snapshot_kind=app-aot-assembly over a kernel.",
    attrs = {
        "kernel": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The kernel file, compiled with --aot --tfa.",
        ),
        "assembly": attr.output(
            mandatory = True,
            doc = "The assembly file (GN's ios/snapshot_assembly.S, mac/snapshot_assembly.S, win/snapshot_assembly.S).",
        ),
        "_gen_snapshot": _gen_snapshot_attr(),
    },
)

def assembly_object_arguments(triple, assembly, output):
    """The compiler's arguments for the object of a Windows snapshot's assembly.

    Args:
      triple: the target's triple (x86_64-pc-windows-msvc).
      assembly: the assembly file's path.
      output: the object's path.

    Returns:
      GN's command after the program's name (flutter_snapshot.gni runs
      clang-cl through build/raw_command.py): the triple, a compile alone
      (`/c`), the object's name (`/Fo`) and the assembly. Before them
      `--driver-mode=cl`, by which the cc toolchain's compiler, a program
      run under its GNU name, is the clang-cl GN runs by its own
      (windows_toolchain.bzl). No flag of the build's compiles: the
      template gives the command none.
    """
    return ["--driver-mode=cl", "--target=" + triple, "/c", "/Fo" + output, assembly]

def _aot_assembly_object_impl(ctx):
    cc_toolchain = find_cc_toolchain(ctx)
    feature_configuration = cc_common.configure_features(
        ctx = ctx,
        cc_toolchain = cc_toolchain,
        requested_features = ctx.features,
        unsupported_features = ctx.disabled_features,
    )
    ctx.actions.run(
        mnemonic = "AotAssemblyObject",
        progress_message = "Compiling the AOT assembly snapshot %{label}",
        # The compiler alone, not a compile of the toolchain: none of its
        # flags, no response file, no include scanning.
        executable = cc_common.get_tool_for_action(
            feature_configuration = feature_configuration,
            action_name = ACTION_NAMES.c_compile,
        ),
        arguments = assembly_object_arguments(
            cc_toolchain.target_gnu_system_name,
            ctx.file.assembly.path,
            ctx.outputs.object.path,
        ),
        inputs = depset([ctx.file.assembly], transitive = [cc_toolchain.all_files]),
        outputs = [ctx.outputs.object],
    )
    return [DefaultInfo(files = depset([ctx.outputs.object]))]

aot_assembly_object = rule(
    implementation = _aot_assembly_object_impl,
    doc = "flutter_snapshot's compile of the assembly on Windows: clang-cl by itself over the one file, " +
          "with the target's triple and no other flag (GN's build/raw_command.py action).",
    attrs = {
        "assembly": attr.label(
            allow_single_file = [".S"],
            mandatory = True,
            doc = "The assembly snapshot (aot_assembly_snapshot's file).",
        ),
        "object": attr.output(
            mandatory = True,
            doc = "The object file (GN's <target>.obj in the package's gen dir), the one input of the DLL's link.",
        ),
    },
    fragments = ["cpp"],
    toolchains = use_cc_toolchain(),
)

def flutter_snapshot(name, main_dart, dart_srcs = None, dart_packages = {}, package_config = None, product = False, visibility = None, testonly = None, **kwargs):
    """GN's flutter_snapshot(): see the file's docstring.

    Args:
      name: GN's target name; the group over the kernel and the snapshot.
      main_dart: the entry point.
      dart_srcs: the Dart sources the entry point imports; by default every
        `.dart` file under the entry point's directory, when that is in this
        package.
      dart_packages: packages it imports from synced trees, each mapped to
        its path under the source root (dart_kernel's package_trees; the
        scenario app's package:vector_math) -- what the frontend server's
        depfile tells GN after the fact, declared here.
      package_config: the package configuration (GN's package_config); the
        engine's by default.
      product: GN's `product`: -Ddart.vm.product=true whatever the mode
        (without it, profile gets -Ddart.vm.profile=true).
      visibility: visibility of the targets.
      testonly: whether the targets are testonly.
      **kwargs: the group's other arguments (tags).
    """
    if dart_srcs == None:
        dart_srcs = [] if main_dart.startswith("//") or main_dart.startswith("@") else native.glob([paths.join(paths.dirname(main_dart), "**/*.dart")])
    kernel = "_%s_kernel" % name
    kernel_args = {}
    if package_config != None:
        kernel_args["package_config"] = package_config
    dart_kernel(
        name = kernel,
        main = main_dart,
        srcs = dart_srcs,
        package_trees = dart_packages,
        out = "kernel_blob.bin",
        product = product,
        args = select({mode: ["--aot", "--tfa"] for mode in _AOT_MODES} | {"//conditions:default": ["--no-link-platform"]}) +
               ([] if product else select({_PROFILE_MODE: ["-Ddart.vm.profile=true"], "//conditions:default": []})),
        visibility = visibility,
        testonly = testonly,
        **kernel_args
    )
    jit = "_%s_jit_snapshot" % name
    app_jit_snapshot(
        name = jit,
        kernel = ":" + kernel,
        data = "isolate_snapshot_data",
        instructions = "isolate_snapshot_instr",
        engine_snapshots = [
            "//engine/src/flutter/lib/snapshot:vm_isolate_snapshot.bin",
            "//engine/src/flutter/lib/snapshot:isolate_snapshot.bin",
        ],
        # GN's `is_debug && flutter_runtime_mode == "debug"` (the other JIT
        # mode, jit_release, is excluded by name).
        enable_asserts = select({
            "//engine/src/flutter/build/bazel:unoptimized_debug": True,
            "//conditions:default": False,
        }),
        target_compatible_with = select({mode: [] for mode in _JIT_MODES} | {"//conditions:default": ["@platforms//:incompatible"]}),
        visibility = visibility,
        testonly = testonly,
    )
    aot = "_%s_aot_snapshot" % name
    aot_assembly_snapshot(
        name = aot,
        kernel = ":" + kernel,
        assembly = name + ".snapshot_assembly.S",
        target_compatible_with = select({mode: [] for mode in _AOT_MODES} | {"//conditions:default": ["@platforms//:incompatible"]}) + select({
            "@platforms//os:ios": [],
            "//conditions:default": ["@platforms//:incompatible"],
        }),
        visibility = visibility,
        testonly = testonly,
    )
    native.alias(
        name = "_%s_snapshot" % name,
        actual = select({mode: ":" + aot for mode in _AOT_MODES} | {"//conditions:default": ":" + jit}),
        visibility = visibility,
        testonly = testonly,
    )
    native.filegroup(
        name = name,
        srcs = [
            ":" + kernel,
            ":_%s_snapshot" % name,
        ],
        visibility = visibility,
        testonly = testonly,
        **kwargs
    )
