// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <memory>
#include <new>

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder.h"
#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_2.h"

#include "flutter/flow/embedded_views.h"
#include "flutter/flow/surface.h"
#include "flutter/fml/make_copyable.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/thread.h"
#include "flutter/shell/common/thread_host.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/surface/android_surface.h"
#include "flutter/shell/platform/android/surface/android_surface_mock.h"
#include "flutter/shell/platform/android/surface/deferred_root_surface.h"
#include "flutter/testing/post_task_sync.h"
#include "flutter/testing/testing.h"

#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "third_party/skia/include/core/SkSurface.h"
#include "third_party/skia/include/gpu/ganesh/GrDirectContext.h"

namespace flutter {
namespace testing {

using ::testing::_;
using ::testing::ByMove;
using ::testing::InSequence;
using ::testing::Return;

constexpr int64_t kImplicitViewId = 0;

// Shared logical geometry constants for Classic HC Frame-Packet tests.
constexpr int32_t kTestFrameWidth = 100;
constexpr int32_t kTestFrameHeight = 100;
constexpr int32_t kTestResizedWidth = 200;
constexpr int32_t kTestResizedHeight = 150;
constexpr int64_t kTestPlatformViewId = 7;
constexpr DlScalar kTestViewSize = 50.0f;
constexpr DlScalar kTestOverlayOrigin = 10.0f;
constexpr DlScalar kTestOverlaySize = 20.0f;
constexpr double kTestDpr = 1.0;

class TestAndroidSurfaceFactory : public AndroidSurfaceFactory {
 public:
  using TestSurfaceProducer =
      std::function<std::unique_ptr<AndroidSurface>(void)>;
  explicit TestAndroidSurfaceFactory(TestSurfaceProducer&& surface_producer) {
    surface_producer_ = surface_producer;
  }

  ~TestAndroidSurfaceFactory() override = default;

  std::unique_ptr<AndroidSurface> CreateSurface() override {
    return surface_producer_();
  }

 private:
  TestSurfaceProducer surface_producer_;
};

class SurfaceMock : public Surface {
 public:
  MOCK_METHOD(bool, IsValid, (), (override));

  MOCK_METHOD(std::unique_ptr<SurfaceFrame>,
              AcquireFrame,
              (const DlISize& size),
              (override));

  MOCK_METHOD(DlMatrix, GetRootTransformation, (), (const, override));

  MOCK_METHOD(GrDirectContext*, GetContext, (), (override));

  MOCK_METHOD(std::unique_ptr<GLContextResult>,
              MakeRenderContextCurrent,
              (),
              (override));
};

namespace {

TaskRunners GetTaskRunnersForFixture() {
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  auto& loop = fml::MessageLoop::GetCurrent();
  return {
      "test",
      loop.GetTaskRunner(),  // platform
      loop.GetTaskRunner(),  // raster
      loop.GetTaskRunner(),  // ui
      loop.GetTaskRunner()   // io
  };
}

std::unique_ptr<SurfaceFrame> MakeNullSurfaceFrame(const DlISize& size,
                                                   bool* submitted = nullptr) {
  SurfaceFrame::FramebufferInfo framebuffer_info;
  return std::make_unique<SurfaceFrame>(
      SkSurfaces::Null(size.width, size.height), framebuffer_info,
      [](const SurfaceFrame&, DlCanvas*) { return true; },
      [submitted](const SurfaceFrame&) {
        if (submitted) {
          *submitted = true;
        }
        return true;
      },
      size);
}

struct HybridFramePacketHarness {
  std::shared_ptr<JNIMock> jni_mock = std::make_shared<JNIMock>();
  AndroidContext android_context{AndroidRenderingAPI::kSoftware};
  std::unique_ptr<ThreadHost> thread_host;
  TaskRunners task_runners;
  std::shared_ptr<HybridCompositionState> hc_state =
      std::make_shared<HybridCompositionState>();
  SurfaceMock* root_inner_ptr = nullptr;
  std::unique_ptr<DeferredRootSurface> deferred_root;
  std::shared_ptr<DeferredRootSurfaceSlot> deferred_slot =
      std::make_shared<DeferredRootSurfaceSlot>();
  std::atomic<int> schedule_frame_count{0};
  std::shared_ptr<TestAndroidSurfaceFactory> surface_factory;
  std::unique_ptr<AndroidExternalViewEmbedder> embedder;

  explicit HybridFramePacketHarness(const std::string& label)
      : thread_host(std::make_unique<ThreadHost>(
            "io.flutter.test." + label + ".",
            ThreadHost::Type::kPlatform | ThreadHost::Type::kRaster)),
        task_runners("test",
                     thread_host->platform_thread->GetTaskRunner(),
                     thread_host->raster_thread->GetTaskRunner(),
                     thread_host->platform_thread->GetTaskRunner(),
                     thread_host->raster_thread->GetTaskRunner()) {
    auto root_inner = std::make_unique<SurfaceMock>();
    EXPECT_CALL(*root_inner, IsValid()).WillRepeatedly(Return(true));
    ON_CALL(*root_inner, MakeRenderContextCurrent()).WillByDefault([]() {
      return std::make_unique<GLContextDefaultResult>(true);
    });
    root_inner_ptr = root_inner.get();
    // DeferredRootSurface owns an fml::WeakPtrFactory that is created and
    // dereferenced exclusively on the raster thread (matching
    // PlatformViewAndroid::CreateRenderingSurface).
    PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
      deferred_root = std::make_unique<DeferredRootSurface>(
          std::move(root_inner),
          [state = hc_state]() { return state->ShouldDeferRootSurface(); });
      *deferred_slot = deferred_root->GetWeakPtr();
    });

    surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
      EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
          .WillRepeatedly(Return(true));
      EXPECT_CALL(*android_surface, CreateGPUSurface(_))
          .WillRepeatedly([](GrDirectContext*) {
            auto layer_surface = std::make_unique<SurfaceMock>();
            EXPECT_CALL(*layer_surface, IsValid()).WillRepeatedly(Return(true));
            EXPECT_CALL(*layer_surface, AcquireFrame(_))
                .WillRepeatedly([](const DlISize& size) {
                  return MakeNullSurfaceFrame(size);
                });
            return layer_surface;
          });
      return android_surface;
    });

