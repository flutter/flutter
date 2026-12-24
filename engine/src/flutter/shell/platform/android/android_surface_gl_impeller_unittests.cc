// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_surface_gl_impeller.h"

#include <memory>

#include "flutter/impeller/renderer/testing/mocks.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using ::testing::Return;

TEST(AndroidSurfaceGLImpellerTest, ClearsContextForPowerVRRogueGE8OnAndroid10) {
  for (const char* renderer :
       {"PowerVR Rogue GE8100", "PowerVR Rogue GE8300", "PowerVR Rogue GE8320",
        "PowerVR Rogue GE8322"}) {
    EXPECT_TRUE(ShouldClearContextBetweenFrames(
        {.sdk_version = 29, .gl_renderer = renderer}))
        << renderer;
  }
}

TEST(AndroidSurfaceGLImpellerTest, ClearsContextForPowerVRBelowAndroid10) {
  EXPECT_TRUE(ShouldClearContextBetweenFrames(
      {.sdk_version = 28, .gl_renderer = "PowerVR Rogue GE8300"}));
}

TEST(AndroidSurfaceGLImpellerTest, DoesNotClearContextAboveAndroid10) {
  EXPECT_FALSE(ShouldClearContextBetweenFrames(
      {.sdk_version = 30, .gl_renderer = "PowerVR Rogue GE8300"}));
  EXPECT_FALSE(ShouldClearContextBetweenFrames(
      {.sdk_version = 30, .board_platform = "mt6765"}));
}

TEST(AndroidSurfaceGLImpellerTest, DoesNotClearContextForUnknownSdk) {
  EXPECT_FALSE(ShouldClearContextBetweenFrames(
      {.sdk_version = 0, .gl_renderer = "PowerVR Rogue GE8300"}));
}

TEST(AndroidSurfaceGLImpellerTest, DoesNotClearContextForOtherGpus) {
  for (const char* renderer :
       {"", "Mali-G52", "Adreno (TM) 610", "PowerVR Rogue GM9446",
        "PowerVR Rogue G6200", "PowerVR B-Series BXM-8-256"}) {
    EXPECT_FALSE(ShouldClearContextBetweenFrames(
        {.sdk_version = 29, .gl_renderer = renderer}))
        << renderer;
  }
}

TEST(AndroidSurfaceGLImpellerTest, ClearsContextForKnownMediaTekPlatforms) {
  for (const char* platform : {"mt6762", "mt6765", "MT6762", "MT6765V/WB"}) {
    EXPECT_TRUE(ShouldClearContextBetweenFrames(
        {.sdk_version = 29, .board_platform = platform}))
        << platform;
    EXPECT_TRUE(ShouldClearContextBetweenFrames(
        {.sdk_version = 29, .mediatek_platform = platform}))
        << platform;
  }
  EXPECT_FALSE(ShouldClearContextBetweenFrames(
      {.sdk_version = 29, .board_platform = "mt6771"}));
}

TEST(AndroidSurfaceGLImpellerTest, GetGLRendererStringIsEmptyForNullContext) {
  EXPECT_EQ(GetGLRendererString(nullptr), "");
}

TEST(AndroidSurfaceGLImpellerTest, GetGLRendererStringIsEmptyForNonGLES) {
  auto context = std::make_shared<impeller::testing::MockImpellerContext>();
  EXPECT_CALL(*context, GetBackendType())
      .WillRepeatedly(Return(impeller::Context::BackendType::kVulkan));
  EXPECT_EQ(GetGLRendererString(context), "");
}

}  // namespace testing
}  // namespace flutter
