// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Checks that the Windows toolchain compiles and links the way the GN build
// does on Windows: clang-cl in MSVC's C++20 mode, 64-bit, against the
// Visual Studio package (Microsoft's C++ library and C runtime, linked
// statically, and the Windows SDK at Windows 10), with GN's defines, no
// exceptions and no RTTI, and the system libraries GN links everywhere.

// The SDK, as GN's defines shape it (WIN32_LEAN_AND_MEAN, NOMINMAX,
// UNICODE).
#include <windows.h>

// A library of //build/config:default_libs, which needs windows.h first.
#include <shlwapi.h>

#include <cstdint>
#include <sstream>
#include <string>
#include <vector>

#include "gtest/gtest.h"

extern "C" int FlutterBazelSmokeAddFromC(int a, int b);

namespace {

TEST(WindowsCcToolchain, LanguageStandard) {
  static_assert(_MSVC_LANG >= 202002L, "GN builds with /std:c++20");
  static_assert(sizeof(void*) == 8, "GN builds 64-bit binaries");
}

TEST(WindowsCcToolchain, CompilerIsClangCl) {
#if !defined(__clang__) || !defined(_MSC_VER)
  FAIL() << "the compiler is not clang in its MSVC mode";
#endif
#if !defined(_M_X64)
  FAIL() << "the target is not x64";
#endif
}

TEST(WindowsCcToolchain, UsesMicrosoftsLibrariesStatically) {
  // /MT or /MTd: the multithreaded C runtime, linked statically (no _DLL).
#if !defined(_MT) || defined(_DLL)
  FAIL() << "GN links the static C runtime (/MT, /MTd)";
#endif
  // The C++ library is the package's, not the engine's libc++
  // (BUILDCONFIG.gn's use_flutter_cxx is false on Windows).
#if defined(_LIBCPP_VERSION)
  FAIL() << "libc++ headers were used";
#endif
#if !defined(_MSVC_STL_VERSION)
  FAIL() << "the headers of Microsoft's C++ library were not used";
#endif
}

TEST(WindowsCcToolchain, DebugOrRelease) {
  // //build/config:debug with /MTd, or :release with /MT.
#if defined(_DEBUG) == defined(NDEBUG)
  FAIL() << "exactly one of _DEBUG and NDEBUG is defined in a GN build";
#endif
}

TEST(WindowsCcToolchain, TargetsWindows10) {
  // //build/config/win:winver and :sdk.
  EXPECT_EQ(_WIN32_WINNT, 0x0A00);
  EXPECT_EQ(WINVER, 0x0A00);
  EXPECT_EQ(NTDDI_VERSION, 0x0A000006);
}

TEST(WindowsCcToolchain, SdkAsGnsDefinesShapeIt) {
#if !defined(UNICODE) || !defined(_UNICODE)
  FAIL() << "GN builds with UNICODE and _UNICODE";
#endif
#if !defined(WIN32_LEAN_AND_MEAN) || !defined(NOMINMAX)
  FAIL() << "GN builds with WIN32_LEAN_AND_MEAN and NOMINMAX";
#endif
#if defined(min) || defined(max)
  FAIL() << "windows.h defined min or max in spite of NOMINMAX";
#endif
}

TEST(WindowsCcToolchain, NoExceptionsNoRtti) {
  EXPECT_EQ(_HAS_EXCEPTIONS, 0);
#if defined(__cpp_exceptions) || defined(_CPPUNWIND)
  FAIL() << "GN builds without /EH";
#endif
  // /GR- is clang-cl's -fno-rtti-data: the RTTI data goes, and _CPPRTTI
  // with it. typeid and dynamic_cast stay in the language, so __cpp_rtti is
  // defined in GN's build as it is here.
#if defined(_CPPRTTI)
  FAIL() << "GN builds with /GR-";
#endif
}

TEST(WindowsCcToolchain, CompilesC) {
  EXPECT_EQ(FlutterBazelSmokeAddFromC(40, 2), 42);
}

TEST(WindowsCcToolchain, StandardLibraryWorks) {
  std::vector<std::string> parts;
  parts.reserve(3);
  for (int i = 0; i < 3; ++i) {
    parts.push_back(std::to_string(i));
  }
  std::ostringstream joined;
  for (const auto& part : parts) {
    joined << part << ',';
  }
  EXPECT_EQ(joined.str(), "0,1,2,");
}

TEST(WindowsCcToolchain, LinksTheSdkAndGnsDefaultLibraries) {
  // kernel32, which every program links, and shlwapi, which a program
  // links because GN names it for every executable.
  EXPECT_NE(::GetCurrentProcessId(), 0u);
  wchar_t directory[MAX_PATH] = {};
  ASSERT_NE(::GetSystemDirectoryW(directory, MAX_PATH), 0u);
  EXPECT_NE(::PathFileExistsW(directory), FALSE);
}

}  // namespace