    embedder = std::make_unique<AndroidExternalViewEmbedder>(
        android_context, jni_mock, surface_factory, task_runners, hc_state,
        deferred_slot, [this]() { schedule_frame_count.fetch_add(1); });
  }

  ~HybridFramePacketHarness() {
    PostTaskSync(task_runners.GetRasterTaskRunner(), [this]() {
      embedder.reset();
      deferred_root.reset();
    });
    DrainPlatform();
  }

  void DrainPlatform() const {
    PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});
  }
};

// Rasterizes one frame that composites `kTestPlatformViewId`. The packet it
// publishes is presented once the platform thread runs.
void RasterizeFrameWithPlatformView(HybridFramePacketHarness& h,
                                    const DlISize& size) {
  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
}

void RasterizeFrameWithoutPlatformViews(HybridFramePacketHarness& h,
                                        const DlISize& size) {
  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
}

}  // namespace

TEST(AndroidExternalViewEmbedder, CompositeEmbeddedView) {
  auto android_context = AndroidContext(AndroidRenderingAPI::kSoftware);
  auto embedder = std::make_unique<AndroidExternalViewEmbedder>(
      android_context, nullptr, nullptr, GetTaskRunnersForFixture());

  ASSERT_EQ(nullptr, embedder->CompositeEmbeddedView(0));
  embedder->PrerollCompositeEmbeddedView(
      0, std::make_unique<EmbeddedViewParams>());
  ASSERT_NE(nullptr, embedder->CompositeEmbeddedView(0));

  ASSERT_EQ(nullptr, embedder->CompositeEmbeddedView(1));
  embedder->PrerollCompositeEmbeddedView(
      1, std::make_unique<EmbeddedViewParams>());
  ASSERT_NE(nullptr, embedder->CompositeEmbeddedView(1));
}

TEST(AndroidExternalViewEmbedder, CancelFrame) {
  auto android_context = AndroidContext(AndroidRenderingAPI::kSoftware);
  auto embedder = std::make_unique<AndroidExternalViewEmbedder>(
      android_context, nullptr, nullptr, GetTaskRunnersForFixture());

  embedder->PrerollCompositeEmbeddedView(
      0, std::make_unique<EmbeddedViewParams>());
  embedder->CancelFrame();

  ASSERT_EQ(embedder->CompositeEmbeddedView(0), nullptr);
}

TEST(AndroidExternalViewEmbedder, NonHcSteadyStateSubmitsRootDirectly) {
  HybridFramePacketHarness h("NonHcSteadyState");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);

  EXPECT_TRUE(h.embedder->SupportsPartialRepaint());
  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, CreateHybridSurface(_, _)).Times(0);
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(_)).Times(0);

  bool root_submitted = false;
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([&](const DlISize& size) {
        return MakeNullSurfaceFrame(size, &root_submitted);
      });

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_TRUE(h.embedder->DidLastSubmitSucceed());
}

TEST(AndroidExternalViewEmbedder,
     HcEntryAndSteadyStatePublishesFramePacketWithOverlay) {
  HybridFramePacketHarness h("HcEntryWithOverlay");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  EXPECT_FALSE(h.embedder->SupportsPartialRepaint());
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(_)).Times(0);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });
  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);

  constexpr int32_t kBgReaderId = 101;
  constexpr int32_t kOverlayReaderId = 102;
  constexpr int64_t kBgImageId = 1001;
  constexpr int64_t kOverlayImageId = 1002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kOverlayReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kBgImageId));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kOverlayReaderId))
      .WillOnce(Return(kOverlayImageId));

  MutatorsStack mutators;
  {
    InSequence seq;
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kBgImageId)).Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewOnDisplayHybridPlatformView(
                                 kTestPlatformViewId, 0, 0,
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize), mutators))
        .Times(1);
    EXPECT_CALL(*h.jni_mock,
                FlutterViewDisplayHybridOverlaySurface(
                    0, static_cast<int32_t>(kTestOverlayOrigin),
                    static_cast<int32_t>(kTestOverlayOrigin),
                    static_cast<int32_t>(kTestOverlaySize),
                    static_cast<int32_t>(kTestOverlaySize), kOverlayImageId))
        .Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);
  }
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kOverlayReaderId)).Times(1);

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), mutators));
    h.embedder->CompositeEmbeddedView(kTestPlatformViewId)
        ->DrawRect(DlRect::MakeXYWH(kTestOverlayOrigin, kTestOverlayOrigin,
                                    kTestOverlaySize, kTestOverlaySize),
                   DlPaint());
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
  EXPECT_TRUE(h.embedder->DidLastSubmitSucceed());
}

TEST(AndroidExternalViewEmbedder,
     HcSynchronizeDisabledSubmitsRootAndSkipsBackgroundLayer) {
  HybridFramePacketHarness h("HcSyncDisabled");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);
  h.hc_state->synchronize_to_native_view_hierarchy.store(
      false, std::memory_order_release);

  EXPECT_FALSE(h.embedder->SupportsPartialRepaint());
  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, CreateHybridSurface(_, _)).Times(0);

  bool root_submitted = false;
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([&](const DlISize& size) {
        return MakeNullSurfaceFrame(size, &root_submitted);
      });

  MutatorsStack mutators;
  {
    InSequence seq;
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(0)).Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewOnDisplayHybridPlatformView(
                                 kTestPlatformViewId, 0, 0,
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize),
                                 static_cast<int32_t>(kTestViewSize), mutators))
        .Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, true)).Times(1);
  }

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), mutators));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
}

TEST(AndroidExternalViewEmbedder,
     HcExitReplaysRootRestoresContextAndPublishesExitPacket) {
  HybridFramePacketHarness h("HcExit");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 201;
  constexpr int64_t kEntryBgImageId = 2001;
  constexpr int64_t kExitBgImageId = 2002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kEntryBgImageId))
      .WillOnce(Return(kExitBgImageId));
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kEntryBgImageId))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();
  ASSERT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  // Frame 2: no platform view -> HC exit replays root surface, emits exit
  // packet with final matching background image, retires pool, restores GL
  // context.
  bool root_submitted = false;
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([&](const DlISize& size) {
        return MakeNullSurfaceFrame(size, &root_submitted);
      });
  // Expect two MakeRenderContextCurrent calls on exit: once in
  // DeferredRootSurface::AcquireFrame and once after retiring pooled layers.
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .Times(2)
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  {
    InSequence seq;
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kExitBgImageId))
        .Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(true, false)).Times(1);
  }

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidExternalViewEmbedder,
     StaleHcEpochPacketReleasesImagesWithoutPresenting) {
  HybridFramePacketHarness h("StaleEpoch");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 301;
  constexpr int64_t kBgImageId = 3001;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kBgImageId));
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(_)).Times(0);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(_, _)).Times(0);
  EXPECT_CALL(*h.jni_mock, ReleaseHybridImage(kBgImageId)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });

  // Pause platform thread while raster thread submits so we can bump hc_epoch
  // before the mailbox drain task runs.
  fml::AutoResetWaitableEvent platform_blocked;
  fml::AutoResetWaitableEvent resume_platform;
  h.task_runners.GetPlatformTaskRunner()->PostTask([&]() {
    platform_blocked.Signal();
    resume_platform.Wait();
  });
  platform_blocked.Wait();

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });

  h.hc_state->hc_epoch.fetch_add(1, std::memory_order_acq_rel);
  resume_platform.Signal();
  h.DrainPlatform();
}

