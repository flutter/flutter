// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface/deferred_root_surface.h"

#include <memory>

#include "flutter/display_list/dl_color.h"
#include "flutter/flow/surface_frame.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

// Arbitrary non-zero dimensions for synthetic root frames in tests.
constexpr int kFrameWidthPx = 400;
constexpr int kFrameHeightPx = 300;

class FakeInnerSurface : public Surface {
 public:
  bool valid = true;
  bool context_current_ok = true;
  int acquire_count = 0;
  int encode_count = 0;
  int submit_count = 0;
  int make_current_count = 0;

  bool IsValid() override { return valid; }

  std::unique_ptr<SurfaceFrame> AcquireFrame(const DlISize& size) override {
    ++acquire_count;
    SurfaceFrame::FramebufferInfo info;
    info.supports_readback = true;
    return std::make_unique<SurfaceFrame>(
        /*surface=*/nullptr, info,
        [this](const SurfaceFrame&, DlCanvas*) {
          ++encode_count;
          return true;
        },
        [this](const SurfaceFrame&) {
          ++submit_count;
          return true;
        },
        size, /*context_result=*/nullptr, /*display_list_fallback=*/true);
  }

  DlMatrix GetRootTransformation() const override { return DlMatrix(); }
  GrDirectContext* GetContext() override { return nullptr; }
  std::unique_ptr<GLContextResult> MakeRenderContextCurrent() override {
    ++make_current_count;
    return std::make_unique<GLContextDefaultResult>(context_current_ok);
  }
};

TEST(DeferredRootSurfaceTest, DirectPassthroughWhenNotDeferring) {
  auto inner = std::make_unique<FakeInnerSurface>();
  FakeInnerSurface* inner_ptr = inner.get();
  DeferredRootSurface surface(std::move(inner), []() { return false; });

  auto frame = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(frame, nullptr);
  EXPECT_FALSE(surface.IsDeferredFrame(*frame));
  EXPECT_EQ(inner_ptr->acquire_count, 1);
  EXPECT_TRUE(frame->Submit());
  EXPECT_EQ(inner_ptr->submit_count, 1);
}

TEST(DeferredRootSurfaceTest, DeferredUnsubmittedNeverAcquiresInner) {
  auto inner = std::make_unique<FakeInnerSurface>();
  FakeInnerSurface* inner_ptr = inner.get();
  DeferredRootSurface surface(std::move(inner), []() { return true; });

  auto frame = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(frame, nullptr);
  EXPECT_TRUE(surface.IsDeferredFrame(*frame));
  EXPECT_EQ(inner_ptr->acquire_count, 0);
  EXPECT_EQ(inner_ptr->make_current_count, 1);

  frame->Canvas()->DrawColor(DlColor::kBlue());
  sk_sp<DisplayList> dl1 = surface.GetOrBuildDisplayList(*frame);
  sk_sp<DisplayList> dl2 = surface.GetOrBuildDisplayList(*frame);
  EXPECT_NE(dl1, nullptr);
  EXPECT_EQ(dl1.get(), dl2.get());

  frame.reset();
  EXPECT_EQ(inner_ptr->acquire_count, 0);
  EXPECT_EQ(inner_ptr->submit_count, 0);
}

TEST(DeferredRootSurfaceTest, DeferredSubmitReplaysToInner) {
  auto inner = std::make_unique<FakeInnerSurface>();
  FakeInnerSurface* inner_ptr = inner.get();
  bool defer = true;
  DeferredRootSurface surface(std::move(inner), [&defer]() { return defer; });

  auto frame = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(frame, nullptr);
  frame->Canvas()->DrawColor(DlColor::kRed());
  // Build display list ahead of Submit (as HC exit dual-render does).
  ASSERT_NE(surface.GetOrBuildDisplayList(*frame), nullptr);
  EXPECT_TRUE(frame->Submit());
  EXPECT_EQ(inner_ptr->acquire_count, 1);
  EXPECT_EQ(inner_ptr->encode_count, 1);
  EXPECT_EQ(inner_ptr->submit_count, 1);

  // Frames go straight to the inner surface again once deferring ends.
  defer = false;
  auto direct = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(direct, nullptr);
  EXPECT_FALSE(surface.IsDeferredFrame(*direct));
  EXPECT_TRUE(direct->Submit());
  EXPECT_EQ(inner_ptr->acquire_count, 2);
  EXPECT_EQ(inner_ptr->submit_count, 2);
}

TEST(DeferredRootSurfaceTest, AcquireInnerFrameBypassesDeferral) {
  auto inner = std::make_unique<FakeInnerSurface>();
  FakeInnerSurface* inner_ptr = inner.get();
  DeferredRootSurface surface(std::move(inner), []() { return true; });

  auto inner_frame =
      surface.AcquireInnerFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(inner_frame, nullptr);
  EXPECT_FALSE(surface.IsDeferredFrame(*inner_frame));
  EXPECT_EQ(inner_ptr->acquire_count, 1);
}

TEST(DeferredRootSurfaceTest, InvalidSurfaceSizeOrContextReturnsNull) {
  DeferredRootSurface null_surface(/*inner=*/nullptr, []() { return true; });
  EXPECT_FALSE(null_surface.IsValid());
  EXPECT_EQ(null_surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx)),
            nullptr);
  EXPECT_EQ(
      null_surface.AcquireInnerFrame(DlISize(kFrameWidthPx, kFrameHeightPx)),
      nullptr);

  auto inner = std::make_unique<FakeInnerSurface>();
  FakeInnerSurface* inner_ptr = inner.get();
  DeferredRootSurface surface(std::move(inner), []() { return true; });
  EXPECT_EQ(surface.AcquireFrame(DlISize(0, kFrameHeightPx)), nullptr);
  EXPECT_EQ(surface.AcquireFrame(DlISize(kFrameWidthPx, -1)), nullptr);
  EXPECT_EQ(surface.AcquireInnerFrame(DlISize(0, kFrameHeightPx)), nullptr);

  inner_ptr->context_current_ok = false;
  EXPECT_EQ(surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx)),
            nullptr);
  EXPECT_EQ(inner_ptr->acquire_count, 0);

  inner_ptr->context_current_ok = true;
  inner_ptr->valid = false;
  EXPECT_EQ(surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx)),
            nullptr);
}

TEST(DeferredRootSurfaceTest, SafeWhenSurfaceDestroyedBeforeDeferredSubmit) {
  auto inner = std::make_unique<FakeInnerSurface>();
  auto surface = std::make_unique<DeferredRootSurface>(std::move(inner),
                                                       []() { return true; });

  auto frame = surface->AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(frame, nullptr);
  EXPECT_TRUE(frame->Encode());
  surface.reset();
  EXPECT_FALSE(frame->Submit());
}

}  // namespace
}  // namespace testing
}  // namespace flutter
