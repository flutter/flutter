# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""The Windows C/C++ toolchains: GN's //build/toolchain/win:clang_x64 and :clang_arm64.

A Windows host's clang (@clang_windows_x64, buildtools/windows-x64/clang:
clang-cl, lld-link, llvm-lib) over the Visual Studio package depot_tools
keeps in the checkout (@win_toolchain: Microsoft's compiler headers and
libraries and the Windows SDK), named by `/winsysroot` as GN's compiles
name it. Microsoft's C runtime and C++ standard library, linked
statically (/MT, /MTd), as in GN's build; the engine's libc++ is not used
on Windows (BUILDCONFIG.gn's use_flutter_cxx).

The command lines are MSVC's, so nothing of Bazel's legacy features, which
spell GCC's, applies: this configuration states every flag itself
(`no_legacy_features`), the mechanical ones (/c, /Fo, /OUT:, response
files, /showIncludes) as well as GN's. The flags reproduce what GN passes
to every target of its Windows build (//build/config/win,
//build/config/compiler under is_win, //build/config:debug and :release,
//build/config/clang:extra_warnings, BUILDCONFIG.gn's Windows linker
configs); what GN attaches per target is copts.bzl's and the BUILD files'.

Compilation modes, as for the other toolchains (cc_toolchain_config.bzl):

  -c dbg        --unoptimized builds (`is_debug = true`): /Od /Ob0 /RTC1
                /Z7, /MTd, -D_DEBUG; links /INCREMENTAL /DYNAMICBASE:NO
  -c opt        optimized builds: /O1 /Ob2 /Oy- /Gw /Oi /Z7, /MT, -DNDEBUG;
                links /OPT:REF /INCREMENTAL:NO /DYNAMICBASE
  -c fastbuild  like dbg without the compiles' debug information (no GN
                equivalent)