TEST(AndroidExternalViewEmbedder,
     HcViewsAliveRaceBetweenAcquireAndSubmitFlattensAndReschedules) {
  HybridFramePacketHarness h("AliveRace");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, CreateHybridSurface(_, _)).Times(0);

  bool root_submitted = false;
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([&](const DlISize& size) {
        return MakeNullSurfaceFrame(size, &root_submitted);
      });

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    // Root frame acquired while hc_views_alive == false (non-deferred frame).
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    // hc_views_alive flips true before SubmitFlutterView.
    h.hc_state->hc_views_alive.store(true, std::memory_order_release);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    h.embedder->CompositeEmbeddedView(kTestPlatformViewId)
        ->DrawRect(DlRect::MakeXYWH(0, 0, kTestOverlaySize, kTestOverlaySize),
                   DlPaint());
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
  EXPECT_EQ(h.schedule_frame_count.load(), 1);
}

TEST(AndroidExternalViewEmbedder, AbortFrameSchedulesRetryUpToLimit) {
  HybridFramePacketHarness h("AbortRetryLimit");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 401;
  // Matches kMaxConsecutiveAbortRetries in external_view_embedder.cc.
  constexpr int kExpectedMaxRetries = 3;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillRepeatedly(Return(0));
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });

  // Submit one more frame than the retry cap; only kExpectedMaxRetries frames
  // should schedule a retry.
  for (int i = 0; i < kExpectedMaxRetries + 1; ++i) {
    PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
      h.embedder->BeginFrame(nullptr);
      h.embedder->PrepareFlutterView(frame_size, kTestDpr);
      h.embedder->PrerollCompositeEmbeddedView(
          kTestPlatformViewId,
          std::make_unique<EmbeddedViewParams>(
              DlMatrix::MakeTranslation({0, 0}),
              DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
      auto frame = h.deferred_root->AcquireFrame(frame_size);
      h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                    std::move(frame));
      h.embedder->EndFrame();
    });
    EXPECT_FALSE(h.embedder->DidLastSubmitSucceed());
  }
  h.DrainPlatform();
  EXPECT_EQ(h.schedule_frame_count.load(), kExpectedMaxRetries);
}

TEST(AndroidExternalViewEmbedder, ResizeAndTeardownRetireLayersAndKeepSession) {
  HybridFramePacketHarness h("ResizeAndTeardown");
  const DlISize size1(kTestFrameWidth, kTestFrameHeight);
  const DlISize size2(kTestResizedWidth, kTestResizedHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReader1 = 501;
  constexpr int32_t kBgReader2 = 502;
  constexpr int64_t kBgImage1 = 5001;
  constexpr int64_t kBgImage2 = 5002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestResizedWidth, kTestResizedHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader1, window))));
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestResizedWidth, kTestResizedHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader2, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader1))
      .WillOnce(Return(kBgImage1));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader2))
      .WillOnce(Return(kBgImage2));
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(_)).Times(2);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(2);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(2);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader1)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader2)).Times(1);
  // The session is still active, so Java keeps presenting its last frame.
  EXPECT_CALL(*h.jni_mock, FlutterViewTeardownHybridComposition()).Times(0);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });

  auto submit_hc_frame = [&](const DlISize& size) {
    PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
      h.embedder->BeginFrame(nullptr);
      h.embedder->PrepareFlutterView(size, kTestDpr);
      h.embedder->PrerollCompositeEmbeddedView(
          kTestPlatformViewId,
          std::make_unique<EmbeddedViewParams>(
              DlMatrix::MakeTranslation({0, 0}),
              DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
      auto frame = h.deferred_root->AcquireFrame(size);
      h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                    std::move(frame));
      h.embedder->EndFrame();
    });
    h.DrainPlatform();
  };

  submit_hc_frame(size1);
  submit_hc_frame(size2);

  const uint64_t epoch_before =
      h.hc_state->hc_epoch.load(std::memory_order_acquire);
  PostTaskSync(h.task_runners.GetPlatformTaskRunner(),
               [&]() { h.embedder->Teardown(); });
  h.DrainPlatform();

  // Teardown bumps hc_epoch twice (before and after raster cleanup latch) so
  // in-flight frames queued ahead of raster cleanup cannot resurrect HC views.
  EXPECT_EQ(h.hc_state->hc_epoch.load(std::memory_order_acquire),
            epoch_before + 2);
  EXPECT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidExternalViewEmbedder, TeardownKeepsSessionForNextRootSurface) {
  HybridFramePacketHarness h("TeardownKeepsSession");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReader1 = 701;
  constexpr int32_t kBgReader2 = 702;
  constexpr int64_t kBgImage1 = 7001;
  constexpr int64_t kBgImage2 = 7002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader1, window))))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader2, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader1))
      .WillOnce(Return(kBgImage1));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader2))
      .WillOnce(Return(kBgImage2));
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader1)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader2)).Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(2);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(2);
  EXPECT_CALL(*h.jni_mock, FlutterViewTeardownHybridComposition()).Times(0);
  // Neither frame touches the root surface.
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(_)).Times(0);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });
  {
    InSequence seq;
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kBgImage1)).Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kBgImage2)).Times(1);
  }

  RasterizeFrameWithPlatformView(h, frame_size);
  h.DrainPlatform();
  ASSERT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  PostTaskSync(h.task_runners.GetPlatformTaskRunner(),
               [&]() { h.embedder->Teardown(); });
  EXPECT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  // The first frame on the next root surface is an ordinary session frame.
  RasterizeFrameWithPlatformView(h, frame_size);
  h.DrainPlatform();

  EXPECT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
  EXPECT_TRUE(h.embedder->DidLastSubmitSucceed());
}

