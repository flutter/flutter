// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// A stand-in for the assembly gen_snapshot writes of an AOT snapshot for
// Windows (the Dart VM's assembly image writer): data under a global name,
// and the linker directive that exports the name from the DLL the object is
// linked into. The compiler runs the preprocessor over it first, as over the
// snapshot's: the name of either file ends in .S.

#define FLUTTER_WINDOWS_SNAPSHOT_TEST_WORD 0x464c5554

.section .rodata
.globl kFlutterWindowsSnapshotTestData
.balign 16, 0
kFlutterWindowsSnapshotTestData:
.long FLUTTER_WINDOWS_SNAPSHOT_TEST_WORD

.section .drectve,"yni"
.ascii " /EXPORT:kFlutterWindowsSnapshotTestData"
