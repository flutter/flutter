// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The C++ half of a program of two translation units, one of each
// language, whose compiles and link the tests of the Windows toolchain's
// link-time optimization read (windows_lto_test.bzl).

extern "C" int FlutterBazelSmokeAddFromC(int a, int b);

int main(int argc, char** argv) {
  // The sum depends on the arguments, so the call is not folded away.
  return FlutterBazelSmokeAddFromC(argc, 2) == argc + 2 ? 0 : 1;
}