TEST(AndroidExternalViewEmbedder,
     SessionKeptAcrossTeardownExitsOnFrameWithoutPlatformViews) {
  HybridFramePacketHarness h("TeardownThenExit");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReader1 = 801;
  constexpr int32_t kBgReader2 = 802;
  constexpr int64_t kEntryBgImage = 8001;
  constexpr int64_t kExitBgImage = 8002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader1, window))))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReader2, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader1))
      .WillOnce(Return(kEntryBgImage));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReader2))
      .WillOnce(Return(kExitBgImage));
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader1)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReader2)).Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewTeardownHybridComposition()).Times(0);
  // Only the exit frame reaches the root surface.
  bool root_submitted = false;
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([&](const DlISize& size) {
        return MakeNullSurfaceFrame(size, &root_submitted);
      });
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });
  {
    InSequence seq;
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kEntryBgImage))
        .Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);
    // The exit carries a final background image, as it does without a
    // Teardown in between.
    EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kExitBgImage))
        .Times(1);
    EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(true, false)).Times(1);
  }

  RasterizeFrameWithPlatformView(h, frame_size);
  h.DrainPlatform();
  PostTaskSync(h.task_runners.GetPlatformTaskRunner(),
               [&]() { h.embedder->Teardown(); });
  ASSERT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
  ASSERT_FALSE(root_submitted);

  RasterizeFrameWithoutPlatformViews(h, frame_size);
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidExternalViewEmbedder,
     TeardownAfterUndeliveredExitPacketTearsDownJavaPresentation) {
  HybridFramePacketHarness h("TeardownDropsExit");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 901;
  constexpr int64_t kEntryBgImage = 9001;
  constexpr int64_t kExitBgImage = 9002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kEntryBgImage))
      .WillOnce(Return(kExitBgImage));
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kEntryBgImage)).Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);
  // The exit packet is dropped before Java sees it...
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kExitBgImage)).Times(0);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(true, _)).Times(0);
  EXPECT_CALL(*h.jni_mock, ReleaseHybridImage(kExitBgImage)).Times(1);
  // ...so Teardown ends the presentation itself.
  EXPECT_CALL(*h.jni_mock, FlutterViewTeardownHybridComposition()).Times(1);
  EXPECT_CALL(*h.root_inner_ptr, AcquireFrame(frame_size))
      .WillOnce([](const DlISize& size) { return MakeNullSurfaceFrame(size); });
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });

  RasterizeFrameWithPlatformView(h, frame_size);
  h.DrainPlatform();
  ASSERT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  // Hold the platform thread so the exit packet is still in the mailbox when
  // Teardown runs, ahead of the drain task queued behind it.
  fml::AutoResetWaitableEvent platform_blocked;
  fml::AutoResetWaitableEvent resume_platform;
  h.task_runners.GetPlatformTaskRunner()->PostTask([&]() {
    platform_blocked.Signal();
    resume_platform.Wait();
    h.embedder->Teardown();
  });
  platform_blocked.Wait();

  RasterizeFrameWithoutPlatformViews(h, frame_size);
  // Not ASSERT: returning here would leave the platform thread held.
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  resume_platform.Signal();
  h.DrainPlatform();
}

TEST(AndroidExternalViewEmbedder,
     EndHybridCompositionSessionEndsSessionAndTearsDownJavaPresentation) {
  HybridFramePacketHarness h("EndSession");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 1001;
  constexpr int64_t kBgImageId = 10001;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kBgImageId));
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kBgImageId)).Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewTeardownHybridComposition()).Times(1);
  EXPECT_CALL(*h.root_inner_ptr, MakeRenderContextCurrent())
      .WillRepeatedly(
          []() { return std::make_unique<GLContextDefaultResult>(true); });

  RasterizeFrameWithPlatformView(h, frame_size);
  h.DrainPlatform();
  ASSERT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));

  PostTaskSync(h.task_runners.GetPlatformTaskRunner(),
               [&]() { h.embedder->EndHybridCompositionSession(); });

  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidExternalViewEmbedder, PartialAbortDrainsUnacquiredOverlayBuffer) {
  HybridFramePacketHarness h("AbortDrainOverlay");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 601;
  constexpr int32_t kOverlayReaderId = 602;
  constexpr int64_t kStaleOverlayImageId = 6002;
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);

  EXPECT_CALL(*h.jni_mock,
              MaybeResizeSurfaceView(kTestFrameWidth, kTestFrameHeight))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              CreateHybridSurface(kTestFrameWidth, kTestFrameHeight))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kBgReaderId, window))))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              kOverlayReaderId, window))));
  // Background acquire fails -> embedder must drain the already-submitted
  // overlay reader and release its stale image immediately.
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId)).WillOnce(Return(0));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kOverlayReaderId))
      .WillOnce(Return(kStaleOverlayImageId));
  EXPECT_CALL(*h.jni_mock, ReleaseHybridImage(kStaleOverlayImageId)).Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(_)).Times(0);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kOverlayReaderId)).Times(1);

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    h.embedder->CompositeEmbeddedView(kTestPlatformViewId)
        ->DrawRect(DlRect::MakeXYWH(kTestOverlayOrigin, kTestOverlayOrigin,
                                    kTestOverlaySize, kTestOverlaySize),
                   DlPaint());
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame();
  });
  h.DrainPlatform();

  EXPECT_FALSE(h.embedder->DidLastSubmitSucceed());
  EXPECT_EQ(h.schedule_frame_count.load(), 1);
}

