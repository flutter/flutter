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

#include "flutter/shell/platform/android/external_view_embedder/frame_packet_view_embedder.h"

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
#include "third_party/skia/include/core/SkColor.h"
#include "third_party/skia/include/core/SkImageInfo.h"
#include "third_party/skia/include/core/SkPixmap.h"
#include "third_party/skia/include/core/SkSurface.h"
#include "third_party/skia/include/gpu/ganesh/GrDirectContext.h"

namespace flutter {
namespace testing {

using ::testing::_;
using ::testing::ByMove;
using ::testing::InSequence;
using ::testing::Return;

namespace {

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
  std::unique_ptr<AndroidFramePacketViewEmbedder> embedder;

  using LayerFrameFactory =
      std::function<std::unique_ptr<SurfaceFrame>(const DlISize&)>;

  explicit HybridFramePacketHarness(
      const std::string& label,
      LayerFrameFactory layer_frame_factory = nullptr)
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

    surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
        [layer_frame_factory = std::move(layer_frame_factory)]() {
          auto android_surface = std::make_unique<AndroidSurfaceMock>();
          EXPECT_CALL(*android_surface, IsValid()).WillRepeatedly(Return(true));
          EXPECT_CALL(*android_surface, SetNativeWindow(_, _))
              .WillRepeatedly(Return(true));
          EXPECT_CALL(*android_surface, CreateGPUSurface(_))
              .WillRepeatedly([layer_frame_factory](GrDirectContext*) {
                auto layer_surface = std::make_unique<SurfaceMock>();
                EXPECT_CALL(*layer_surface, IsValid())
                    .WillRepeatedly(Return(true));
                EXPECT_CALL(*layer_surface, AcquireFrame(_))
                    .WillRepeatedly([layer_frame_factory](const DlISize& size) {
                      if (layer_frame_factory) {
                        return layer_frame_factory(size);
                      }
                      return MakeNullSurfaceFrame(size);
                    });
                return layer_surface;
              });
          return android_surface;
        });

    embedder = std::make_unique<AndroidFramePacketViewEmbedder>(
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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
}

void RasterizeFrameWithoutPlatformViews(HybridFramePacketHarness& h,
                                        const DlISize& size) {
  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
}

}  // namespace

TEST(AndroidFramePacketViewEmbedder, CompositeEmbeddedView) {
  auto android_context = AndroidContext(AndroidRenderingAPI::kSoftware);
  auto embedder = std::make_unique<AndroidFramePacketViewEmbedder>(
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

TEST(AndroidFramePacketViewEmbedder, CancelFrame) {
  auto android_context = AndroidContext(AndroidRenderingAPI::kSoftware);
  auto embedder = std::make_unique<AndroidFramePacketViewEmbedder>(
      android_context, nullptr, nullptr, GetTaskRunnersForFixture());

  embedder->PrerollCompositeEmbeddedView(
      0, std::make_unique<EmbeddedViewParams>());
  embedder->CancelFrame();

  ASSERT_EQ(embedder->CompositeEmbeddedView(0), nullptr);
}

TEST(AndroidFramePacketViewEmbedder, NonHcSteadyStateSubmitsRootDirectly) {
  HybridFramePacketHarness h("NonHcSteadyState");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);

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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
}

TEST(AndroidFramePacketViewEmbedder,
     HcEntryAndSteadyStatePublishesFramePacketWithOverlay) {
  HybridFramePacketHarness h("HcEntryWithOverlay");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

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
    h.embedder->BeginFrame(nullptr, nullptr);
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
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_TRUE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidFramePacketViewEmbedder,
     HcSynchronizeDisabledSubmitsRootAndSkipsBackgroundLayer) {
  HybridFramePacketHarness h("HcSyncDisabled");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);
  h.hc_state->synchronize_to_native_view_hierarchy.store(
      false, std::memory_order_release);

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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), mutators));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
}

TEST(AndroidFramePacketViewEmbedder,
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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
}

TEST(AndroidFramePacketViewEmbedder,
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
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });

  h.hc_state->hc_epoch.fetch_add(1, std::memory_order_acq_rel);
  resume_platform.Signal();
  h.DrainPlatform();
}

TEST(AndroidFramePacketViewEmbedder,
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
    h.embedder->BeginFrame(nullptr, nullptr);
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
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_TRUE(root_submitted);
  EXPECT_FALSE(h.hc_state->hc_session_active.load(std::memory_order_acquire));
  EXPECT_EQ(h.schedule_frame_count.load(), 1);
}

TEST(AndroidFramePacketViewEmbedder, AbortFrameSchedulesRetryUpToLimit) {
  HybridFramePacketHarness h("AbortRetryLimit");
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 401;
  // Matches kMaxConsecutiveAbortRetries in frame_packet_view_embedder.cc.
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
      h.embedder->BeginFrame(nullptr, nullptr);
      h.embedder->PrepareFlutterView(frame_size, kTestDpr);
      h.embedder->PrerollCompositeEmbeddedView(
          kTestPlatformViewId,
          std::make_unique<EmbeddedViewParams>(
              DlMatrix::MakeTranslation({0, 0}),
              DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
      auto frame = h.deferred_root->AcquireFrame(frame_size);
      h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                    std::move(frame));
      h.embedder->EndFrame(false, nullptr);
    });
  }
  h.DrainPlatform();
  EXPECT_EQ(h.schedule_frame_count.load(), kExpectedMaxRetries);
}

