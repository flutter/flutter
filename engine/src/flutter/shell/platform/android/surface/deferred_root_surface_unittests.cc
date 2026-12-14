// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface/deferred_root_surface.h"

#include <memory>
#include <optional>

#include "flutter/display_list/dl_color.h"
#include "flutter/flow/surface_frame.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {
namespace {

constexpr int kFrameWidthPx = 400;
constexpr int kFrameHeightPx = 300;
constexpr int kDamageSizePx = 50;

class FakeInnerSurface : public Surface {
 public:
  bool valid = true;
  bool context_current_ok = true;
  int acquire_count = 0;
  int encode_count = 0;
  int submit_count = 0;
  int make_current_count = 0;
  std::optional<DlIRect> last_submitted_existing_damage;

  bool IsValid() override { return valid; }

  std::unique_ptr<SurfaceFrame> AcquireFrame(const DlISize& size) override {
    ++acquire_count;
    SurfaceFrame::FramebufferInfo info;
    info.supports_readback = true;
    info.supports_partial_repaint = true;
    info.existing_damage =
        DlIRect::MakeXYWH(0, 0, kDamageSizePx, kDamageSizePx);
    return std::make_unique<SurfaceFrame>(
        /*surface=*/nullptr, info,
        [this](const SurfaceFrame&, DlCanvas*) {
          ++encode_count;
          return true;
        },
        [this](const SurfaceFrame& frame) {
          ++submit_count;
          last_submitted_existing_damage =
              frame.framebuffer_info().existing_damage;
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
  EXPECT_TRUE(inner_ptr->last_submitted_existing_damage.has_value());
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

TEST(DeferredRootSurfaceTest, DeferredSubmitReplaysToInnerAndClearsDamage) {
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
  EXPECT_FALSE(inner_ptr->last_submitted_existing_damage.has_value());

  // First direct frame after deferring also clears stale partial damage once.
  defer = false;
  auto direct1 = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(direct1, nullptr);
  EXPECT_TRUE(direct1->Submit());
  EXPECT_FALSE(inner_ptr->last_submitted_existing_damage.has_value());

  // Subsequent direct frame preserves partial damage.
  auto direct2 = surface.AcquireFrame(DlISize(kFrameWidthPx, kFrameHeightPx));
  ASSERT_NE(direct2, nullptr);
  EXPECT_TRUE(direct2->Submit());
  EXPECT_TRUE(inner_ptr->last_submitted_existing_damage.has_value());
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