TEST(AndroidExternalViewEmbedder2,
     SwapsTransactionsAfterDisplayingPlatformViews) {
  auto jni_mock = std::make_shared<JNIMock>();
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  ThreadHost thread_host("io.flutter.test." + GetCurrentTestName() + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi | ThreadHost::Type::kRaster);
  TaskRunners task_runners(
      "test",
      thread_host.platform_thread->GetTaskRunner(),  // platform
      thread_host.raster_thread->GetTaskRunner(),    // raster
      thread_host.ui_thread->GetTaskRunner(),        // ui
      thread_host.io_thread->GetTaskRunner()         // io
  );
  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
    auto android_surface = std::make_unique<AndroidSurfaceMock>();
    EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
    EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
        .WillRepeatedly(Return(true));
    EXPECT_CALL(*android_surface, CreateGPUSurface(_))
        .WillRepeatedly(Return(ByMove(std::make_unique<SurfaceMock>())));
    return android_surface;
  });

  fml::RefPtr<AndroidNativeWindow> window =
      fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  EXPECT_CALL(*jni_mock, createOverlaySurface2())
      .WillRepeatedly(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto embedder = std::make_unique<AndroidExternalViewEmbedder2>(
      *android_context, jni_mock, surface_factory, task_runners);

  const DlISize frame_size(100, 100);
  const int64_t view_id = 42;
  MutatorsStack mutators;
  DlMatrix matrix = DlMatrix::MakeTranslation({0, 0});

  embedder->PrepareFlutterView(frame_size, 1.0);
  embedder->PrerollCompositeEmbeddedView(
      view_id,
      std::make_unique<EmbeddedViewParams>(matrix, DlSize(50, 50), mutators));
  embedder->CompositeEmbeddedView(view_id);

  {
    ::testing::InSequence sequence;

    EXPECT_CALL(*jni_mock, sealFrameTransactions());
    EXPECT_CALL(*jni_mock, onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50,
                                                  mutators));
    EXPECT_CALL(*jni_mock, swapTransaction());
    EXPECT_CALL(*jni_mock, onEndFrame2());
  }

  SurfaceFrame::FramebufferInfo framebuffer_info;
  auto surface_frame = std::make_unique<SurfaceFrame>(
      SkSurfaces::Null(100, 100), framebuffer_info,
      [](const SurfaceFrame& surface_frame, DlCanvas* canvas) { return true; },
      [](const SurfaceFrame& surface_frame) { return true; },
      /*frame_size=*/frame_size);

  fml::AutoResetWaitableEvent latch;
  fml::TaskRunner::RunNowOrPostTask(task_runners.GetRasterTaskRunner(), [&]() {
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(surface_frame));
    fml::TaskRunner::RunNowOrPostTask(task_runners.GetPlatformTaskRunner(),
                                      [&latch]() { latch.Signal(); });
  });
  latch.Wait();

  embedder->Teardown();
  embedder.reset();
}

TEST(AndroidExternalViewEmbedder2, FrameSizeChangeDoesNotDestroySurfaces) {
  auto jni_mock = std::make_shared<JNIMock>();
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  ThreadHost thread_host("io.flutter.test." + GetCurrentTestName() + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi | ThreadHost::Type::kRaster);
  TaskRunners task_runners(
      "test",
      thread_host.platform_thread->GetTaskRunner(),  // platform
      thread_host.raster_thread->GetTaskRunner(),    // raster
      thread_host.ui_thread->GetTaskRunner(),        // ui
      thread_host.io_thread->GetTaskRunner()         // io
  );
  const DlISize frame_size1(100, 100);
  const DlISize frame_size2(200, 200);
  SurfaceFrame::FramebufferInfo framebuffer_info;

  auto surface_mock = std::make_unique<SurfaceMock>();
  EXPECT_CALL(*surface_mock, AcquireFrame(frame_size1))
      .WillOnce(Return(ByMove(std::make_unique<SurfaceFrame>(
          SkSurfaces::Null(100, 100), framebuffer_info,
          [](const SurfaceFrame&, DlCanvas*) { return true; },
          [](const SurfaceFrame&) { return true; }, frame_size1))));
  EXPECT_CALL(*surface_mock, AcquireFrame(frame_size2))
      .WillOnce(Return(ByMove(std::make_unique<SurfaceFrame>(
          SkSurfaces::Null(200, 200), framebuffer_info,
          [](const SurfaceFrame&, DlCanvas*) { return true; },
          [](const SurfaceFrame&) { return true; }, frame_size2))));

  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
      fml::MakeCopyable([frame_size2,
                         surface_mock = std::move(surface_mock)]() mutable {
        auto android_surface = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
            .WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, CreateGPUSurface(_))
            .WillOnce(Return(ByMove(std::move(surface_mock))));
        EXPECT_CALL(*android_surface, OnScreenSurfaceResize(frame_size2))
            .Times(1);
        return android_surface;
      }));

  fml::RefPtr<AndroidNativeWindow> window =
      fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  EXPECT_CALL(*jni_mock, createOverlaySurface2())
      .Times(1)
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));
  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(0);

  auto embedder = std::make_unique<AndroidExternalViewEmbedder2>(
      *android_context, jni_mock, surface_factory, task_runners);

  const int64_t view_id = 42;
  MutatorsStack mutators;
  DlMatrix matrix = DlMatrix::MakeTranslation({0, 0});
  DlPaint rect_paint;
  rect_paint.setColor(DlColor::kCyan());
  rect_paint.setDrawStyle(DlDrawStyle::kFill);

  // First frame with size 100x100
  embedder->PrepareFlutterView(frame_size1, 1.0);
  embedder->PrerollCompositeEmbeddedView(
      view_id,
      std::make_unique<EmbeddedViewParams>(matrix, DlSize(50, 50), mutators));
  auto canvas1 = embedder->CompositeEmbeddedView(view_id);
  canvas1->DrawRect(DlRect::MakeXYWH(0, 0, 50, 50), rect_paint);

  EXPECT_CALL(*jni_mock, sealFrameTransactions());
  EXPECT_CALL(*jni_mock,
              onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50, mutators));
  EXPECT_CALL(*jni_mock, swapTransaction());
  EXPECT_CALL(*jni_mock, onEndFrame2());

  auto surface_frame1 = std::make_unique<SurfaceFrame>(
      SkSurfaces::Null(100, 100), framebuffer_info,
      [](const SurfaceFrame& surface_frame, DlCanvas* canvas) { return true; },
      [](const SurfaceFrame& surface_frame) { return true; },
      /*frame_size=*/frame_size1);

  PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(surface_frame1));
  });
  // Drain the work that SubmitFlutterView posted to the platform thread.
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  // Second frame with size 200x200 (simulating rotation/resize).
  // PrepareFlutterView should NOT destroy overlay surfaces.
  EXPECT_CALL(*jni_mock, MaybeResizeSurfaceView(200, 200));
  embedder->PrepareFlutterView(frame_size2, 1.0);
  embedder->PrerollCompositeEmbeddedView(
      view_id,
      std::make_unique<EmbeddedViewParams>(matrix, DlSize(100, 100), mutators));
  auto canvas2 = embedder->CompositeEmbeddedView(view_id);
  canvas2->DrawRect(DlRect::MakeXYWH(0, 0, 100, 100), rect_paint);

  EXPECT_CALL(*jni_mock, sealFrameTransactions());
  EXPECT_CALL(*jni_mock, onDisplayPlatformView2(view_id, 0, 0, 100, 100, 100,
                                                100, mutators));
  EXPECT_CALL(*jni_mock, swapTransaction());
  EXPECT_CALL(*jni_mock, onEndFrame2());

  auto surface_frame2 = std::make_unique<SurfaceFrame>(
      SkSurfaces::Null(200, 200), framebuffer_info,
      [](const SurfaceFrame& surface_frame, DlCanvas* canvas) { return true; },
      [](const SurfaceFrame& surface_frame) { return true; },
      /*frame_size=*/frame_size2);

  PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(surface_frame2));
  });
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(1);
  embedder->Teardown();
  embedder.reset();
}