Link-time optimization is ThinLTO or nothing, as in GN
(//build/config/compiler:win_thin_lto): an optimized build with both of
the build's settings on -- `lto` and `thin_lto`, GN's enable_lto and
use_thin_lto, which tools/gn sets by --lto and --thin-lto -- compiles with
-flto=thin, and the link has no flag for it: clang-cl writes bitcode
objects and lld-link runs the ThinLTO backend when it meets them. It is a
feature of its own, `win_thin_lto`, so that a target can be built without
it (`features = ["-win_thin_lto"]`), as GN removes the config from a
target (BUILDCONFIG.gn: the Vulkan loader's library). The name is GN's and
not Bazel's `thin_lto`: under a feature of that name Bazel plans the
backend's work as actions of its own (and asks the toolchain for an
`lto-backend` action); GN's build leaves all of it to the linker.

Every target of a Windows toolchain is incompatible off Windows
(target_compatible_with), as the macOS toolchains' are off macOS.

Two target CPUs, as GN has two toolchains: x64, and arm64 for the builds of
tools/gn --windows-cpu arm64, which an x64 machine makes (GN's clang_arm64
beside its clang_x64, which builds that build's tools; here the tools are
the exec configuration's, the x64 toolchain's). GN's two toolchains are one
definition and differ in what `_GN_CPUS` below holds: the compiler's flag
for the CPU, the linker's machine, an unoptimized link's two flags, and
the assembler.

The same configuration serves a cross toolchain: another host's clang
package has the same clang-cl, lld-link and llvm-lib, built for that host
(`exec_os`), and compiles and links Windows targets there over a directory
laid out as /winsysroot wants it (@win_toolchain's FLUTTER_BAZEL_WINSYSROOT).
A change to the Windows build is checked that way without a Windows
machine; what it builds runs on Windows alone.

A compile's arguments reach the compiler in a response file, which Bazel
writes by GCC's rules whatever the compiler is: a space, a quote or a
backslash inside an argument stands behind a backslash. clang-cl reads a
response file by Windows' rules, where a backslash before a space says
nothing, so an argument with a space in it arrives in pieces -- as the
define does that ANGLE's Direct3D backend hands its dependents, a braced
list of DLL names, which GN gives to the engine's own compiles too. The
driver settles the rules before it reads the file, by its own name or by a
`--driver-mode=cl` on its command line, and reads by GNU's rules
otherwise. So these toolchains run the same program under its GNU name
(`clang`; the package's clang-cl is that program) with `--driver-mode=cl`
first among the file's arguments: it reads the file as Bazel wrote it and
is clang-cl from there on. GN's own compiles run clang-cl by its name. With
the Linux package's compiler, whose two names are links to one program, an
object came out the same byte for byte under either name; an object's
debug information records the path of the program that compiled it, and
the Windows package's two names are two files.
"""

load("@rules_cc//cc:action_names.bzl", "ACTION_NAMES")
load(
    "@rules_cc//cc:cc_toolchain_config_lib.bzl",
    "action_config",
    "artifact_name_pattern",
    "env_entry",
    "env_set",
    "feature",
    "feature_set",
    "flag_group",
    "flag_set",
    "tool",
    "variable_with_value",
    "with_feature_set",
)
load("@rules_cc//cc:defs.bzl", "cc_toolchain")
load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("//build_defs/cc:copts.bzl", "WINDOWS_TOOLCHAIN_WARNING_FLAGS")

# The actions clang-cl runs: C and C++ compiles (and what Bazel derives from
# a C++ compile) -- and, for an arm64 target, the assembly of a file the
# preprocessor reads first (`.S`): GN's arm64 toolchain assembles with
# clang-cl (//build/toolchain/win: its `asm` tool). An x64 target assembles
# nothing: GN's tool there is the package's ml64.exe, which no converted
# target needs yet.
_C_COMPILE_ACTIONS = [ACTION_NAMES.c_compile]

_CXX_COMPILE_ACTIONS = [
    ACTION_NAMES.cpp_compile,
    ACTION_NAMES.cpp_header_parsing,
    ACTION_NAMES.cpp_module_compile,
    ACTION_NAMES.cpp_module_codegen,
    ACTION_NAMES.linkstamp_compile,
]

_COMPILE_ACTIONS = _C_COMPILE_ACTIONS + _CXX_COMPILE_ACTIONS

_ASSEMBLE_ACTIONS = [ACTION_NAMES.preprocess_assemble]

# What GN's toolchains for the two CPUs differ in, by GN's name of the CPU:
#   * //build/config/compiler:compiler's flag for the CPU;
#   * //build/config/win:sdk_link's machine;
#   * whether a build that is not optimized links differently from one that
#     is (//build/config/win: an x64 debug link is incremental and without
#     address space layout randomization; arm64 has neither -- "/DYNAMICBASE:NO
#     isn't compatible with arm64", and its incremental links are off with
#     it);
#   * whether clang-cl assembles (//build/toolchain/win's `asm` tool, and
#     //build/config/compiler:compiler, which makes its own cflags the
#     asmflags where the assembler is not Microsoft's).
_GN_CPUS = {
    "arm64": struct(
        compile_flag = "--target=arm64-windows",
        machine_flag = "/MACHINE:ARM64",
        debug_links_differ = False,
        assembles = True,
    ),
    "x64": struct(
        compile_flag = "-m64",
        machine_flag = "/MACHINE:X64",
        debug_links_differ = True,
        assembles = False,
    ),
}

# //build/config/compiler:win_thin_lto's cflags.
_THIN_LTO_COMPILE_FLAGS = ["-flto=thin"]

_DYNAMIC_LIBRARY_LINK_ACTIONS = [
    ACTION_NAMES.cpp_link_dynamic_library,
    ACTION_NAMES.cpp_link_nodeps_dynamic_library,
]

_LINK_ACTIONS = [ACTION_NAMES.cpp_link_executable] + _DYNAMIC_LIBRARY_LINK_ACTIONS

_ARCHIVE_ACTIONS = [ACTION_NAMES.cpp_link_static_library]

# Defines GN passes to every compile on Windows, in its order:
# //build/config:feature_flags; //build/config/compiler:compiler (the two
# _CRT_NONSTDC ones, clang on Windows) and :runtime_library;
# //build/config/win:lean_and_mean, :nominmax, :sdk, :unicode and :winver
# (Windows 10: _WIN32_WINNT and WINVER 0x0A00, NTDDI_WIN10_RS5);
# //build/config/clang:extra_warnings.
_DEFINES = [
    "USE_OPENSSL=1",
    "_CRT_NONSTDC_NO_WARNINGS",
    "_CRT_NONSTDC_NO_DEPRECATE",
    "__STD_C",
    "_CRT_RAND_S",
    "_CRT_SECURE_NO_DEPRECATE",
    "_HAS_EXCEPTIONS=0",
    "_SCL_SECURE_NO_DEPRECATE",
    "WIN32_LEAN_AND_MEAN",
    "NOMINMAX",
    "_ATL_NO_OPENGL",
    "_WINDOWS",
    "CERT_CHAIN_PARA_HAS_EXTRA_FIELDS",
    "NTDDI_VERSION=0x0A000006",
    "PSAPI_VERSION=1",
    "WIN32",
    "_SECURE_ATL",
    "_USING_V110_SDK71_",
    "_UNICODE",
    "UNICODE",
    "_WIN32_WINNT=0x0A00",
    "WINVER=0x0A00",
    "_LIBCPP_ENABLE_THREAD_SAFETY_ANNOTATIONS",
]

# Flags GN passes to every C and C++ compile on Windows
# (//build/config/compiler:compiler: buffer security checks, a PDB several
# compiles may write, control flow guard; the CPU; colored diagnostics),
# then `default_warning_flags` (part of both the chromium_code and the
# no_chromium_code config, so every target has them; copts.bzl), then
# //build/config/clang:extra_warnings. The C runtime's flag (/MT, /MTd)
# sits between the last two in GN's command lines and is the mode's here.
# The first five are the `compiler` config's own cflags, which are all an
# assembly gets of the flags (that config's asmflags).
def _cpu_compile_flags(cpu):
    return [
        "/GS",
        "/FS",
        "/guard:cf",
        _GN_CPUS[cpu].compile_flag,
        "-fcolor-diagnostics",
    ]

def _compile_flags(cpu):
    return _cpu_compile_flags(cpu) + WINDOWS_TOOLCHAIN_WARNING_FLAGS

_EXTRA_WARNING_FLAGS = [
    "-Wstring-conversion",
    "-Wnewline-eof",
]

# //build/config/compiler:cxx_disable_modules, for C and C++ alike. GN names
# no C standard on Windows (-std=c11 is the other platforms'). GN's
# `-Xclang -fno-cxx-modules` is one word here, `-Xclang=`: a compile's
# arguments are in a response file, one a line, and clang-cl ends an
# option's arguments with the line (it then misses -Xclang's).
_C_FLAGS = [
    "-fno-modules",
    "-Xclang=-fno-cxx-modules",
]

# C++-only flags (//build/config/compiler:cxx_version_default with
# :cxx_disable_modules, the default warning flags' one for C++, :no_rtti).
# A target GN builds with RTTI names /GR after it.
_CXX_FLAGS = [
    "/std:c++20",
    "-Wno-deprecated-this-capture",
    "-fno-modules",
    "-Xclang=-fno-cxx-modules",
    "/GR-",
]

# The modes (//build/config:debug and :release, //build/config/compiler:
# runtime_library, :no_optimize and :optimize, :symbols). Windows keeps its
# symbols apart from the binaries, so symbol_level is 2 in every mode
# (BUILDCONFIG.gn): /Z7, debug information in the objects and no PDB of the
# compile's own, which is GN's choice under use_rbe and the one that leaves
# a compile with one output; the link writes the PDB (/DEBUG).
_DBG_COMPILE_FLAGS = ["/MTd"] + _EXTRA_WARNING_FLAGS + ["/Od", "/Ob0", "/RTC1", "/Z7"]
_FASTBUILD_COMPILE_FLAGS = ["/MTd"] + _EXTRA_WARNING_FLAGS + ["/Od", "/Ob0", "/RTC1"]
_OPT_COMPILE_FLAGS = ["/MT"] + _EXTRA_WARNING_FLAGS + ["/O1", "/Ob2", "/Oy-", "/Gw", "/Oi", "/Z7"]
_DBG_DEFINES = ["_DEBUG"]
_OPT_DEFINES = ["NDEBUG", "NVALGRIND", "DYNAMIC_ANNOTATIONS_ENABLED=0"]

# Flags GN passes to every link of an executable or a DLL, in its order:
# //build/config/compiler:optimize (an optimized build drops unreferenced
# code) and :symbols; then the first of BUILDCONFIG.gn's
# _windows_linker_configs, //build/config/win:default_incremental_linking,
# :sdk_link and :common_linker_setup (:delay_loads and :console, the last
# two, follow below). The mode decides three of them for x64: an unoptimized
# build links incrementally and without address space layout randomization,
# an optimized one does neither; an arm64 build does neither in any mode
# (`_GN_CPUS`). Each entry is the flags and the mode they belong to (None:
# every mode).
_OPT = "opt"
_NOT_OPT = "not opt"

def _link_flags(cpu):
    gn_cpu = _GN_CPUS[cpu]
    if gn_cpu.debug_links_differ:
        incremental = [
            (["/INCREMENTAL"], _NOT_OPT),
            (["/INCREMENTAL:NO"], _OPT),
        ]
        dynamic_base = [
            (["/DYNAMICBASE:NO"], _NOT_OPT),
            (["/DYNAMICBASE"], _OPT),
        ]
    else:
        incremental = [(["/INCREMENTAL:NO"], None)]
        dynamic_base = [(["/DYNAMICBASE"], None)]
    return [
        (["/OPT:REF"], _OPT),
        (["/DEBUG"], None),
    ] + incremental + [
        ([
            gn_cpu.machine_flag,
            "/FIXED:NO",
            "/ignore:4199",
            "/ignore:4221",
            "/NXCOMPAT",
            "/maxilksize:2147483647",
        ], None),
    ] + dynamic_base

# //build/config/win:delay_loads, next on GN's link line: four DLLs a binary
# loads at their first use. GN has them as a config of their own so that a
# target which links neither the C runtime nor kernel32 can remove it --
# lld-link pulls in the delay-load helper, which needs both, for any
# /DELAYLOAD -- and they are a feature of their own here for the same:
# `features = ["-delay_loads"]` (the snapshot DLLs, which hold data alone).
_DELAY_LOAD_FLAGS = [
    "/DELAYLOAD:dbghelp.dll",
    "/DELAYLOAD:dwmapi.dll",
    "/DELAYLOAD:shell32.dll",
    "/DELAYLOAD:uxtheme.dll",
]

# //build/config/win:console, the last of them.
_CONSOLE_FLAGS = ["/SUBSYSTEM:CONSOLE,10.0"]

# //build/config:default_libs, the system libraries of every executable and
# DLL.
_LINK_LIBS = [
    "advapi32.lib",
    "comdlg32.lib",
    "delayimp.lib",
    "dnsapi.lib",
    "iphlpapi.lib",
    "msimg32.lib",
    "odbc32.lib",
    "odbccp32.lib",
    "ole32.lib",
    "oleaut32.lib",
    "psapi.lib",
    "shell32.lib",
    "shlwapi.lib",
    "Rpcrt4.lib",
    "uuid.lib",
    "version.lib",
    "wininet.lib",
    "winmm.lib",
    "winspool.lib",
    "ws2_32.lib",
]

# GN's `alink` tool: `/ignore:4221`, an object that defines no symbol.
_ARCHIVE_FLAGS = ["/ignore:4221"]

def _defines(names):
    return ["-D" + name for name in names]

def _flags(actions, flags):
    return flag_set(actions = actions, flag_groups = [flag_group(flags = flags)])

def _flag_feature(name, actions, flags, enabled = True):
    return feature(name = name, enabled = enabled, flag_sets = [_flags(actions, flags)])

def _mode_feature(name, compile_actions, flags, assemble_actions, defines):
    # A compilation mode: its flags and defines on the compiles, its defines
    # alone on an assembly (GN's `asm` tool takes a target's defines and
    # include directories, and of the flags its asmflags).
    flag_sets = [_flags(compile_actions, flags + _defines(defines))]
    if assemble_actions:
        flag_sets.append(_flags(assemble_actions, _defines(defines)))
    return feature(name = name, enabled = False, flag_sets = flag_sets)

def _link_flag_sets(cpu):
    # _link_flags() as flag sets, each under its mode.
    modes = {
        None: [],
        _OPT: [with_feature_set(features = ["opt"])],
        _NOT_OPT: [with_feature_set(not_features = ["opt"])],
    }
    return [
        flag_set(
            actions = _LINK_ACTIONS,
            flag_groups = [flag_group(flags = flags)],
            with_features = modes[mode],
        )
        for flags, mode in _link_flags(cpu)
    ]

def _named(kind):
    # An entry of `libraries_to_link` of one kind, by its name.
    return flag_group(
        flags = ["%{libraries_to_link.name}"],
        expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = kind),
    )

def _libraries_to_link():
    # What Bazel links, one entry after another: object files, the import
    # libraries of DLLs, static libraries -- an alwayslink one whole, which
    # is a GN source_set's objects on the link line.
    return flag_group(
        iterate_over = "libraries_to_link",
        expand_if_available = "libraries_to_link",
        flag_groups = [
            flag_group(
                iterate_over = "libraries_to_link.object_files",
                flag_groups = [flag_group(flags = ["%{libraries_to_link.object_files}"])],
                expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "object_file_group"),
            ),
            _named("object_file"),
            _named("interface_library"),
            flag_group(
                flag_groups = [
                    flag_group(
                        flags = ["%{libraries_to_link.name}"],
                        expand_if_false = "libraries_to_link.is_whole_archive",
                    ),
                    flag_group(
                        flags = ["/WHOLEARCHIVE:%{libraries_to_link.name}"],
                        expand_if_true = "libraries_to_link.is_whole_archive",
                    ),
                ],
                expand_if_equal = variable_with_value(name = "libraries_to_link.type", value = "static_library"),
            ),
        ],
    )

def _impl(ctx):
    # The package's directory, which clang-cl and lld-link take as
    # /winsysroot: the directory of a file at its root. Bazel passes it to
    # the `sysroot` feature below as %{sysroot}.
    sysroot = ctx.file.sysroot_marker.dirname

    # GN's CPU of the target; the actions that read a source through the
    # preprocessor: the compiles and, where clang-cl assembles, the
    # assembly.
    cpu = ctx.attr.gn_cpu
    assemble_actions = _ASSEMBLE_ACTIONS if _GN_CPUS[cpu].assembles else []
    preprocess_actions = _COMPILE_ACTIONS + assemble_actions

    features = [
        # No GCC command lines: every feature a compile, a link or an
        # archive needs is in this list, in the order of its flags.
        feature(name = "no_legacy_features"),

        # The compiler runs under its GNU name (the file's comment): this
        # says whose command line follows, ahead of every other argument.
        _flag_feature("driver_mode", preprocess_actions, ["--driver-mode=cl"]),
        _flag_feature("nologo", _COMPILE_ACTIONS + _LINK_ACTIONS + _ARCHIVE_ACTIONS, ["/nologo"]),

        # Compile, in the order of GN's `cc` and `cxx` tools: the defines,
        # the include directories, the flags of every target, the mode's,
        # the language's, then a target's own.
        _flag_feature("flutter_defines", preprocess_actions, _defines(_DEFINES)),
        feature(
            name = "preprocessor_defines",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = preprocess_actions,
                    flag_groups = [
                        flag_group(
                            flags = ["-D%{preprocessor_defines}"],
                            iterate_over = "preprocessor_defines",
                        ),
                    ],
                ),
            ],
        ),
        # Every include directory with -I, as GN passes them and as the
        # other toolchains do (cc_toolchain_config.bzl).
        feature(
            name = "include_paths",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = preprocess_actions,
                    flag_groups = [
                        flag_group(
                            flags = ["-I%{quote_include_paths}"],
                            iterate_over = "quote_include_paths",
                        ),
                        flag_group(
                            flags = ["-I%{include_paths}"],
                            iterate_over = "include_paths",
                        ),
                        flag_group(
                            flags = ["-I%{system_include_paths}"],
                            iterate_over = "system_include_paths",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "flutter_compile_flags",
            enabled = True,
            flag_sets = [_flags(_COMPILE_ACTIONS, _compile_flags(cpu))] + (
                [_flags(assemble_actions, _cpu_compile_flags(cpu))] if assemble_actions else []
            ),
        ),
        # Compilation modes; Bazel enables exactly one of dbg/opt/fastbuild.
        _mode_feature("dbg", _COMPILE_ACTIONS, _DBG_COMPILE_FLAGS, assemble_actions, _DBG_DEFINES),
        _mode_feature("fastbuild", _COMPILE_ACTIONS, _FASTBUILD_COMPILE_FLAGS, assemble_actions, _DBG_DEFINES),
        _mode_feature("opt", _COMPILE_ACTIONS, _OPT_COMPILE_FLAGS, assemble_actions, _OPT_DEFINES),
        # GN's win_thin_lto, which BUILDCONFIG.gn lists right after the
        # optimization's config for every target of a build that is not
        # unoptimized: -flto=thin on the compiles under enable_lto and
        # use_thin_lto, and nothing on the link (the file's comment). Under
        # the opt mode alone, as tools/gn turns LTO off in an unoptimized
        # build; without `thin_lto` nothing, as full LTO is nothing on
        # Windows.
        feature(
            name = "win_thin_lto",
            enabled = ctx.attr.lto and ctx.attr.thin_lto,
            requires = [feature_set(features = ["opt"])],
            flag_sets = [_flags(_COMPILE_ACTIONS, _THIN_LTO_COMPILE_FLAGS)],
        ),
        _flag_feature("flutter_c_flags", _C_COMPILE_ACTIONS, _C_FLAGS),
        _flag_feature("flutter_cxx_flags", _CXX_COMPILE_ACTIONS, _CXX_FLAGS),
        feature(
            name = "user_compile_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _COMPILE_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["%{user_compile_flags}"],
                            iterate_over = "user_compile_flags",
                            expand_if_available = "user_compile_flags",
                        ),
                    ],
                ),
            ],
        ),
        # GN's `/showIncludes:user`: the headers a compile read, the
        # package's and the compiler's own aside, on its output, where
        # Bazel reads them (MSVC writes no dependency file). VSLANG keeps
        # the note's wording English. An assembly says them too: GN's `asm`
        # tool does not ask, and tracks no header of an assembly; Bazel
        # tracks them, and this is how it learns which.
        feature(
            name = "parse_showincludes",
            enabled = True,
            flag_sets = [_flags(preprocess_actions, ["/showIncludes:user"])],
            env_sets = [
                env_set(
                    actions = preprocess_actions,
                    env_entries = [env_entry(key = "VSLANG", value = "1033")],
                ),
            ],
        ),
        feature(name = "no_dotd_file", enabled = True),
        # The Visual Studio package: /winsysroot, as GN's compiles name it;
        # a link's is spelled with a colon, and stands where GN's links
        # have LIB in their environment -- as an assembly's stands where
        # GN's `asm` tool has INCLUDE in its.
        feature(
            name = "sysroot",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = preprocess_actions,
                    flag_groups = [
                        flag_group(
                            flags = ["/winsysroot%{sysroot}"],
                            expand_if_available = "sysroot",
                        ),
                    ],
                ),
                flag_set(
                    actions = _LINK_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["/winsysroot:%{sysroot}"],
                            expand_if_available = "sysroot",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "compiler_output_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = preprocess_actions,
                    flag_groups = [
                        flag_group(
                            flags = ["/Fo%{output_file}"],
                            expand_if_available = "output_file",
                            expand_if_not_available = "output_assembly_file",
                        ),
                        flag_group(
                            flags = ["/Fa%{output_file}"],
                            expand_if_available = "output_assembly_file",
                        ),
                        flag_group(
                            flags = ["/P", "/Fi%{output_file}"],
                            expand_if_available = "output_preprocess_file",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "compiler_input_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = preprocess_actions,
                    flag_groups = [
                        flag_group(
                            flags = ["/c", "%{source_file}"],
                            expand_if_available = "source_file",
                        ),
                    ],
                ),
            ],
        ),
        # A compile's arguments in a response file: a command line on
        # Windows holds 32,767 characters.
        feature(name = "compiler_param_file", enabled = True),

        # Link, in the order of GN's `link` and `solink` tools: the output,
        # the inputs, a target's own flags and libraries, the system
        # libraries, the flags of every link.
        feature(
            name = "output_execpath_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS + _ARCHIVE_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["/OUT:%{output_execpath}"],
                            expand_if_available = "output_execpath",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "shared_flag",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _DYNAMIC_LIBRARY_LINK_ACTIONS,
                    flag_groups = [
                        flag_group(flags = ["/DLL"]),
                        flag_group(
                            flags = ["/IMPLIB:%{interface_library_output_path}"],
                            expand_if_available = "interface_library_output_path",
                        ),
                    ],
                ),
            ],
        ),
        _flag_feature("flutter_archive_flags", _ARCHIVE_ACTIONS, _ARCHIVE_FLAGS),
        feature(
            name = "linkstamps",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["%{linkstamp_paths}"],
                            iterate_over = "linkstamp_paths",
                            expand_if_available = "linkstamp_paths",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "libraries_to_link",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["%{libopts}"],
                            iterate_over = "libopts",
                            expand_if_available = "libopts",
                        ),
                    ],
                ),
                flag_set(
                    actions = _LINK_ACTIONS + _ARCHIVE_ACTIONS,
                    flag_groups = [_libraries_to_link()],
                ),
            ],
        ),
        feature(
            name = "def_file",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["/DEF:%{def_file_path}", "/ignore:4070"],
                            expand_if_available = "def_file_path",
                        ),
                    ],
                ),
            ],
        ),
        feature(
            name = "user_link_flags",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["%{user_link_flags}"],
                            iterate_over = "user_link_flags",
                            expand_if_available = "user_link_flags",
                        ),
                    ],
                ),
            ],
        ),
        _flag_feature("flutter_link_libs", _LINK_ACTIONS, _LINK_LIBS),
        feature(name = "flutter_link_flags", enabled = True, flag_sets = _link_flag_sets(cpu)),

        # GN's delay_loads and console, in their place after the flags
        # above: the first a feature a target can turn off.
        _flag_feature("delay_loads", _LINK_ACTIONS, _DELAY_LOAD_FLAGS),
        _flag_feature("flutter_console_subsystem", _LINK_ACTIONS, _CONSOLE_FLAGS),

        # The path of its PDB that a link writes into an executable: the
        # file's name alone (lld-link's %_PDB%). The linker's default, and
        # so GN's, is the file's absolute path on the machine that linked:
        # under Bazel a sandbox's or a remote worker's, which is of no use
        # to whoever gets the binary and differs from one machine to the
        # next. A debugger that does not find the path looks for the name
        # beside the binary. An executable's alone: a DLL's link gets the
        # name from its target (build_defs/cc/shared_library.bzl: GN's name
        # of the file, under which an archive carries it), whose options
        # come before these, and the linker reads the last.
        _flag_feature("pdb_name", [ACTION_NAMES.cpp_link_executable], ["/PDBALTPATH:%%_PDB%%"]),
        # A link's and an archive's arguments in a response file, as GN's
        # tools have them.
        feature(
            name = "linker_param_file",
            enabled = True,
            flag_sets = [
                flag_set(
                    actions = _LINK_ACTIONS + _ARCHIVE_ACTIONS,
                    flag_groups = [
                        flag_group(
                            flags = ["@%{linker_param_file}"],
                            expand_if_available = "linker_param_file",
                        ),
                    ],
                ),
            ],
        ),
        feature(name = "archive_param_file", enabled = True),

        # What Bazel asks about a Windows toolchain. Its outputs have
        # Windows' names (the artifact name patterns below); a DLL a binary
        # depends on is copied beside it, since Windows has no rpath; a DLL
        # is linked against through its import library; nothing strips a
        # binary (the PDB holds the symbols), and every link that writes
        # one says so, for Bazel to declare the file: /DEBUG is on every
        # link.
        feature(
            name = "targets_windows",
            enabled = True,
            implies = ["copy_dynamic_libraries_to_binary"],
        ),
        feature(name = "copy_dynamic_libraries_to_binary"),
        feature(name = "supports_dynamic_linker", enabled = True),
        feature(name = "supports_interface_shared_libraries", enabled = True),
        feature(name = "has_configured_linker_path"),
        feature(name = "no_stripping", enabled = True),
        feature(name = "generate_pdb_file", enabled = True),
    ]

    compiler = tool(tool = ctx.file.clang_cl)
    linker = tool(tool = ctx.file.lld_link)
    action_configs = [
        action_config(action_name = name, enabled = True, tools = [compiler])
        for name in preprocess_actions
    ] + [
        action_config(action_name = name, enabled = True, tools = [linker], implies = ["has_configured_linker_path"])
        for name in _LINK_ACTIONS
    ] + [
        action_config(
            action_name = ACTION_NAMES.cpp_link_static_library,
            enabled = True,
            tools = [tool(tool = ctx.file.llvm_lib)],
        ),
    ]

    return cc_common.create_cc_toolchain_config_info(
        ctx = ctx,
        toolchain_identifier = ctx.attr.toolchain_identifier,
        host_system_name = "local",
        target_system_name = ctx.attr.target_system_name,
        target_cpu = ctx.attr.target_cpu,
        target_libc = "msvcrt",
        compiler = "clang-cl",
        abi_version = "local",
        abi_libc_version = "local",
        features = features,
        action_configs = action_configs,
        artifact_name_patterns = [
            artifact_name_pattern(category_name = "object_file", prefix = "", extension = ".obj"),
            artifact_name_pattern(category_name = "static_library", prefix = "", extension = ".lib"),
            artifact_name_pattern(category_name = "alwayslink_static_library", prefix = "", extension = ".lo.lib"),
            artifact_name_pattern(category_name = "executable", prefix = "", extension = ".exe"),
            artifact_name_pattern(category_name = "dynamic_library", prefix = "", extension = ".dll"),
            artifact_name_pattern(category_name = "interface_library", prefix = "", extension = ".if.lib"),
        ],
        builtin_sysroot = sysroot,
        # The package's headers (the compiler's, under VC; the SDK's, under
        # Windows Kits) and clang's own are inputs as directories, through
        # the toolchain's files; a header from one of them need not be
        # declared file by file. (/showIncludes:user names none of them.)
        cxx_builtin_include_directories = [
            "%sysroot%/VC",
            "%sysroot%/Windows Kits",
            "%workspace%/" + ctx.file.resource_include_marker.dirname,
        ],
    )

flutter_windows_cc_toolchain_config = rule(
    implementation = _impl,
    doc = "C/C++ toolchain configuration reproducing the GN build's flags for its Windows clang-cl toolchain.",
    attrs = {
        "toolchain_identifier": attr.string(mandatory = True),
        "target_system_name": attr.string(mandatory = True, doc = "Target triple: x86_64-pc-windows-msvc."),
        "target_cpu": attr.string(mandatory = True, doc = "Bazel's legacy CPU name: x64_windows."),
        "gn_cpu": attr.string(
            mandatory = True,
            values = ["arm64", "x64"],
            doc = "GN's name of the CPU built for (its current_cpu): what the two CPUs' command lines differ in.",
        ),
        "clang_cl": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "The compiler driver, for C and C++: the package's clang, which is clang-cl by the `--driver-mode=cl` it gets as its first argument (the file's comment).",
        ),
        "lld_link": attr.label(mandatory = True, allow_single_file = True, doc = "The linker."),
        "llvm_lib": attr.label(mandatory = True, allow_single_file = True, doc = "The librarian (GN's `lld-link /lib`)."),
        "sysroot_marker": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "A file at the root of the Visual Studio package (@win_toolchain's BUILD file): its directory is /winsysroot.",
        ),
        "resource_include_marker": attr.label(
            mandatory = True,
            allow_single_file = True,
            doc = "A file in clang's builtin include directory (lib/clang/<version>/include); the directory is a builtin include directory.",
        ),
        "lto": attr.bool(
            default = False,
            doc = "Whether the build has link-time optimization on (GN's enable_lto). On Windows it is ThinLTO or " +
                  "nothing: see `thin_lto`.",
        ),
        "thin_lto": attr.bool(
            default = False,
            doc = "Whether the build's LTO is ThinLTO (GN's use_thin_lto): with `lto`, an optimized build compiles " +
                  "with -flto=thin (the `win_thin_lto` feature); nothing without `lto`.",
        ),
    },
    provides = [CcToolchainConfigInfo],
)

# The CPUs by GN's names: the constraint, the triple (the one GN's snapshot
# rules give the compiler for a Windows target's assembly,
# flutter/build/dart/internal/flutter_snapshot.gni), Bazel's legacy name,
# and the Visual Studio package's libraries a link for it reads.
_CPUS = {
    "arm64": struct(
        constraint = "@platforms//cpu:aarch64",
        triple = "aarch64-pc-windows-msvc",
        legacy_cpu = "arm64_windows",
        link_files = "link_files_arm64",
    ),
    "x64": struct(
        constraint = "@platforms//cpu:x86_64",
        triple = "x86_64-pc-windows-msvc",
        legacy_cpu = "x64_windows",
        link_files = "link_files",
    ),
}

_WINDOWS = ["@platforms//os:windows"]

# The machines that run a Windows toolchain: a Windows host, whose clang
# package names its programs with `.exe`, or another host, for the cross
# toolchain.
_EXEC_OSES = {
    "linux": struct(
        constraint = "@platforms//os:linux",
        suffix = "",
    ),
    "windows": struct(
        constraint = "@platforms//os:windows",
        suffix = ".exe",
    ),
}

def windows_clang_toolchain(name, exec_cpu, target_cpu, clang, package = "@win_toolchain", exec_os = "windows"):
    """Declares a Windows cc_toolchain, `name`, its `<name>_toolchain` and the files and configuration behind it.

    Args:
      name: the cc_toolchain's name (windows_x64_clang).
      exec_cpu: the CPU of the machine that runs the toolchain, "x64".
      target_cpu: the CPU built for, "x64" or "arm64".
      clang: the clang repository of the machine that runs it (@clang_windows_x64).
      package: the repository of the Visual Studio package (headers and
        libraries as directory inputs; its BUILD file marks its root).
      exec_os: the OS of the machine that runs the toolchain: "windows", or
        "linux" for the cross toolchain.
    """
    exec = _CPUS[exec_cpu]
    exec_machine = _EXEC_OSES[exec_os]
    target = _CPUS[target_cpu]

    # The compiler under its GNU name (the file's comment).
    clang_cl = clang + "//:bin/clang" + exec_machine.suffix
    lld_link = clang + "//:bin/lld-link" + exec_machine.suffix
    llvm_lib = clang + "//:bin/llvm-lib" + exec_machine.suffix

    # Each group names its program too: an action's inputs are its group's
    # files; the Windows package's compiler group names clang-cl (what GN's
    # own builds run), and the Linux package's groups are those of its
    # GCC-style toolchains, which hold clang and ld.lld but not lld-link.
    native.filegroup(
        name = name + "_compiler_files",
        srcs = [
            clang_cl,
            clang + "//:compiler_files",
            package + "//:compile_files",
        ],
        target_compatible_with = _WINDOWS,
    )
    native.filegroup(
        name = name + "_linker_files",
        srcs = [
            lld_link,
            clang + "//:linker_files",
            package + "//:" + target.link_files,
        ],
        target_compatible_with = _WINDOWS,
    )
    native.filegroup(
        name = name + "_ar_files",
        srcs = [
            llvm_lib,
            clang + "//:ar_files",
        ],
        target_compatible_with = _WINDOWS,
    )
    native.filegroup(
        name = name + "_all_files",
        srcs = [
            ":" + name + "_ar_files",
            ":" + name + "_compiler_files",
            ":" + name + "_linker_files",
            clang + "//:all_files",
        ],
        target_compatible_with = _WINDOWS,
    )
    flutter_windows_cc_toolchain_config(
        name = name + "_config",
        clang_cl = clang_cl,
        gn_cpu = target_cpu,
        lld_link = lld_link,
        llvm_lib = llvm_lib,
        lto = select({
            "//engine/src/flutter/build/bazel:lto_enabled": True,
            "//conditions:default": False,
        }),
        resource_include_marker = clang + "//:resource_include_marker",
        sysroot_marker = package + "//:BUILD.bazel",
        target_compatible_with = _WINDOWS,
        target_cpu = target.legacy_cpu,
        target_system_name = target.triple,
        thin_lto = select({
            "//engine/src/flutter/build/bazel:thin_lto_enabled": True,
            "//conditions:default": False,
        }),
        toolchain_identifier = name,
    )
    cc_toolchain(
        name = name,
        all_files = ":" + name + "_all_files",
        ar_files = ":" + name + "_ar_files",
        compiler_files = ":" + name + "_compiler_files",
        dwp_files = ":empty",
        linker_files = ":" + name + "_linker_files",
        objcopy_files = ":empty",
        strip_files = ":empty",
        supports_param_files = True,
        target_compatible_with = _WINDOWS,
        toolchain_config = ":" + name + "_config",
        toolchain_identifier = name,
    )
    native.toolchain(
        name = name + "_toolchain",
        exec_compatible_with = [exec_machine.constraint, exec.constraint],
        target_compatible_with = _WINDOWS + [target.constraint],
        toolchain = ":" + name,
        toolchain_type = "@bazel_tools//tools/cpp:toolchain_type",
    )
