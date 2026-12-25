# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The Dart snapshot pipeline of //flutter/lib/snapshot, as Bazel rules.

GN builds the engine's Dart platform in three steps (lib/snapshot/BUILD.gn,
with templates from the Dart tree's utils/compile_platform.gni,
//build/compiled_action.gni and //flutter/build/bin_to_obj.gni):

  1. compile_platform: the core libraries (the Dart SDK's sdk/lib plus
     dart:ui, joined by lib/snapshot/libraries.json) to kernel,
     `flutter_patched_sdk/platform_strong.dill`;
  2. gen_snapshot --snapshot_kind=core: that kernel to the VM's isolate
     snapshot (data and instructions);
  3. bin_to_linkable: each blob to something a library links with a symbol
     over its bytes -- for a Windows target an object file
     (bin_to_coff), for any other an assembly file (bin_to_assembly,
     `.incbin`) -- which source_set("snapshot") lists as its sources.

The tools come from the wrapped Dart SDK build (../dart_wrap), in the
target configuration: GN builds gen_snapshot in the host toolchain, which
for a host build is the default toolchain, and the snapshot it writes must
match the VM it is linked with (debug or release, asserts or not), so the
tool and the library share a configuration here too. In a cross build GN's
gen_snapshot is a host binary targeting the other architecture, and the
wrap's is the same: the host toolchain's of the target's own wrapped build
(`gen_snapshot_host`).
"""

load("//build_defs/gn:build_directory.bzl", "BuildDirectoryInfo")
load("//build_defs/gn:gn_action.bzl", "PYTHON_ATTRS", "gn_package", "run_python")

# A tool of the wrapped Dart SDK build, see the module docstring.
def _dart_tool(name):
    return attr.label(
        default = "//engine/src/flutter/build/bazel/dart_wrap:" + name,
        allow_single_file = True,
        executable = True,
        cfg = "target",
    )

_GN_ROOT = "engine/src"

def _gn_path(ctx, file, tree):
    """Where [file] sits in the GN source tree, relative to the GN root.

    A file of this repository is under engine/src, the GN root. A file of
    another repository is at the GN path of that repository's root
    ([tree], the `tree` attribute) plus its path within the repository.
    """
    workspace_root = file.owner.workspace_root
    if not workspace_root:
        prefix = _GN_ROOT + "/"
        if not file.short_path.startswith(prefix):
            fail("%s: %s is not under %s" % (ctx.label, file.short_path, _GN_ROOT))
        return file.short_path[len(prefix):]
    for target, gn_dir in tree.items():
        if target.label.workspace_root == workspace_root:
            within = file.path[len(workspace_root) + 1:]
            return gn_dir.strip("/") + "/" + within
    fail("%s: %s is in a repository the tree attribute does not place" % (ctx.label, file.short_path))

def _compile_platform_impl(ctx):
    # GN: bootstrap_compile_platform.exe <args> --single-root-scheme=S
    # --single-root-base=<GN root> S:///flutter/lib/snapshot/libraries.json
    # unused-vm-platform.dill <platform> <outline>. The single root is the
    # directory the specification's relative paths resolve from: the GN
    # source root, in which the Dart tree is flutter/third_party/dart. In
    # the execution root that tree is another repository, so the root is
    # staged: a directory of symlinks, each input at its GN path.
    root = ctx.label.name + ".root"
    staged = []
    for file in ctx.files.srcs + ctx.files.tree + [ctx.file.libraries_json]:
        link = ctx.actions.declare_file(root + "/" + _gn_path(ctx, file, ctx.attr.tree))
        ctx.actions.symlink(output = link, target_file = file)
        staged.append(link)
    root_dir = ctx.bin_dir.path + "/" + ctx.label.package + "/" + root
    if ctx.label.workspace_root:
        root_dir = ctx.bin_dir.path + "/" + ctx.label.workspace_root + "/" + ctx.label.package + "/" + root
    args = ctx.actions.args()
    args.add_all(ctx.attr.args)
    args.add("-Ddart.vm.product=%s" % ("true" if ctx.attr.product else "false"))
    args.add("-Ddart.isVM=true")
    args.add("dart:core")
    args.add("--single-root-scheme=org-dartlang-sdk")
    args.add("--single-root-base=" + root_dir)
    args.add("org-dartlang-sdk:///" + _gn_path(ctx, ctx.file.libraries_json, ctx.attr.tree))
    args.add("unused-vm-platform.dill")
    args.add(ctx.outputs.platform)
    args.add(ctx.outputs.outline)
    ctx.actions.run(
        executable = ctx.executable._compiler,
        arguments = [args],
        inputs = staged,
        outputs = [ctx.outputs.platform, ctx.outputs.outline],
        mnemonic = "CompilePlatform",
        progress_message = "Compiling the Dart platform %{label}",
    )

    # GN writes the two under the build directory at their names
    # ($root_out_dir/flutter_patched_sdk/platform_strong.dill), which the
    # outputs are declared as under this package: so says BuildDirectoryInfo,
    # and an install of the archive over them lays them there as ninja does.
    outputs = [ctx.outputs.platform, ctx.outputs.outline]
    prefix = ctx.label.package + "/"
    return [
        DefaultInfo(files = depset(outputs)),
        BuildDirectoryInfo(entries = depset([
            (output, output.short_path[len(prefix):] if output.short_path.startswith(prefix) else output.basename)
            for output in outputs
        ])),
    ]

compile_platform = rule(
    implementation = _compile_platform_impl,
    doc = "GN's compile_platform(): the core libraries to kernel.",
    attrs = {
        "libraries_json": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The libraries specification (GN's libraries_specification_uri), a file of this repository under engine/src.",
        ),
        "srcs": attr.label_list(
            allow_files = True,
            doc = "Files of this repository the specification reaches (dart:ui's sources); GN tracks them through a depfile.",
        ),
        "tree": attr.label_keyed_string_dict(
            allow_files = True,
            doc = "Files of other repositories the specification reaches (the SDK's sdk/lib tree), keyed to the GN path of their repository's root (`flutter/third_party/dart`).",
        ),
        "args": attr.string_list(
            doc = "The compiler's leading arguments (GN's args before the -D defines).",
        ),
        "product": attr.bool(
            doc = "-Ddart.vm.product: true in the release and jit_release runtime modes.",
        ),
        "platform": attr.output(
            mandatory = True,
            doc = "The platform kernel, GN's flutter_patched_sdk/platform_strong.dill.",
        ),
        "outline": attr.output(
            mandatory = True,
            doc = "The platform's outline, GN's flutter_patched_sdk/vm_outline_strong.dill.",
        ),
        "_compiler": _dart_tool("bootstrap_compile_platform.exe"),
    },
)

def _core_snapshot_impl(ctx):
    # GN: gen_snapshot --snapshot_kind=core --enable_mirrors=false
    # --snapshot_data=<data> --snapshot_text=<text> [--enable_asserts]
    # <platform>.
    args = ctx.actions.args()
    args.add("--snapshot_kind=core")
    args.add("--enable_mirrors=false")
    args.add(ctx.outputs.data, format = "--snapshot_data=%s")
    args.add(ctx.outputs.instructions, format = "--snapshot_text=%s")
    if ctx.attr.enable_asserts:
        args.add("--enable_asserts")
    args.add(ctx.file.platform)
    ctx.actions.run(
        executable = ctx.executable._gen_snapshot,
        arguments = [args],
        inputs = [ctx.file.platform],
        outputs = [ctx.outputs.data, ctx.outputs.instructions],
        mnemonic = "GenSnapshot",
        progress_message = "Generating the core snapshot %{label}",
    )

    # GN's compiled_action writes the two under $target_gen_dir
    # (gen/flutter/lib/snapshot/), where the flutter tool's --local-engine
    # reads them with the two generated files beside them (`deps`); an
    # install of a target that depends on this one lays all four there.
    outputs = [ctx.outputs.data, ctx.outputs.instructions]
    package = gn_package(ctx)
    return [
        DefaultInfo(files = depset(outputs)),
        BuildDirectoryInfo(entries = depset([
            (output, "gen/" + package + "/" + output.basename)
            for output in outputs
        ] if package != None else [])),
    ]

core_snapshot = rule(
    implementation = _core_snapshot_impl,
    doc = "GN's generate_snapshot_bin: the platform kernel to the VM's core snapshot.",
    attrs = {
        "platform": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The platform kernel.",
        ),
        "enable_asserts": attr.bool(
            doc = "--enable_asserts: GN passes it in a debug build of the debug runtime mode.",
        ),
        "data": attr.output(
            mandatory = True,
            doc = "The isolate snapshot data (GN's isolate_snapshot.bin).",
        ),
        "instructions": attr.output(
            mandatory = True,
            doc = "The isolate snapshot instructions (GN's isolate_snapshot_instructions.bin).",
        ),
        "deps": attr.label_list(
            doc = "GN's public_deps: the generated files beside the snapshot (vm_isolate_snapshot.bin, " +
                  "vm_snapshot_instructions.bin), which an install of a dependent lays with it.",
        ),
        "_gen_snapshot": _dart_tool("gen_snapshot_host"),
    },
)

def _aot_snapshot_impl(ctx):
    # GN (testing.gni's dart_snapshot_aot): gen_snapshot --deterministic
    # --snapshot_kind=app-aot-elf --loading_unit_manifest=<manifest>
    # --elf=<elf> <kernel>. GN declares the ELF alone and names the manifest
    # assets/loading_unit_manifest.json whatever the ELF (the three fixtures
    # of //flutter/runtime write the same file in turn); here it is an output,
    # so that the sandbox keeps it, named after its ELF so that they do not
    # collide. Nothing reads it: it lists the ELF's loading units by path.
    #
    # GN's flutter_snapshot (build/dart/internal/flutter_snapshot.gni: the
    # VM service isolate's snapshot in the Android profile jars) runs the
    # same command without the manifest, and the flag is not idle: with it
    # gen_snapshot writes the ELF through its entry point for several
    # loading units, which names the DWARF compilation unit after the root
    # library; without it the unit is named after the file, as in GN's
    # (`loading_unit_manifest = False`).
    elf = ctx.outputs.elf
    outputs = [elf]
    args = ctx.actions.args()
    args.add("--deterministic")
    args.add("--snapshot_kind=app-aot-elf")
    if ctx.attr.loading_unit_manifest:
        manifest = ctx.actions.declare_file(elf.basename.removesuffix(".so") + ".loading_unit_manifest.json", sibling = elf)
        outputs.append(manifest)
        args.add(manifest, format = "--loading_unit_manifest=%s")
    args.add(elf, format = "--elf=%s")
    args.add(ctx.file.kernel)
    ctx.actions.run(
        executable = ctx.executable._gen_snapshot,
        arguments = [args],
        inputs = [ctx.file.kernel],
        outputs = outputs,
        mnemonic = "GenAotSnapshot",
        progress_message = "Generating the AOT snapshot %{label}",
    )
    return [DefaultInfo(files = depset([elf]))]

aot_snapshot = rule(
    implementation = _aot_snapshot_impl,
    doc = "GN's dart_snapshot_aot (testing.gni), and the Android half of its flutter_snapshot: a kernel file to an AOT ELF snapshot.",
    attrs = {
        "kernel": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The kernel file (GN's dart_kernel).",
        ),
        "elf": attr.output(
            mandatory = True,
            doc = "The ELF snapshot (GN's assets/<dart_elf_filename>).",
        ),
        "loading_unit_manifest": attr.bool(
            default = True,
            doc = "Whether gen_snapshot gets --loading_unit_manifest: dart_snapshot_aot passes it, flutter_snapshot does not.",
        ),
        "_gen_snapshot": _dart_tool("gen_snapshot_host"),
    },
)

def _bin_to_assembly_impl(ctx):
    # GN: bin_to_assembly.py --input <bin> --output <S> --symbol_name <sym>
    # [--size_symbol_name <sym> --target_arch <cpu>] --target_os <os>
    # [--executable] --incbin. With --incbin the assembly names the blob by
    # the path given here, which the assembler resolves from the execution
    # root like the script did; the blob is therefore an input of the
    # library that compiles the assembly (additional_compiler_inputs).
    output = ctx.actions.declare_file(ctx.file.src.basename + ".S")
    arguments = [
        "--input",
        ctx.file.src.path,
        "--output",
        output.path,
        "--symbol_name",
        ctx.attr.symbol,
        "--target_os",
        ctx.attr.target_os,
    ]
    if ctx.attr.size_symbol:
        arguments += ["--size_symbol_name", ctx.attr.size_symbol, "--target_arch", ctx.attr.target_cpu]
    if ctx.attr.executable:
        arguments.append("--executable")
    if ctx.attr.target_os != "win":
        arguments.append("--incbin")
    run_python(
        ctx,
        script = ctx.file._script,
        arguments = arguments,
        inputs = [ctx.file.src],
        outputs = [output],
        mnemonic = "BinToAssembly",
        progress_message = "Wrapping %s as %s" % (ctx.file.src.basename, ctx.attr.symbol),
    )
    return [DefaultInfo(files = depset([output]))]

_bin_to_assembly = rule(
    implementation = _bin_to_assembly_impl,
    doc = "GN's bin_to_assembly(): a symbol over the bytes of a file, as assembly (`<file>.S`).",
    attrs = {
        "src": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The binary file.",
        ),
        "symbol": attr.string(
            mandatory = True,
            doc = "The symbol to define over the bytes.",
        ),
        "size_symbol": attr.string(
            doc = "A symbol to define as the size of the bytes, if any.",
        ),
        "executable": attr.bool(
            doc = "Place the bytes in a text section rather than read-only data.",
        ),
        "target_os": attr.string(
            default = "linux",
            doc = "GN's current_os.",
        ),
        "target_cpu": attr.string(
            default = "x64",
            doc = "GN's current_cpu (the size symbol's width).",
        ),
        "_script": attr.label(
            default = "@dart//:runtime/tools/bin_to_assembly.py",
            allow_single_file = True,
        ),
    } | PYTHON_ATTRS,
)

def bin_to_assembly(name, target_os = None, target_cpu = None, **kwargs):
    """GN's bin_to_assembly(), with the target OS and CPU of the platform.

    The script writes the section directives of GN's current_os and sizes
    the size symbol by current_cpu; unless given, both follow the target
    platform (the Android shell's icudtl under --platforms=...:android_arm64,
    the host's under the host).

    Args:
      name: the target's name.
      target_os: GN's current_os, if not the platform's.
      target_cpu: GN's current_cpu, if not the platform's.
      **kwargs: the rule's attributes (`src`, `symbol`, `size_symbol`, `executable`, ...).
    """
    _bin_to_assembly(
        name = name,
        target_os = target_os or select({
            "@platforms//os:android": "android",
            "@platforms//os:emscripten": "wasm",
            "@platforms//os:fuchsia": "fuchsia",
            "@platforms//os:ios": "ios",
            "@platforms//os:macos": "mac",
            "@platforms//os:windows": "win",
            "//conditions:default": "linux",
        }),
        target_cpu = target_cpu or select({
            "@platforms//cpu:aarch64": "arm64",
            "@platforms//cpu:armv7": "arm",
            "@platforms//cpu:riscv64": "riscv64",
            "@platforms//cpu:wasm32": "wasm",
            "@platforms//cpu:x86_32": "x86",
            "//conditions:default": "x64",
        }),
        **kwargs
    )

def _bin_to_coff_impl(ctx):
    # GN: bin_to_coff.py --input <bin> --output <bin>.o --symbol_name <sym>
    # [--size_symbol_name <sym>] [--executable] --arch=<cpu>. The object
    # has one section, the bytes, and the symbols over it; the library that
    # lists it links it as it is.
    output = ctx.actions.declare_file(ctx.file.src.basename + ".o")
    arguments = [
        "--input",
        ctx.file.src.path,
        "--output",
        output.path,
        "--symbol_name",
        ctx.attr.symbol,
    ]
    if ctx.attr.size_symbol:
        arguments += ["--size_symbol_name", ctx.attr.size_symbol]
    if ctx.attr.executable:
        arguments.append("--executable")
    arguments.append("--arch=" + ctx.attr.target_cpu)
    run_python(
        ctx,
        script = ctx.file._script,
        arguments = arguments,
        inputs = [ctx.file.src],
        outputs = [output],
        mnemonic = "BinToCoff",
        progress_message = "Wrapping %s as %s" % (ctx.file.src.basename, ctx.attr.symbol),
    )
    return [DefaultInfo(files = depset([output]))]

_bin_to_coff = rule(
    implementation = _bin_to_coff_impl,
    doc = "GN's bin_to_coff(): a symbol over the bytes of a file, as a COFF object (`<file>.o`).",
    attrs = {
        "src": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "The binary file.",
        ),
        "symbol": attr.string(
            mandatory = True,
            doc = "The symbol to define over the bytes.",
        ),
        "size_symbol": attr.string(
            doc = "A symbol to define as the size of the bytes, if any.",
        ),
        "executable": attr.bool(
            doc = "Make the section of the bytes one of code rather than of read-only data.",
        ),
        "target_cpu": attr.string(
            default = "x64",
            doc = "GN's current_cpu (the object's machine).",
        ),
        "_script": attr.label(
            default = "@dart//:runtime/tools/bin_to_coff.py",
            allow_single_file = True,
        ),
    } | PYTHON_ATTRS,
)

def bin_to_linkable(name, visibility = None, **kwargs):
    """GN's bin_to_linkable(): bin_to_coff() for a Windows target, bin_to_assembly() for any other.

    `name` is the one's output or the other's, by the target platform: a
    file for a cc_library's `srcs` -- the object, which the library links,
    or the assembly, which it compiles with the binary file among its
    `additional_compiler_inputs` (bin_to_assembly).

    Args:
      name: the target's name.
      visibility: the target's visibility.
      **kwargs: the two rules' attributes (`src`, `symbol`, `size_symbol`, `executable`).
    """
    bin_to_assembly(
        name = name + "_assembly",
        visibility = ["//visibility:private"],
        **kwargs
    )
    _bin_to_coff(
        name = name + "_coff",
        target_compatible_with = ["@platforms//os:windows"],
        target_cpu = select({
            "@platforms//cpu:aarch64": "arm64",
            "@platforms//cpu:x86_32": "x86",
            "//conditions:default": "x64",
        }),
        visibility = ["//visibility:private"],
        **kwargs
    )
    native.alias(
        name = name,
        actual = select({
            "@platforms//os:windows": name + "_coff",
            "//conditions:default": name + "_assembly",
        }),
        visibility = visibility,
    )

# ---------------------------------------------------------------------------
# A Mac host's universal gen_snapshot.
# ---------------------------------------------------------------------------

def _macos_gen_snapshots_impl(ctx):
    # lib/snapshot/BUILD.gn's build_mac_gen_snapshot pair and
    # create_macos_gen_snapshots: each Mac toolchain's gen_snapshot for the
    # target copied to artifacts_<cpu>/gen_snapshot<suffix> (cp.py), and the
    # two joined by sky/tools/create_macos_binary.py (lipo) into
    # universal/<name>, all three at the build root.
    suffix = ctx.attr.suffix
    halves = {}
    for cpu, src in (("arm64", ctx.file.arm64), ("x64", ctx.file.x64)):
        copy = ctx.actions.declare_file("artifacts_%s/gen_snapshot%s" % (cpu, suffix))
        ctx.actions.symlink(output = copy, target_file = src, is_executable = True)
        halves[cpu] = copy
    universal = ctx.actions.declare_file("universal/" + (ctx.attr.universal_name or "gen_snapshot" + suffix))
    args = ctx.actions.args()
    args.add("--in-arm64", halves["arm64"])
    args.add("--in-x64", halves["x64"])
    args.add("--out", universal)
    run_python(
        ctx,
        script = ctx.file._script,
        arguments = [args],
        inputs = halves.values(),
        outputs = [universal],
        mnemonic = "UniversalGenSnapshot",
        progress_message = "Joining the Mac's gen_snapshots into %{output}",
    )
    return [
        DefaultInfo(files = depset([universal])),
        BuildDirectoryInfo(entries = depset(
            [(copy, copy.short_path.split("/")[-2] + "/" + copy.basename) for copy in halves.values()] +
            [(universal, "universal/" + universal.basename)],
        )),
    ]

macos_gen_snapshots = rule(
    implementation = _macos_gen_snapshots_impl,
    doc = "lib/snapshot's create_macos_gen_snapshots: the two Mac toolchains' gen_snapshots for the target, " +
          "copied under artifacts_<cpu>/ and joined by lipo (sky/tools/create_macos_binary.py) into universal/.",
    attrs = {
        "arm64": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "gen_snapshot as the arm64 Mac toolchain builds it for the target (the Dart wrap's gen_snapshot_mac_arm64).",
        ),
        "x64": attr.label(
            allow_single_file = True,
            mandatory = True,
            doc = "gen_snapshot as the x64 Mac toolchain builds it for the target (the Dart wrap's gen_snapshot_mac_x64).",
        ),
        "suffix": attr.string(
            doc = "gen_snapshot.gni's gen_snapshot_suffix on a Mac host: `_<target cpu>` (`_armv7` for arm).",
        ),
        "universal_name": attr.string(
            doc = "The universal binary's name when not gen_snapshot<suffix>: gen_snapshot for an Android target.",
        ),
        "_script": attr.label(
            default = "//engine/src/flutter/sky:tools/create_macos_binary.py",
            allow_single_file = True,
        ),
    } | PYTHON_ATTRS,
)
