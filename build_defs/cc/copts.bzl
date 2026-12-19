# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Compiler options that GN attaches per target rather than per toolchain.

GN compiles first-party code with the `chromium_code` and `//flutter:config`
configs and third-party code with `no_chromium_code`. Both configs end with
`default_warning_flags`, the list of warnings every target is built with,
-Werror included. Order matters: `-Wall -Wextra` re-enable warnings that the
list turns off (`-Wno-unused-parameter`, for instance), so the list has to
follow them. Bazel puts toolchain flags before a target's `copts`, which is
why the lists below repeat DEFAULT_WARNING_FLAGS after their own flags.

The toolchain applies the same list, minus -Werror, to everything it
compiles. That copy matters for dependencies built from upstream BUILD files
(abseil, googletest), whose copts are not ours: they enable warnings GN never
does -- abseil's -Wundef, for one, fires inside libc++'s <chrono> -- so
making them fatal would break builds GN accepts. -Werror therefore comes
from the engine's own copts, i.e. it covers engine code and every overlay.

BUILD files for engine code use FLUTTER_COPTS / FLUTTER_LOCAL_DEFINES; overlay
BUILD files for third-party trees use FLUTTER_THIRD_PARTY_COPTS, plus whatever
-Wno-* flags their BUILD.gn adds after it.
"""

# `default_warning_flags` in //build/config/compiler/BUILD.gn (clang, Linux).
DEFAULT_WARNING_FLAGS = [
    # Enables.
    "-Wendif-labels",  # Weird old-style text after an #endif.
    # Disables.
    "-Wno-missing-field-initializers",  # "struct foo f = {0};"
    "-Wno-unused-parameter",  # Unused function parameters.
    "-Werror",  # Warnings as errors.
    "-Wno-unused-but-set-parameter",
    "-Wno-unused-but-set-variable",
    # Needed for compiling Skia with clang-12
    "-Wno-psabi",
    "-Wno-implicit-int-float-conversion",
    "-Wno-deprecated-copy",
    # Needed for nlohmann/json.
    "-Wno-deprecated-literal-operator",
    # Unqualified std::move is pretty common.
    "-Wno-unqualified-std-cast-call",
    # Needed by skia, imgui, swiftshader, and angle
    "-Wno-nontrivial-memcall",
    "-Wno-non-c-typedef-for-linkage",
    "-Wno-range-loop-construct",
]

# What the toolchain passes to every compile (see the module docstring).
TOOLCHAIN_WARNING_FLAGS = [flag for flag in DEFAULT_WARNING_FLAGS if flag != "-Werror"]

# The same under is_mac: GN adds -Wunguarded-availability for the Apple
# platforms (a method newer than the deployment target, used unguarded),
# and -Wno-deprecated-declarations because tools/gn sets
# allow_deprecated_api_calls on a Mac (OpenGL is deprecated there, and the
# shell still has a GL backend).
MACOS_DEFAULT_WARNING_FLAGS = DEFAULT_WARNING_FLAGS + [
    "-Wunguarded-availability",
    "-Wno-deprecated-declarations",
]
MACOS_TOOLCHAIN_WARNING_FLAGS = [flag for flag in MACOS_DEFAULT_WARNING_FLAGS if flag != "-Werror"]

# The same under is_android: GN adds -Wno-deprecated-literal-operator for
# clang on every platform but Android (`!is_android && is_clang`), so the
# Android lists go without it.
ANDROID_DEFAULT_WARNING_FLAGS = [
    flag
    for flag in DEFAULT_WARNING_FLAGS
    if flag != "-Wno-deprecated-literal-operator"
]
ANDROID_TOOLCHAIN_WARNING_FLAGS = [flag for flag in ANDROID_DEFAULT_WARNING_FLAGS if flag != "-Werror"]

# `default_warning_flags` as the same file has it under `is_wasm`: the four
# the branch adds (zlib's, freetype2's, -Wno-sign-conversion) and without
# the two it adds for clang on the other platforms, which the Emscripten
# SDK's clang (20) does not know. The Emscripten toolchain passes this
# list, minus -Werror, to every compile (toolchains/emscripten).
WASM_DEFAULT_WARNING_FLAGS = [
    "-Wendif-labels",
    "-Wno-missing-field-initializers",
    "-Wno-unused-parameter",
    "-Werror",
    "-Wno-shift-negative-value",
    "-Wno-unused-function",
    "-Wno-unused-variable",
    "-Wno-sign-conversion",
    "-Wno-unused-but-set-parameter",
    "-Wno-unused-but-set-variable",
    "-Wno-psabi",
    "-Wno-implicit-int-float-conversion",
    "-Wno-deprecated-copy",
    "-Wno-deprecated-literal-operator",
    "-Wno-non-c-typedef-for-linkage",
    "-Wno-range-loop-construct",
]

# `default_warning_flags` under is_win, where the compiler is clang-cl:
# the warnings of MSVC's numbering GN turns off, the two it adds for remote
# compiles (`is_clang && use_rbe`: a remote compile does not keep the case
# of a file's name, and CI's builds are remote), and clang's four. No
# -Werror among them: on Windows that is //flutter:config's /WX, first-party
# code's alone (FLUTTER_COPTS). The Windows toolchain passes this list to
# every compile (toolchains/windows_toolchain.bzl).
WINDOWS_DEFAULT_WARNING_FLAGS = [
    # Permanent.
    "/wd4091",  # typedef warning from dbghelp.h
    "/wd4722",  # destructor never returns
    # Investigate.
    "/wd4312",  # int to pointer of greater size conversion.
    "/wd4838",  # Narrowing conversion required.
    "/wd4172",  # Returning address of local.
    "/wd4005",  # Redefinition of macros for PRId64 etc.
    "/wd4311",  # Pointer truncation from PVOID to DWORD.
    "/wd4477",  # Format string requires wchar_t*
    "-Wno-nonportable-include-path",
    "-Wno-nonportable-system-include-path",
    "-Wno-ignored-pragma-optimize",
    "-Wno-unqualified-std-cast-call",
    "-Wno-deprecated-literal-operator",
    "-Wno-nontrivial-memcall",
]
WINDOWS_TOOLCHAIN_WARNING_FLAGS = WINDOWS_DEFAULT_WARNING_FLAGS

# The per-target lists differ by platform where GN's configs test is_wasm,
# is_android and is_win: a select() over the platforms' OS, which a BUILD
# file's `copts = FLUTTER_COPTS + [...]` composes with. Labels, since the
# overlays of external repositories load this file too.
_ANDROID = Label("@platforms//os:android")
_IOS = Label("@platforms//os:ios")
_WASM = Label("@platforms//os:emscripten")
_MACOS = Label("@platforms//os:macos")
_WINDOWS = Label("@platforms//os:windows")

def _by_platform(other, wasm, android, windows, macos = None):
    return select({
        _ANDROID: android,
        _WASM: wasm,
        _MACOS: other if macos == None else macos,
        _WINDOWS: windows,
        "//conditions:default": other,
    })

# //build/config/compiler:chromium_code (cflags): first-party code and the
# few third-party targets GN does not switch to no_chromium_code. Goes with
# FLUTTER_LOCAL_DEFINES. No -Wall -Wextra under is_wasm and is_win.
CHROMIUM_CODE_COPTS = _by_platform(
    [
        "-Wall",
        "-Wextra",
    ] + DEFAULT_WARNING_FLAGS,
    WASM_DEFAULT_WARNING_FLAGS,
    [
        "-Wall",
        "-Wextra",
    ] + ANDROID_DEFAULT_WARNING_FLAGS,
    WINDOWS_DEFAULT_WARNING_FLAGS,
    [
        "-Wall",
        "-Wextra",
    ] + MACOS_DEFAULT_WARNING_FLAGS,
)

# //build/config/compiler:chromium_code (cflags) + //flutter:config, which
# on Windows makes warnings errors (/WX) before it names its one warning.
FLUTTER_COPTS = CHROMIUM_CODE_COPTS + select({
    _WINDOWS: ["/WX"],
    "//conditions:default": [],
}) + [
    "-Wunreachable-code",
]

# //flutter/common/config.gni's flutter_cflags_objc and flutter_cflags_objcc:
# the Objective-C flags of the Apple embeddings and their tests (ARC, the
# selector and override checks as errors). Plain lists, since a file names
# them inside a select() branch (testing's suites under test_enable_metal),
# where a select() cannot nest: macOS's extra -fapplication-extension is
# MACOS_CFLAGS_OBJC's, below. Nothing compiles Objective-C off the Apple
# platforms.
FLUTTER_CFLAGS_OBJC = [
    "-Werror=overriding-method-mismatch",
    "-Werror=undeclared-selector",
    "-fobjc-arc",
]

FLUTTER_CFLAGS_OBJCC = FLUTTER_CFLAGS_OBJC

# The same under is_mac: the macOS embedding's code is safe for app
# extensions too.
MACOS_CFLAGS_OBJC = FLUTTER_CFLAGS_OBJC + ["-fapplication-extension"]

MACOS_CFLAGS_OBJCC = MACOS_CFLAGS_OBJC

# //build/config/compiler:chromium_code (defines): the C99 macros, and, off
# Linux (and without a sanitizer), a fortified libc -- `!is_linux ||
# !is_clang`, so Android's, macOS's and iOS's first-party compiles have
# _FORTIFY_SOURCE=2 and the Linux host's do not (nor does a build with a
# sanitizer, and Linux has the only one); no_chromium_code (third-party)
# never does. The config is empty under is_wasm and under is_win: the web's
# compiles and Windows' define neither.
FLUTTER_LOCAL_DEFINES = select({
    _WASM: [],
    _WINDOWS: [],
    _ANDROID: [
        "__STDC_CONSTANT_MACROS",
        "__STDC_FORMAT_MACROS",
        "_FORTIFY_SOURCE=2",
    ],
    _IOS: [
        "__STDC_CONSTANT_MACROS",
        "__STDC_FORMAT_MACROS",
        "_FORTIFY_SOURCE=2",
    ],
    _MACOS: [
        "__STDC_CONSTANT_MACROS",
        "__STDC_FORMAT_MACROS",
        "_FORTIFY_SOURCE=2",
    ],
    "//conditions:default": [
        "__STDC_CONSTANT_MACROS",
        "__STDC_FORMAT_MACROS",
    ],
})

# //build/config/compiler:no_chromium_code (clang): the two clang flags,
# -Wno-deprecated-non-prototype on every platform but wasm, then the
# platform's default_warning_flags.
FLUTTER_THIRD_PARTY_COPTS = _by_platform(
    [
        # TODO(zra): Remove when zlib no longer needs this.
        # https://github.com/flutter/flutter/issues/103568
        "-Wno-deprecated-non-prototype",
        "-Wno-newline-eof",
        "-Wno-typedef-redefinition",
    ] + DEFAULT_WARNING_FLAGS,
    [
        "-Wno-newline-eof",
        "-Wno-typedef-redefinition",
    ] + WASM_DEFAULT_WARNING_FLAGS,
    [
        "-Wno-deprecated-non-prototype",
        "-Wno-newline-eof",
        "-Wno-typedef-redefinition",
    ] + ANDROID_DEFAULT_WARNING_FLAGS,
    [
        "-Wno-deprecated-non-prototype",
        "-Wno-newline-eof",
        "-Wno-typedef-redefinition",
    ] + WINDOWS_DEFAULT_WARNING_FLAGS,
    [
        "-Wno-deprecated-non-prototype",
        "-Wno-newline-eof",
        "-Wno-typedef-redefinition",
    ] + MACOS_DEFAULT_WARNING_FLAGS,
)

# config.gni's `feature_defines_list`: the runtime mode and slimpeller as
# macros, which //flutter/common:flutter_config (converted from GN) carries to
# every engine library. GN's final `else` (FLUTTER_RUNTIME_MODE=0, an unknown
# mode) cannot happen here: the `runtime_mode` flag only takes the four.
FLUTTER_FEATURE_DEFINES = [
    "FLUTTER_RUNTIME_MODE_DEBUG=1",
    "FLUTTER_RUNTIME_MODE_PROFILE=2",
    "FLUTTER_RUNTIME_MODE_RELEASE=3",
    "FLUTTER_RUNTIME_MODE_JIT_RELEASE=4",
    "DART_LEGACY_API=[[deprecated]]",
] + select({
    "//engine/src/flutter/common:runtime_mode_debug": [
        "FLUTTER_RUNTIME_MODE=1",
        "FLUTTER_JIT_RUNTIME=1",
    ],
    "//engine/src/flutter/common:runtime_mode_profile": ["FLUTTER_RUNTIME_MODE=2"],
    "//engine/src/flutter/common:runtime_mode_release": [
        "FLUTTER_RUNTIME_MODE=3",
        "FLUTTER_RELEASE=1",
    ],
    "//engine/src/flutter/common:runtime_mode_jit_release": [
        "FLUTTER_RUNTIME_MODE=4",
        "FLUTTER_RELEASE=1",
        "FLUTTER_JIT_RUNTIME=1",
    ],
}) + select({
    "//engine/src/flutter/common:slimpeller_enabled": ["SLIMPELLER=1"],
    "//conditions:default": [],
})
