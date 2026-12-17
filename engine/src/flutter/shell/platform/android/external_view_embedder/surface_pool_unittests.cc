// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>
#include <vector>
#include "flutter/shell/platform/android/external_view_embedder/surface_pool.h"

#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/surface/android_surface_mock.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "third_party/skia/include/gpu/ganesh/GrDirectContext.h"

namespace flutter {
namespace testing {

using ::testing::_;
using ::testing::ByMove;
using ::testing::InSequence;
using ::testing::Return;

namespace {

class TestSurfaceMock : public Surface {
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

// Mirrors AndroidSurfaceDynamicImpeller's lazy swapchain initialization:
// SetNativeWindow stashes the window, SetupImpellerSurface creates the inner
// surface, and CreateGPUSurface initializes the swapchain. Calling
// OnScreenSurfaceResize before both SetupImpellerSurface and CreateGPUSurface
// returns false (a no-op), reproducing the default kImpellerAutoselect path.
class DynamicStyleAndroidSurface : public AndroidSurface {
 public:
  struct State {
    bool set_native_window_called = false;
    bool setup_impeller_surface_called = false;
    bool create_gpu_surface_called = false;
    int early_resize_attempts = 0;
    std::vector<DlISize> resized_sizes;
  };

  explicit DynamicStyleAndroidSurface(std::shared_ptr<State> state)
      : state_(std::move(state)) {}

  bool IsValid() const override { return true; }

  void TeardownOnScreenContext() override {}

  bool SetNativeWindow(
      fml::RefPtr<AndroidNativeWindow> window,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) override {
    state_->set_native_window_called = true;
    return true;
  }

  void SetupImpellerSurface() override {
    state_->setup_impeller_surface_called = true;
  }

  std::unique_ptr<Surface> CreateGPUSurface(
      GrDirectContext* gr_context) override {
    if (!state_->set_native_window_called ||
        !state_->setup_impeller_surface_called) {
      return nullptr;
    }
    state_->create_gpu_surface_called = true;
    return std::make_unique<TestSurfaceMock>();
  }

  bool OnScreenSurfaceResize(const DlISize& size) override {
    if (!state_->setup_impeller_surface_called ||
        !state_->create_gpu_surface_called) {
      state_->early_resize_attempts++;
      return false;
    }
    state_->resized_sizes.push_back(size);
    return true;
  }

  bool ResourceContextMakeCurrent() override { return true; }

  bool ResourceContextClearCurrent() override { return true; }

 private:
  std::shared_ptr<State> state_;
};

}  // namespace

class TestAndroidSurfaceFactory : public AndroidSurfaceFactory {
 public:
  using TestSurfaceProducer =
      std::function<std::unique_ptr<AndroidSurface>(void)>;
  explicit TestAndroidSurfaceFactory(TestSurfaceProducer&& surface_producer)
      : surface_producer_(std::move(surface_producer)) {}

  std::unique_ptr<AndroidSurface> CreateSurface() override {
    return surface_producer_();
  }

 private:
  TestSurfaceProducer surface_producer_;
};

TEST(SurfacePool, GetLayerAllocateAndRecycle) {
  auto pool = std::make_unique<SurfacePool>();
  auto gr_context_1 = GrDirectContext::MakeMock(nullptr);
  auto gr_context_2 = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  auto jni_mock = std::make_shared<JNIMock>();
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);
  EXPECT_CALL(*jni_mock, createOverlaySurface2(0, 0))
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
      [gr_context_1, gr_context_2, window]() {
        auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context_1.get()))
            .WillOnce(Return(ByMove(std::make_unique<TestSurfaceMock>())));
        EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context_2.get()))
            .WillOnce(Return(ByMove(std::make_unique<TestSurfaceMock>())));
        EXPECT_CALL(*android_surface_mock, SetNativeWindow(window, _))
            .WillOnce(Return(true));
        EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
        return android_surface_mock;
      });
  auto layer_1 = pool->GetLayer(gr_context_1.get(), *android_context, jni_mock,
                                surface_factory);
  ASSERT_TRUE(pool->HasLayers());
  ASSERT_EQ(0UL, pool->GetUnusedLayers().size());

  pool->RecycleLayers();
  ASSERT_EQ(1UL, pool->GetUnusedLayers().size());
  ASSERT_EQ(layer_1, pool->GetUnusedLayers()[0]);

  auto layer_2 = pool->GetLayer(gr_context_2.get(), *android_context, jni_mock,
                                surface_factory);
  ASSERT_EQ(layer_1, layer_2);
  ASSERT_EQ(reinterpret_cast<intptr_t>(gr_context_2.get()),
            layer_2->gr_context_key);
}

