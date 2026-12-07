// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/flutter_linux_application.h"

#include <cstdlib>
#include <optional>
#include <string>

#include "gtest/gtest.h"

namespace flutter {
namespace testing {

namespace {

// Sets an environment variable for the lifetime of this object.
class ScopedEnvironmentVariable {
 public:
  ScopedEnvironmentVariable(const char* name, const char* value) : name_(name) {
    const char* old_value = getenv(name);
    if (old_value != nullptr) {
      old_value_ = old_value;
    }
    setenv(name, value, 1);
  }

  ~ScopedEnvironmentVariable() {
    if (old_value_.has_value()) {
      setenv(name_.c_str(), old_value_->c_str(), 1);
    } else {
      unsetenv(name_.c_str());
    }
  }

 private:
  std::string name_;
  std::optional<std::string> old_value_;
};

}  // namespace

TEST(FlutterLinuxApplicationTest, CreateWithoutDisplayServerFails) {
  ScopedEnvironmentVariable wayland_display(
      "WAYLAND_DISPLAY", "flutter-linux-test-no-such-display");
  FlutterLinuxResult result;
  EXPECT_EQ(FlutterLinuxApplication::Create(&result), nullptr);
  EXPECT_EQ(result, kFlutterLinuxResultNoDisplay);
}

TEST(FlutterLinuxApplicationTest, RunReturnsIfQuit) {
  FlutterLinuxResult result;
  std::unique_ptr<FlutterLinuxApplication> application =
      FlutterLinuxApplication::Create(&result);
  if (application == nullptr) {
    GTEST_SKIP() << "No display server or GPU available";
  }

  application->Quit();
  application->Run();
}

}  // namespace testing
}  // namespace flutter
