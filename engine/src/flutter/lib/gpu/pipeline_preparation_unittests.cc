// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/pipeline_preparation.h"

#include <thread>

#include "gtest/gtest.h"

namespace flutter::gpu {
namespace {

using Status = PipelinePreparation::Status;

// The Dart `PipelineStatus` enum crosses as its index.
static_assert(static_cast<int>(Status::kPending) == 0);
static_assert(static_cast<int>(Status::kReady) == 1);
static_assert(static_cast<int>(Status::kFailed) == 2);

TEST(FlutterGpuPipelinePreparationTest, CompletesOnce) {
  PipelinePreparation preparation;
  EXPECT_EQ(preparation.GetStatus(), Status::kPending);
  EXPECT_TRUE(preparation.GetError().empty());

  EXPECT_TRUE(preparation.Complete(Status::kFailed, "reason"));
  EXPECT_EQ(preparation.GetStatus(), Status::kFailed);
  EXPECT_EQ(preparation.GetError(), "reason");

  // The first outcome stands.
  EXPECT_FALSE(preparation.Complete(Status::kReady));
  EXPECT_EQ(preparation.GetStatus(), Status::kFailed);
  EXPECT_EQ(preparation.GetError(), "reason");
}

// A callback added before the build finishes runs where it finishes, and one
// added afterwards runs at once.
TEST(FlutterGpuPipelinePreparationTest, RunsCallbacksWhenComplete) {
  PipelinePreparation preparation;
  int early = 0;
  std::thread::id early_thread;
  preparation.WhenComplete([&]() {
    early++;
    early_thread = std::this_thread::get_id();
    EXPECT_EQ(preparation.GetStatus(), Status::kReady);
  });
  EXPECT_EQ(early, 0);

  std::thread builder([&]() { preparation.Complete(Status::kReady); });
  const std::thread::id builder_thread = builder.get_id();
  builder.join();
  EXPECT_EQ(early, 1);
  EXPECT_EQ(early_thread, builder_thread);

  int late = 0;
  preparation.WhenComplete([&]() { late++; });
  EXPECT_EQ(late, 1);

  preparation.Complete(Status::kFailed, "ignored");
  EXPECT_EQ(early, 1);
  EXPECT_EQ(late, 1);
}

}  // namespace
}  // namespace flutter::gpu