TEST(SurfacePool, DestroyLayers) {
  auto pool = std::make_unique<SurfacePool>();
  auto jni_mock = std::make_shared<JNIMock>();
  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(0);
  pool->DestroyLayers(jni_mock);

  auto gr_context = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);
  EXPECT_CALL(*jni_mock, createOverlaySurface2(0, 0))
      .Times(1)
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto surface_factory =
      std::make_shared<TestAndroidSurfaceFactory>([gr_context, window]() {
        auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context.get()))
            .WillOnce(Return(ByMove(std::make_unique<TestSurfaceMock>())));
        EXPECT_CALL(*android_surface_mock, SetNativeWindow(window, _))
            .WillOnce(Return(true));
        EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
        return android_surface_mock;
      });
  auto layer = pool->GetLayer(gr_context.get(), *android_context, jni_mock,
                              surface_factory);
  ASSERT_NE(nullptr, layer);

  EXPECT_CALL(*jni_mock, destroyOverlaySurface2());
  ASSERT_TRUE(pool->HasLayers());
  pool->DestroyLayers(jni_mock);
  ASSERT_FALSE(pool->HasLayers());
  ASSERT_TRUE(pool->GetUnusedLayers().empty());
}

TEST(SurfacePool, ResizesInPlaceWhenFrameSizeChanges) {
  auto pool = std::make_unique<SurfacePool>();
  auto jni_mock = std::make_shared<JNIMock>();
  auto gr_context = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);

  auto surface_factory =
      std::make_shared<TestAndroidSurfaceFactory>([gr_context, window]() {
        auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
        EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
        {
          InSequence sequence;
          EXPECT_CALL(*android_surface_mock, SetNativeWindow(window, _))
              .WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context.get()))
              .WillOnce(Return(ByMove(std::make_unique<TestSurfaceMock>())));
          EXPECT_CALL(*android_surface_mock,
                      OnScreenSurfaceResize(DlISize(10, 10)))
              .WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock,
                      OnScreenSurfaceResize(DlISize(20, 20)))
              .WillOnce(Return(true));
        }
        return android_surface_mock;
      });
  pool->SetFrameSize(DlISize(10, 10));
  EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(0);
  EXPECT_CALL(*jni_mock, createOverlaySurface2(10, 10))
      .Times(1)
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto layer_1 = pool->GetLayer(gr_context.get(), *android_context, jni_mock,
                                surface_factory);
  pool->RecycleLayers();
  pool->SetFrameSize(DlISize(20, 20));
  auto layer_2 = pool->GetLayer(gr_context.get(), *android_context, jni_mock,
                                surface_factory);
  ASSERT_EQ(layer_1, layer_2);
}