// Regression test for the HCPP rotation ANR.
//
// The platform thread is unavailable while it is inside
// ViewRootImpl.performTraversals dispatching surfaceChanged, so a frame resize
// on the raster thread must not block waiting on it. Rather than reproduce both
// halves of the deadlock, this occupies the platform thread directly and
// asserts the raster thread still makes progress.
TEST(AndroidExternalViewEmbedder2, ResizeDoesNotBlockRasterOnPlatformThread) {
  auto jni_mock = std::make_shared<JNIMock>();
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  ThreadHost thread_host("io.flutter.test." + GetCurrentTestName() + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi | ThreadHost::Type::kRaster);
  TaskRunners task_runners(
      "test",
      thread_host.platform_thread->GetTaskRunner(),  // platform
      thread_host.raster_thread->GetTaskRunner(),    // raster
      thread_host.ui_thread->GetTaskRunner(),        // ui
      thread_host.io_thread->GetTaskRunner()         // io
  );
  const DlISize frame_size1(100, 100);
  const DlISize frame_size2(200, 200);
  SurfaceFrame::FramebufferInfo framebuffer_info;

  auto surface_mock = std::make_unique<SurfaceMock>();
  EXPECT_CALL(*surface_mock, AcquireFrame(frame_size1))
      .WillOnce(Return(ByMove(std::make_unique<SurfaceFrame>(
          SkSurfaces::Null(100, 100), framebuffer_info,
          [](const SurfaceFrame&, DlCanvas*) { return true; },
          [](const SurfaceFrame&) { return true; }, frame_size1))));

  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
      fml::MakeCopyable([surface_mock = std::move(surface_mock)]() mutable {
        auto android_surface = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
            .WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, CreateGPUSurface(_))
            .WillOnce(Return(ByMove(std::move(surface_mock))));
        return android_surface;
      }));

  fml::RefPtr<AndroidNativeWindow> window =
      fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  EXPECT_CALL(*jni_mock, createOverlaySurface2())
      .Times(1)
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto embedder = std::make_unique<AndroidExternalViewEmbedder2>(
      *android_context, jni_mock, surface_factory, task_runners);

  const int64_t view_id = 42;
  MutatorsStack mutators;
  DlMatrix matrix = DlMatrix::MakeTranslation({0, 0});
  DlPaint rect_paint;
  rect_paint.setColor(DlColor::kCyan());
  rect_paint.setDrawStyle(DlDrawStyle::kFill);

  // Run one frame so the overlay layer exists. Without a layer, DestroySurfaces
  // early-returns and there is nothing to deadlock on.
  embedder->PrepareFlutterView(frame_size1, 1.0);
  embedder->PrerollCompositeEmbeddedView(
      view_id,
      std::make_unique<EmbeddedViewParams>(matrix, DlSize(50, 50), mutators));
  auto canvas = embedder->CompositeEmbeddedView(view_id);
  canvas->DrawRect(DlRect::MakeXYWH(0, 0, 50, 50), rect_paint);

  EXPECT_CALL(*jni_mock, sealFrameTransactions());
  EXPECT_CALL(*jni_mock,
              onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50, mutators));
  EXPECT_CALL(*jni_mock, swapTransaction());
  EXPECT_CALL(*jni_mock, onEndFrame2());

  auto surface_frame = std::make_unique<SurfaceFrame>(
      SkSurfaces::Null(100, 100), framebuffer_info,
      [](const SurfaceFrame& surface_frame, DlCanvas* canvas) { return true; },
      [](const SurfaceFrame& surface_frame) { return true; },
      /*frame_size=*/frame_size1);

  PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(surface_frame));
  });
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  // Occupy the platform thread, standing in for a layout traversal.
  fml::AutoResetWaitableEvent platform_occupied;
  fml::AutoResetWaitableEvent release_platform;
  task_runners.GetPlatformTaskRunner()->PostTask([&]() {
    platform_occupied.Signal();
    release_platform.Wait();
  });
  platform_occupied.Wait();

  EXPECT_CALL(*jni_mock, MaybeResizeSurfaceView(200, 200));

  // The resize must complete without the platform thread running anything.
  fml::AutoResetWaitableEvent resize_done;
  task_runners.GetRasterTaskRunner()->PostTask([&]() {
    embedder->PrepareFlutterView(frame_size2, 1.0);
    resize_done.Signal();
  });
  const bool timed_out =
      resize_done.WaitWithTimeout(fml::TimeDelta::FromSeconds(10));

  // Release the platform thread before asserting so that a regression fails
  // this test instead of hanging the suite.
  release_platform.Signal();
  if (timed_out) {
    resize_done.Wait();
  }
  EXPECT_FALSE(timed_out)
      << "PrepareFlutterView blocked the raster thread on the platform thread";

  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(1);
  embedder->Teardown();
  embedder.reset();
}

