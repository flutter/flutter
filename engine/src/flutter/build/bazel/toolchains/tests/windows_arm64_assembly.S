// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// A source the preprocessor reads before the assembler does (its name ends
// in .S), for the tests of the arm64 Windows toolchain's assembly
// (windows_cpu_test.bzl): one function that returns. GN's arm64 Windows
// toolchain gives such a file to clang-cl; its x64 one has no tool for it.

#define FLUTTER_WINDOWS_ARM64_ASSEMBLY_NAME flutter_windows_arm64_assembly

.text
.globl FLUTTER_WINDOWS_ARM64_ASSEMBLY_NAME
FLUTTER_WINDOWS_ARM64_ASSEMBLY_NAME:
ret