TEST(SurfacePool,
     GetLayerPassesFrameSizeAndResizesAfterDynamicImpellerSetupNew) {
  auto pool = std::make_unique<SurfacePool>();
  auto jni_mock = std::make_shared<JNIMock>();
  auto gr_context = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  auto window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);
  auto state = std::make_shared<DynamicStyleAndroidSurface::State>();

  auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([state]() {
    return std::make_unique<DynamicStyleAndroidSurface>(state);
  });

  pool->SetFrameSize(DlISize(1080, 2400));
  EXPECT_CALL(*jni_mock, createOverlaySurface2(1080, 2400))
      .Times(1)
      .WillOnce(Return(
          ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
              0, window))));

  auto layer = pool->GetLayer(gr_context.get(), *android_context, jni_mock,
                              surface_factory);
  ASSERT_NE(nullptr, layer);
  ASSERT_NE(nullptr, layer->surface);
  EXPECT_TRUE(pool->HasLayers());
  EXPECT_TRUE(state->set_native_window_called);
  EXPECT_TRUE(state->setup_impeller_surface_called);
  EXPECT_TRUE(state->create_gpu_surface_called);
  EXPECT_EQ(0, state->early_resize_attempts);
  ASSERT_EQ(1UL, state->resized_sizes.size());
  EXPECT_EQ(DlISize(1080, 2400), state->resized_sizes[0]);
}

TEST(SurfacePool, GetLayerFailurePathsDoNotCacheAndRecoverNew) {
  auto pool = std::make_unique<SurfacePool>();
  auto jni_mock = std::make_shared<JNIMock>();
  auto gr_context = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  pool->SetFrameSize(DlISize(100, 200));

  auto invalid_window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  auto valid_window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);

  // 1. Null metadata returned by JNI (e.g. detached weak FlutterJNI ref).
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      EXPECT_CALL(*android_surface_mock, SetNativeWindow(_, _)).Times(0);
      EXPECT_CALL(*android_surface_mock, CreateGPUSurface(_)).Times(0);
      EXPECT_CALL(*android_surface_mock, OnScreenSurfaceResize(_)).Times(0);
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(ByMove(
            std::unique_ptr<PlatformViewAndroidJNI::OverlayMetadata>())));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
  }

  // 2. Metadata with null window pointer.
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      EXPECT_CALL(*android_surface_mock, SetNativeWindow(_, _)).Times(0);
      EXPECT_CALL(*android_surface_mock, CreateGPUSurface(_)).Times(0);
      EXPECT_CALL(*android_surface_mock, OnScreenSurfaceResize(_)).Times(0);
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, nullptr))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
  }

  // 3. Invalid native window (e.g. ANativeWindow_fromSurface returned nullptr
  //    after concurrent Surface.release()).
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      EXPECT_CALL(*android_surface_mock, SetNativeWindow(_, _)).Times(0);
      EXPECT_CALL(*android_surface_mock, CreateGPUSurface(_)).Times(0);
      EXPECT_CALL(*android_surface_mock, OnScreenSurfaceResize(_)).Times(0);
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, invalid_window))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
  }

  // 4. SetNativeWindow returns false (must not call CreateGPUSurface or
  //    OnScreenSurfaceResize).
  {
    auto surface_factory =
        std::make_shared<TestAndroidSurfaceFactory>([valid_window]() {
          auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
          EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, SetNativeWindow(valid_window, _))
              .WillOnce(Return(false));
          EXPECT_CALL(*android_surface_mock, CreateGPUSurface(_)).Times(0);
          EXPECT_CALL(*android_surface_mock, OnScreenSurfaceResize(_)).Times(0);
          return android_surface_mock;
        });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, valid_window))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
  }

  // 5. CreateGPUSurface returns nullptr (must not resize or cache).
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
        [gr_context, valid_window]() {
          auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
          EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, SetNativeWindow(valid_window, _))
              .WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context.get()))
              .WillOnce(Return(ByMove(std::unique_ptr<Surface>())));
          EXPECT_CALL(*android_surface_mock, OnScreenSurfaceResize(_)).Times(0);
          return android_surface_mock;
        });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, valid_window))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
  }

  // 6. A subsequent frame recovers cleanly and caches the valid layer.
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
        [gr_context, valid_window]() {
          auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
          EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, SetNativeWindow(valid_window, _))
              .WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context.get()))
              .WillOnce(Return(ByMove(std::make_unique<TestSurfaceMock>())));
          EXPECT_CALL(*android_surface_mock,
                      OnScreenSurfaceResize(DlISize(100, 200)))
              .WillOnce(Return(true));
          return android_surface_mock;
        });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, valid_window))));
    auto layer = pool->GetLayer(gr_context.get(), *android_context, jni_mock,
                                surface_factory);
    ASSERT_NE(nullptr, layer);
    ASSERT_NE(nullptr, layer->surface);
    EXPECT_TRUE(pool->HasLayers());
  }
}