TEST(AndroidExternalViewEmbedder2,
     SealsFrameTransactionsOnRasterThreadBeforePlatformTaskRuns) {
  auto jni_mock = std::make_shared<JNIMock>();
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  ThreadHost thread_host("io.flutter.test." + GetCurrentTestName() + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi | ThreadHost::Type::kRaster);
  TaskRunners task_runners(
      "test",
      thread_host.platform_thread->GetTaskRunner(),  // platform
      thread_host.raster_thread->GetTaskRunner(),    // raster
      thread_host.ui_thread->GetTaskRunner(),        // ui
      thread_host.io_thread->GetTaskRunner()         // io
  );
  const DlISize frame_size(100, 100);
  SurfaceFrame::FramebufferInfo framebuffer_info;

  std::vector<std::string> events;
  auto surface_mock = std::make_unique<SurfaceMock>();
  EXPECT_CALL(*surface_mock, AcquireFrame(frame_size))
      .WillOnce(Return(ByMove(std::make_unique<SurfaceFrame>(
          SkSurfaces::Null(100, 100), framebuffer_info,
          [&](const SurfaceFrame&, DlCanvas*) {
            events.push_back("submit_overlay_1");
            return true;
          },
          [](const SurfaceFrame&) { return true; }, frame_size))));

  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
      fml::MakeCopyable([surface_mock = std::move(surface_mock)]() mutable {
        auto android_surface = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
            .WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, CreateGPUSurface(_))
            .WillOnce(Return(ByMove(std::move(surface_mock))));
        return android_surface;
      }));

  fml::RefPtr<AndroidNativeWindow> window =
      fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  EXPECT_CALL(*jni_mock, createOverlaySurface2())
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto embedder = std::make_unique<AndroidExternalViewEmbedder2>(
      *android_context, jni_mock, surface_factory, task_runners);

  const int64_t view_id = 42;
  MutatorsStack mutators;
  DlMatrix matrix = DlMatrix::MakeTranslation({0, 0});
  DlPaint rect_paint;
  rect_paint.setColor(DlColor::kCyan());
  rect_paint.setDrawStyle(DlDrawStyle::kFill);

  // Create the overlay surface on a warm-up frame before occupying the platform
  // thread, since first-time overlay creation blocks on the platform thread.
  embedder->PrepareFlutterView(frame_size, 1.0);
  embedder->PrerollCompositeEmbeddedView(
      view_id,
      std::make_unique<EmbeddedViewParams>(matrix, DlSize(50, 50), mutators));
  embedder->CompositeEmbeddedView(view_id);
  EXPECT_CALL(*jni_mock, sealFrameTransactions());
  EXPECT_CALL(*jni_mock,
              onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50, mutators));
  EXPECT_CALL(*jni_mock, swapTransaction());
  EXPECT_CALL(*jni_mock, onEndFrame2());
  PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
    auto warmup_frame = std::make_unique<SurfaceFrame>(
        SkSurfaces::Null(100, 100), framebuffer_info,
        [](const SurfaceFrame&, DlCanvas*) { return true; },
        [](const SurfaceFrame&) { return true; }, frame_size);
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(warmup_frame));
  });
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  // Hold the platform thread so two raster frames complete before either
  // posted platform task can run.
  fml::AutoResetWaitableEvent platform_occupied;
  fml::AutoResetWaitableEvent release_platform;
  task_runners.GetPlatformTaskRunner()->PostTask([&]() {
    platform_occupied.Signal();
    release_platform.Wait();
  });
  platform_occupied.Wait();

  EXPECT_CALL(*jni_mock, sealFrameTransactions())
      .Times(2)
      .WillRepeatedly([&]() { events.push_back("seal"); });
  EXPECT_CALL(*jni_mock,
              onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50, mutators))
      .WillOnce([&](int32_t, int32_t, int32_t, int32_t, int32_t, int32_t,
                    int32_t,
                    const MutatorsStack&) { events.push_back("display_1"); });
  EXPECT_CALL(*jni_mock, hidePlatformView2(view_id)).WillOnce([&](int32_t) {
    events.push_back("hide_2");
  });
  EXPECT_CALL(*jni_mock, swapTransaction()).Times(2).WillRepeatedly([&]() {
    events.push_back("swap");
  });
  EXPECT_CALL(*jni_mock, onEndFrame2()).Times(2).WillRepeatedly([&]() {
    events.push_back("end");
  });

  PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
    // Frame 1: platform view + overlay layer.
    embedder->PrepareFlutterView(frame_size, 1.0);
    embedder->PrerollCompositeEmbeddedView(
        view_id,
        std::make_unique<EmbeddedViewParams>(matrix, DlSize(50, 50), mutators));
    auto canvas1 = embedder->CompositeEmbeddedView(view_id);
    canvas1->DrawRect(DlRect::MakeXYWH(0, 0, 50, 50), rect_paint);
    auto frame1 = std::make_unique<SurfaceFrame>(
        SkSurfaces::Null(100, 100), framebuffer_info,
        [&](const SurfaceFrame&, DlCanvas*) {
          events.push_back("submit_main_1");
          return true;
        },
        [](const SurfaceFrame&) { return true; }, frame_size);
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(frame1));

    // Frame 2: no platform views.
    embedder->PrepareFlutterView(frame_size, 1.0);
    auto frame2 = std::make_unique<SurfaceFrame>(
        SkSurfaces::Null(100, 100), framebuffer_info,
        [&](const SurfaceFrame&, DlCanvas*) {
          events.push_back("submit_main_2");
          return true;
        },
        [](const SurfaceFrame&) { return true; }, frame_size);
    embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                std::move(frame2));
  });

  release_platform.Signal();
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});

  EXPECT_EQ(events, (std::vector<std::string>{
                        "submit_overlay_1",
                        "submit_main_1",
                        "seal",
                        "submit_main_2",
                        "seal",
                        "display_1",
                        "swap",
                        "end",
                        "hide_2",
                        "swap",
                        "end",
                    }));

  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(1);
  embedder->Teardown();
  embedder.reset();
}

