// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_TESTING_TESTING_H_
#define FLUTTER_TESTING_TESTING_H_

#include <string>
#include <string_view>
#include <vector>

#include "flutter/fml/file.h"
#include "flutter/fml/mapping.h"
#include "flutter/testing/assertions.h"
#include "gtest/gtest.h"

// Skips the current GoogleTest in release runtime modes (release and
// jit_release).
#define FLUTTER_GTEST_SKIP_RELEASE()                                        \
  do {                                                                      \
    if constexpr ((FLUTTER_RUNTIME_MODE != FLUTTER_RUNTIME_MODE_DEBUG) &&   \
                  (FLUTTER_RUNTIME_MODE != FLUTTER_RUNTIME_MODE_PROFILE)) { \
      GTEST_SKIP();                                                         \
    }                                                                       \
  } while (false)

namespace flutter::testing {

//------------------------------------------------------------------------------
/// @brief      Returns the root of the source tree (the GN `//` directory).
///
///             The build system compiles a default location into the test
///             executable. Setting the `FLUTTER_TEST_SOURCE_DIR` environment
///             variable overrides it, which lets test runners relocate the
///             sources (for example when running from a sandbox or runfiles
///             tree).
///
/// @return     The source path.
///
const char* GetSourcePath();

//------------------------------------------------------------------------------
/// @brief      Returns the directory containing the test fixture for the target
///             if this target has fixtures configured. If there are no
///             fixtures, this is a link error. If you see a linker error on
///             this symbol, the unit-test target needs to depend on a
///             `test_fixtures` target.
///
///             Setting the `FLUTTER_TEST_FIXTURES_DIR` environment variable
///             overrides the compiled-in location.
///
/// @return     The fixtures path.
///
const char* GetFixturesPath();

//------------------------------------------------------------------------------
/// @brief      Returns the directory containing assets shared across all tests.
///
///             Setting the `FLUTTER_TEST_TESTING_ASSETS_DIR` environment
///             variable overrides the compiled-in location.
///
/// @return     The testing assets path.
///
const char* GetTestingAssetsPath();

//------------------------------------------------------------------------------
/// @brief      Returns the URI the Dart compiler recorded for a source file of
///             the tree, for `Dart_LookupLibrary` and the like: the build's
///             source root URI prefix followed by `relative_path`, a path
///             relative to the source root (`flutter/runtime/fixtures/...`).
///             A GN build compiles sources as `file://` plus their absolute
///             paths; other builds may compile under a virtual root scheme.
///
///             Setting the `FLUTTER_TEST_SOURCE_URI_PREFIX` environment
///             variable overrides the compiled-in prefix.
///
/// @param[in]  relative_path  The path relative to the source root.
///
/// @return     The URI.
///
std::string GetSourceUri(std::string_view relative_path);

//------------------------------------------------------------------------------
/// @name       Compiled-in default locations.
///
///             These are not implemented in this library. The build system
///             generates a translation unit defining them for every test
///             executable (see the `fixtures_location` template in
///             `//flutter/testing/testing.gni`). Tests must not call them
///             directly; use the accessors above, which honor the environment
///             overrides.
///
/// @{
const char* GetCompiledInSourcePath();
const char* GetCompiledInFixturesPath();
const char* GetCompiledInTestingAssetsPath();
const char* GetCompiledInSourceUriPrefix();
/// @}

//------------------------------------------------------------------------------
/// @brief      Returns the default path to kernel_blob.bin. This file is within
///             the directory returned by `GetFixturesPath()`.
///
/// @return     The kernel file path.
///
std::string GetDefaultKernelFilePath();

//------------------------------------------------------------------------------
/// @brief      Opens the fixtures directory for the unit-test harness.
///
/// @return     The file descriptor of the fixtures directory.
///
fml::UniqueFD OpenFixturesDirectory();

//------------------------------------------------------------------------------
/// @brief      Opens a fixture of the given file name.
///
/// @param[in]  fixture_name  The fixture name
///
/// @return     The file descriptor of the given fixture. An invalid file
///             descriptor is returned in case the fixture is not found.
///
fml::UniqueFD OpenFixture(const std::string& fixture_name);

//------------------------------------------------------------------------------
/// @brief      Opens a fixture of the given file name and returns a mapping to
///             its contents.
///
/// @param[in]  fixture_name  The fixture name
///
/// @return     A mapping to the contents of fixture or null if the fixture does
///             not exist or its contents cannot be mapped in.
///
std::unique_ptr<fml::Mapping> OpenFixtureAsMapping(
    const std::string& fixture_name);

//------------------------------------------------------------------------------
/// @brief      Gets the name of the currently running test. This is useful in
///             generating logs or assets based on test name.
///
/// @return     The current test name.
///
std::string GetCurrentTestName();

enum class MemsetPatternOp {
  kMemsetPatternOpSetBuffer,
  kMemsetPatternOpCheckBuffer,
};

//------------------------------------------------------------------------------
/// @brief      Depending on the operation, either scribbles a known pattern
///             into the buffer or checks if that pattern is present in an
///             existing buffer. This is a portable variant of the
///             memset_pattern class of methods that also happen to do assert
///             that the same pattern exists.
///
/// @param      buffer  The buffer
/// @param[in]  size    The size
/// @param[in]  op      The operation
///
/// @return     If the result of the operation was a success.
///
bool MemsetPatternSetOrCheck(uint8_t* buffer, size_t size, MemsetPatternOp op);

bool MemsetPatternSetOrCheck(std::vector<uint8_t>& buffer, MemsetPatternOp op);

}  // namespace flutter::testing

#endif  // FLUTTER_TESTING_TESTING_H_