TEST(SurfacePool, DestroyLayersDestroysJavaOverlayAfterNativeSetupFailureNew) {
  auto pool = std::make_unique<SurfacePool>();
  auto jni_mock = std::make_shared<JNIMock>();
  auto gr_context = GrDirectContext::MakeMock(nullptr);
  auto android_context =
      std::make_shared<AndroidContext>(AndroidRenderingAPI::kSoftware);
  pool->SetFrameSize(DlISize(100, 200));

  auto invalid_window = fml::MakeRefCounted<AndroidNativeWindow>(nullptr);
  auto valid_window = fml::MakeRefCounted<AndroidNativeWindow>(
      nullptr, /*is_fake_window=*/true);

  // Null metadata and null window do not allocate a Java overlay, so
  // DestroyLayers() must not call destroyOverlaySurface2().
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(ByMove(
            std::unique_ptr<PlatformViewAndroidJNI::OverlayMetadata>())));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
    EXPECT_FALSE(pool->HasJavaOverlay());
    EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(0);
    pool->DestroyLayers(jni_mock);
  }
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, nullptr))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
    EXPECT_FALSE(pool->HasJavaOverlay());
    EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(0);
    pool->DestroyLayers(jni_mock);
  }

  // Invalid native window after Java returned a FlutterOverlaySurface:
  // HasLayers() stays false, HasJavaOverlay() is true, and DestroyLayers()
  // destroys the Java overlay once and resets HasJavaOverlay().
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>([]() {
      auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
      EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
      return android_surface_mock;
    });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, invalid_window))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
    EXPECT_TRUE(pool->HasJavaOverlay());
    EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(1);
    pool->DestroyLayers(jni_mock);
    EXPECT_FALSE(pool->HasJavaOverlay());
  }

  // CreateGPUSurface returning nullptr after createOverlaySurface2 succeeded:
  // DestroyLayers() must still call destroyOverlaySurface2().
  {
    auto surface_factory = std::make_shared<TestAndroidSurfaceFactory>(
        [gr_context, valid_window]() {
          auto android_surface_mock = std::make_unique<AndroidSurfaceMock>();
          EXPECT_CALL(*android_surface_mock, IsValid()).WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, SetNativeWindow(valid_window, _))
              .WillOnce(Return(true));
          EXPECT_CALL(*android_surface_mock, CreateGPUSurface(gr_context.get()))
              .WillOnce(Return(ByMove(std::unique_ptr<Surface>())));
          return android_surface_mock;
        });
    EXPECT_CALL(*jni_mock, createOverlaySurface2(100, 200))
        .WillOnce(Return(
            ByMove(std::make_unique<PlatformViewAndroidJNI::OverlayMetadata>(
                0, valid_window))));
    EXPECT_EQ(nullptr, pool->GetLayer(gr_context.get(), *android_context,
                                      jni_mock, surface_factory));
    EXPECT_FALSE(pool->HasLayers());
    EXPECT_TRUE(pool->HasJavaOverlay());
    EXPECT_CALL(*jni_mock, destroyOverlaySurface2()).Times(1);
    pool->DestroyLayers(jni_mock);
    EXPECT_FALSE(pool->HasJavaOverlay());
  }
}

}  // namespace testing
}  // namespace flutter
