// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/hybrid_frame_packet.h"

#include <memory>

#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/surface/android_surface_mock.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

using ::testing::_;
using ::testing::InSequence;
using ::testing::Return;

constexpr int kWidthPx = 300;
constexpr int kHeightPx = 200;
constexpr int kResizedWidthPx = 400;

class FakeSurface : public Surface {
 public:
  explicit FakeSurface(std::function<void()> on_destroy = nullptr)
      : on_destroy_(std::move(on_destroy)) {}
  ~FakeSurface() override {
    if (on_destroy_) {
      on_destroy_();
    }
  }
  bool IsValid() override { return true; }
  std::unique_ptr<SurfaceFrame> AcquireFrame(const DlISize& size) override {
    return nullptr;
  }
  DlMatrix GetRootTransformation() const override { return DlMatrix(); }
  GrDirectContext* GetContext() override { return nullptr; }

 private:
  std::function<void()> on_destroy_;
};

class FakeSurfaceFactory : public AndroidSurfaceFactory {
 public:
  std::function<void()> on_gpu_surface_destroy;

  std::unique_ptr<AndroidSurface> CreateSurface() override {
    auto surface = std::make_unique<AndroidSurfaceMock>();
    ON_CALL(*surface, IsValid()).WillByDefault(Return(true));
    ON_CALL(*surface, SetNativeWindow(_, _)).WillByDefault(Return(true));
    ON_CALL(*surface, CreateGPUSurface(_)).WillByDefault([this](auto*) {
      return std::make_unique<FakeSurface>(on_gpu_surface_destroy);
    });
    return surface;
  }
};

TEST(HybridFramePacketTest, MailboxLatestWinsReleasesSupersededImage) {
  auto jni = std::make_shared<JNIMock>();
  EXPECT_CALL(*jni, ReleaseHybridImage(11)).Times(1);
  EXPECT_CALL(*jni, ReleaseHybridImage(22)).Times(0);

  FramePacketMailbox mailbox;
  auto p1 = std::make_unique<FramePacket>();
  p1->background_image = AcquiredHybridImage(11, jni);
  auto r1 = mailbox.Publish(std::move(p1));
  EXPECT_TRUE(r1.accepted);
  EXPECT_TRUE(r1.schedule_drain);
  EXPECT_EQ(r1.superseded_packet, nullptr);

  auto p2 = std::make_unique<FramePacket>();
  p2->background_image = AcquiredHybridImage(22, jni);
  auto r2 = mailbox.Publish(std::move(p2));
  EXPECT_TRUE(r2.accepted);
  EXPECT_FALSE(r2.schedule_drain);
  ASSERT_NE(r2.superseded_packet, nullptr);
  r2.superseded_packet.reset();

  auto taken = mailbox.Take();
  ASSERT_NE(taken, nullptr);
  EXPECT_EQ(taken->background_image.TakeId(), 22);
}

TEST(HybridFramePacketTest, MailboxResetReopensAndCloseRejects) {
  auto jni = std::make_shared<JNIMock>();
  EXPECT_CALL(*jni, ReleaseHybridImage(33)).Times(1);
  EXPECT_CALL(*jni, ReleaseHybridImage(44)).Times(1);

  FramePacketMailbox mailbox;
  auto p1 = std::make_unique<FramePacket>();
  p1->background_image = AcquiredHybridImage(33, jni);
  mailbox.Publish(std::move(p1));

  // ResetAndTake drops pending packet but keeps mailbox open.
  auto dropped = mailbox.ResetAndTake();
  ASSERT_NE(dropped, nullptr);
  dropped.reset();
  EXPECT_FALSE(mailbox.IsClosed());

  auto p2 = std::make_unique<FramePacket>();
  auto r2 = mailbox.Publish(std::move(p2));
  EXPECT_TRUE(r2.accepted);
  EXPECT_TRUE(r2.schedule_drain);

  // CloseAndTake rejects future publishes.
  mailbox.CloseAndTake();
  EXPECT_TRUE(mailbox.IsClosed());
  auto p3 = std::make_unique<FramePacket>();
  p3->background_image = AcquiredHybridImage(44, jni);
  auto r3 = mailbox.Publish(std::move(p3));
  EXPECT_FALSE(r3.accepted);
  ASSERT_NE(r3.superseded_packet, nullptr);
}

TEST(HybridFramePacketTest, ImageLayerPoolDestroysGpuSurfaceBeforeRetiring) {
  auto jni = std::make_shared<JNIMock>();
  auto factory = std::make_shared<FakeSurfaceFactory>();
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  int next_reader_id = 1;
  ON_CALL(*jni, CreateHybridSurface(_, _)).WillByDefault([&](int32_t, int32_t) {
    return std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
        next_reader_id++, window);
  });

  bool gpu_surface_destroyed = false;
  bool retired_after_gpu_destroy = false;
  factory->on_gpu_surface_destroy = [&]() { gpu_surface_destroyed = true; };
  EXPECT_CALL(*jni, RetireHybridSurface(1)).WillOnce([&](int32_t) {
    retired_after_gpu_destroy = gpu_surface_destroyed;
  });
  EXPECT_CALL(*jni, RetireHybridSurface(2)).Times(1);

  ImageLayerPool pool;
  bool destroyed = false;
  ImageLayer* bg1 = pool.GetOrCreateBackgroundLayer(
      DlISize(kWidthPx, kHeightPx), nullptr, jni, factory, &destroyed);
  ASSERT_NE(bg1, nullptr);
  EXPECT_FALSE(destroyed);
  EXPECT_EQ(bg1->reader_id, 1);

  // Same size reuses layer.
  ImageLayer* bg1_again = pool.GetOrCreateBackgroundLayer(
      DlISize(kWidthPx, kHeightPx), nullptr, jni, factory, &destroyed);
  EXPECT_EQ(bg1_again, bg1);
  EXPECT_FALSE(destroyed);

  // Different size destroys old GPU surface BEFORE retiring reader 1.
  ImageLayer* bg2 = pool.GetOrCreateBackgroundLayer(
      DlISize(kResizedWidthPx, kHeightPx), nullptr, jni, factory, &destroyed);
  ASSERT_NE(bg2, nullptr);
  EXPECT_TRUE(destroyed);
  EXPECT_EQ(bg2->reader_id, 2);
  EXPECT_TRUE(retired_after_gpu_destroy);

  EXPECT_TRUE(pool.DestroyAllLayers());
}

}  // namespace
}  // namespace testing
}  // namespace flutter