TEST(AndroidFramePacketViewEmbedder,
     ResizeAndTeardownRetireLayersAndKeepSession) {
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
      h.embedder->BeginFrame(nullptr, nullptr);
      h.embedder->PrepareFlutterView(size, kTestDpr);
      h.embedder->PrerollCompositeEmbeddedView(
          kTestPlatformViewId,
          std::make_unique<EmbeddedViewParams>(
              DlMatrix::MakeTranslation({0, 0}),
              DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
      auto frame = h.deferred_root->AcquireFrame(size);
      h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                    std::move(frame));
      h.embedder->EndFrame(false, nullptr);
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

TEST(AndroidFramePacketViewEmbedder, TeardownKeepsSessionForNextRootSurface) {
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
}

TEST(AndroidFramePacketViewEmbedder,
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

TEST(AndroidFramePacketViewEmbedder,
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

TEST(AndroidFramePacketViewEmbedder,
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

TEST(AndroidFramePacketViewEmbedder,
     PartialAbortDrainsUnacquiredOverlayBuffer) {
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
    h.embedder->BeginFrame(nullptr, nullptr);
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
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  EXPECT_EQ(h.schedule_frame_count.load(), 1);
}

TEST(AndroidFramePacketViewEmbedder,
     OverlayRendersInFullScreenCoordinatesClippedToBounds) {
  std::vector<sk_sp<SkSurface>> rendered_layers;
  HybridFramePacketHarness h(
      "OverlayFullScreenCoords",
      [&rendered_layers](const DlISize& size) -> std::unique_ptr<SurfaceFrame> {
        sk_sp<SkSurface> raster = SkSurfaces::Raster(
            SkImageInfo::MakeN32Premul(size.width, size.height));
        rendered_layers.push_back(raster);
        SurfaceFrame::FramebufferInfo framebuffer_info;
        return std::make_unique<SurfaceFrame>(
            raster, framebuffer_info,
            [](const SurfaceFrame&, DlCanvas*) { return true; },
            [](const SurfaceFrame&) { return true; }, size);
      });
  const DlISize frame_size(kTestFrameWidth, kTestFrameHeight);
  h.hc_state->hc_views_alive.store(true, std::memory_order_release);

  constexpr int32_t kBgReaderId = 701;
  constexpr int32_t kOverlayReaderId = 702;
  constexpr int64_t kBgImageId = 7001;
  constexpr int64_t kOverlayImageId = 7002;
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
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kBgReaderId))
      .WillOnce(Return(kBgImageId));
  EXPECT_CALL(*h.jni_mock, AcquireHybridImage(kOverlayReaderId))
      .WillOnce(Return(kOverlayImageId));
  EXPECT_CALL(*h.jni_mock, FlutterViewBeginHybridFrame(kBgImageId)).Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewOnDisplayHybridPlatformView(_, _, _, _, _, _, _, _))
      .Times(1);
  EXPECT_CALL(*h.jni_mock,
              FlutterViewDisplayHybridOverlaySurface(
                  0, static_cast<int32_t>(kTestOverlayOrigin),
                  static_cast<int32_t>(kTestOverlayOrigin),
                  static_cast<int32_t>(kTestOverlaySize),
                  static_cast<int32_t>(kTestOverlaySize), kOverlayImageId))
      .Times(1);
  EXPECT_CALL(*h.jni_mock, FlutterViewEndHybridFrame(false, false)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kBgReaderId)).Times(1);
  EXPECT_CALL(*h.jni_mock, RetireHybridSurface(kOverlayReaderId)).Times(1);

  PostTaskSync(h.task_runners.GetRasterTaskRunner(), [&]() {
    h.embedder->BeginFrame(nullptr, nullptr);
    h.embedder->PrepareFlutterView(frame_size, kTestDpr);
    h.embedder->PrerollCompositeEmbeddedView(
        kTestPlatformViewId,
        std::make_unique<EmbeddedViewParams>(
            DlMatrix::MakeTranslation({0, 0}),
            DlSize(kTestViewSize, kTestViewSize), MutatorsStack()));
    DlCanvas* slice_canvas =
        h.embedder->CompositeEmbeddedView(kTestPlatformViewId);
    // Red rect intersects the [0, 0, 50, 50] platform view -> overlay.
    slice_canvas->DrawRect(
        DlRect::MakeXYWH(kTestOverlayOrigin, kTestOverlayOrigin,
                         kTestOverlaySize, kTestOverlaySize),
        DlPaint(DlColor::kRed()));
    // Green rect does not intersect the platform view -> stays on background.
    slice_canvas->DrawRect(DlRect::MakeXYWH(70.0f, 70.0f, 20.0f, 20.0f),
                           DlPaint(DlColor::kGreen()));
    auto frame = h.deferred_root->AcquireFrame(frame_size);
    h.embedder->SubmitFlutterView(kImplicitViewId, nullptr, nullptr,
                                  std::move(frame));
    h.embedder->EndFrame(false, nullptr);
  });
  h.DrainPlatform();

  ASSERT_EQ(rendered_layers.size(), 2u);
  SkPixmap bg_pixmap;
  ASSERT_TRUE(rendered_layers[0]->peekPixels(&bg_pixmap));
  EXPECT_EQ(bg_pixmap.getColor(15, 15), SK_ColorTRANSPARENT);
  EXPECT_EQ(bg_pixmap.getColor(75, 75), SK_ColorGREEN);

  SkPixmap overlay_pixmap;
  ASSERT_TRUE(rendered_layers[1]->peekPixels(&overlay_pixmap));
  // Untranslated full-screen coordinates: (0, 0) stays transparent while
  // (15, 15) holds the red overlay rect, and (75, 75) outside overlay_bounds
  // is clipped out.
  EXPECT_EQ(overlay_pixmap.getColor(0, 0), SK_ColorTRANSPARENT);
  EXPECT_EQ(overlay_pixmap.getColor(15, 15), SK_ColorRED);
  EXPECT_EQ(overlay_pixmap.getColor(75, 75), SK_ColorTRANSPARENT);
}

}  // namespace testing
}  // namespace flutter