namespace {

// Draws a frame, and destroys the embedder before the platform thread runs the
// task that |SubmitFlutterView| posted for that frame.
//
// This is what happens when an activity is finished: the platform thread goes
// from surfaceDestroyed to destroying the shell without returning to its
// message loop, so it only gets to the task afterwards.
//
// The memory of the destroyed embedder is overwritten rather than freed, so
// that a task that still uses the embedder fails every time, and not only when
// the allocator has already reused the memory.
void DestroyEmbedderBeforePlatformTaskOfLastFrame(
    bool last_frame_has_platform_view,
    bool last_frame_has_overlay_content = false) {
  auto jni_mock = std::make_shared<JNIMock>();
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  ThreadHost thread_host("io.flutter.test." + GetCurrentTestName() + ".",
                         ThreadHost::Type::kPlatform | ThreadHost::Type::kIo |
                             ThreadHost::Type::kUi | ThreadHost::Type::kRaster);
  TaskRunners task_runners(
      "test",
      thread_host.platform_thread->GetTaskRunner(),  // platform
      thread_host.raster_thread->GetTaskRunner(),    // raster
      thread_host.ui_thread->GetTaskRunner(),        // ui
      thread_host.io_thread->GetTaskRunner()         // io
  );
  const DlISize frame_size(100, 100);
  auto make_frame = [frame_size]() {
    return std::make_unique<SurfaceFrame>(
        SkSurfaces::Null(frame_size.width, frame_size.height),
        SurfaceFrame::FramebufferInfo{},
        [](const SurfaceFrame&, DlCanvas*) { return true; },
        [](const SurfaceFrame&) { return true; }, frame_size);
  };
  auto surface_factory =
      std::make_shared<TestAndroidSurfaceFactory>([frame_size, make_frame]() {
        auto surface = std::make_unique<SurfaceMock>();
        EXPECT_CALL(*surface, AcquireFrame(frame_size))
            .WillRepeatedly(make_frame);
        auto android_surface = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
            .WillRepeatedly(Return(true));
        EXPECT_CALL(*android_surface, CreateGPUSurface(_))
            .WillOnce(Return(ByMove(std::move(surface))));
        return android_surface;
      });

  alignas(AndroidExternalViewEmbedder2)
      std::byte embedder_memory[sizeof(AndroidExternalViewEmbedder2)];
  auto* embedder = new (embedder_memory) AndroidExternalViewEmbedder2(
      *android_context, jni_mock, surface_factory, task_runners);

  const int64_t view_id = 42;
  const MutatorsStack mutators;
  // Draws a frame on the raster thread. If `has_overlay_content` is set, the
  // frame has content above the platform view, which goes to the overlay layer.
  auto draw_frame = [&](bool has_platform_view, bool has_overlay_content) {
    PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
      embedder->PrepareFlutterView(frame_size, 1.0);
      if (has_platform_view) {
        embedder->PrerollCompositeEmbeddedView(
            view_id, std::make_unique<EmbeddedViewParams>(
                         DlMatrix(), DlSize(50, 50), mutators));
      }
      if (has_overlay_content) {
        embedder->CompositeEmbeddedView(view_id)->DrawRect(
            DlRect::MakeXYWH(0, 0, 50, 50), DlPaint());
      }
      embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  make_frame());
    });
  };

  // The first frame with a platform view waits for the platform thread to
  // create the overlay layer, so draw it while the platform thread is free.
  // It shows the overlay layer unless the last frame will try to transition
  // from hidden to shown after teardown.
  const bool first_frame_has_overlay_content = !last_frame_has_overlay_content;
  EXPECT_CALL(*jni_mock, MaybeResizeSurfaceView(100, 100));
  EXPECT_CALL(*jni_mock, createOverlaySurface2())
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, fml::MakeRefCounted<AndroidNativeWindow>(nullptr)))));
  EXPECT_CALL(*jni_mock, sealFrameTransactions());
  if (first_frame_has_overlay_content) {
    EXPECT_CALL(*jni_mock, showOverlaySurface2());
  }
  EXPECT_CALL(*jni_mock,
              onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50, 50, mutators));
  EXPECT_CALL(*jni_mock, swapTransaction());
  EXPECT_CALL(*jni_mock, onEndFrame2());
  draw_frame(/*has_platform_view=*/true, first_frame_has_overlay_content);
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});
  ::testing::Mock::VerifyAndClearExpectations(jni_mock.get());

  // Occupy the platform thread, and have it destroy the embedder like the
  // shell does once the last frame is drawn.
  fml::AutoResetWaitableEvent platform_occupied;
  fml::AutoResetWaitableEvent last_frame_drawn;
  task_runners.GetPlatformTaskRunner()->PostTask([&]() {
    platform_occupied.Signal();
    last_frame_drawn.Wait();
    // Shell::OnPlatformViewDestroyed tears down the embedder on the platform
    // thread, once the rasterizer has stopped drawing.
    embedder->Teardown();
    // Shell::~Shell destroys the rasterizer, which owns the embedder, on the
    // raster thread while the platform thread waits.
    PostTaskSync(task_runners.GetRasterTaskRunner(), [&]() {
      embedder->~AndroidExternalViewEmbedder2();
      std::memset(embedder_memory, 0xFF, sizeof(embedder_memory));
    });
  });
  platform_occupied.Wait();

  {
    ::testing::InSequence sequence;

    EXPECT_CALL(*jni_mock, sealFrameTransactions());
    // The embedder is torn down and destroyed.
    EXPECT_CALL(*jni_mock, destroyOverlaySurface2());
    // The platform task of the last frame runs. It must neither show nor hide
    // the overlay layer, since tearing down the embedder already destroyed it.
    EXPECT_CALL(*jni_mock, showOverlaySurface2()).Times(0);
    EXPECT_CALL(*jni_mock, hideOverlaySurface2()).Times(0);
    if (last_frame_has_platform_view) {
      EXPECT_CALL(*jni_mock, onDisplayPlatformView2(view_id, 0, 0, 50, 50, 50,
                                                    50, mutators));
    } else {
      EXPECT_CALL(*jni_mock, hidePlatformView2(view_id));
    }
    EXPECT_CALL(*jni_mock, swapTransaction());
    EXPECT_CALL(*jni_mock, onEndFrame2());
  }

  // This would block if drawing the frame had to wait for the platform thread.
  draw_frame(last_frame_has_platform_view, last_frame_has_overlay_content);
  last_frame_drawn.Signal();
  PostTaskSync(task_runners.GetPlatformTaskRunner(), []() {});
}

}  // namespace

// Regression test for a crash when an activity with a platform view is
// finished: the platform task of the last frame used the embedder after it had
// been destroyed.
TEST(AndroidExternalViewEmbedder2,
     PlatformTaskOfFrameWithPlatformViewsOutlivesEmbedder) {
  DestroyEmbedderBeforePlatformTaskOfLastFrame(
      /*last_frame_has_platform_view=*/true);
}

TEST(AndroidExternalViewEmbedder2,
     PlatformTaskOfFrameWithOverlayContentOutlivesEmbedder) {
  DestroyEmbedderBeforePlatformTaskOfLastFrame(
      /*last_frame_has_platform_view=*/true,
      /*last_frame_has_overlay_content=*/true);
}

TEST(AndroidExternalViewEmbedder2,
     PlatformTaskOfFrameWithoutPlatformViewsOutlivesEmbedder) {
  DestroyEmbedderBeforePlatformTaskOfLastFrame(
      /*last_frame_has_platform_view=*/false);
}

}  // namespace testing
}  // namespace flutter
