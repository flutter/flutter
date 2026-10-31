// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include <utility>

#include "embedder.h"
#include "embedder_engine.h"
#include "flutter/fml/synchronization/count_down_latch.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/shell/platform/embedder/tests/embedder_config_builder.h"
#include "flutter/shell/platform/embedder/tests/embedder_test.h"
#include "flutter/shell/platform/embedder/tests/embedder_test_context_d3d12.h"
#include "flutter/shell/platform/embedder/tests/embedder_unittests_util.h"
#include "flutter/testing/test_d3d12_context.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkCanvas.h"
#include "third_party/skia/include/core/SkColor.h"
#include "third_party/skia/include/core/SkSurface.h"

namespace flutter {
namespace testing {

using EmbedderTest = testing::EmbedderTest;

TEST_F(EmbedderTest, CanGetD3D12EmbedderContext) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();
  EmbedderConfigBuilder builder(context);
}

TEST_F(EmbedderTest, CanLaunchAndShutdownWithD3D12) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();
  fml::AutoResetWaitableEvent latch;
  context.AddIsolateCreateCallback([&latch]() { latch.Signal(); });
  EmbedderConfigBuilder builder(context);
  builder.AddCommandLineArgument("--enable-impeller");
  builder.SetSurface(DlISize(1024, 1024));
  UniqueEngine engine = builder.LaunchEngine();
  ASSERT_TRUE(engine.is_valid());
  latch.Wait();
  engine.reset();
}

// The renderer is Impeller only; a launch without it must fail cleanly.
TEST_F(EmbedderTest, D3D12RendererRequiresImpeller) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();
  EmbedderConfigBuilder builder(context);
  builder.SetSurface(DlISize(800, 600));
  UniqueEngine engine = builder.LaunchEngine();
  ASSERT_FALSE(engine.is_valid());
}

TEST_F(EmbedderTest, CanRenderWithImpellerD3D12) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();
  EmbedderConfigBuilder builder(context);
  builder.AddCommandLineArgument("--enable-impeller");
  builder.SetDartEntrypoint("render_impeller_test");
  builder.SetSurface(DlISize(800, 600));

  auto rendered_scene = context.GetNextSceneImage();

  auto engine = builder.LaunchEngine();
  ASSERT_TRUE(engine.is_valid());

  // Send a window metrics events so frames may be scheduled.
  FlutterWindowMetricsEvent event = {};
  event.struct_size = sizeof(event);
  event.width = 800;
  event.height = 600;
  event.pixel_ratio = 1.0;
  ASSERT_EQ(FlutterEngineSendWindowMetricsEvent(engine.get(), &event),
            kSuccess);

  ASSERT_TRUE(ImageMatchesFixture("impeller_test.png", rendered_scene));
  ASSERT_EQ(context.GetSurfacePresentCount(), 1u);
}

TEST_F(EmbedderTest, CanRenderWithImpellerD3D12AndCompositor) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();
  EmbedderConfigBuilder builder(context);
  builder.AddCommandLineArgument("--enable-impeller");
  builder.SetDartEntrypoint("render_impeller_test");
  builder.SetSurface(DlISize(800, 600));
  builder.SetCompositor();
  builder.SetRenderTargetType(
      EmbedderTestBackingStoreProducer::RenderTargetType::kD3D12Texture);

  auto rendered_scene = context.GetNextSceneImage();

  auto engine = builder.LaunchEngine();
  ASSERT_TRUE(engine.is_valid());

  FlutterWindowMetricsEvent event = {};
  event.struct_size = sizeof(event);
  event.width = 800;
  event.height = 600;
  event.pixel_ratio = 1.0;
  ASSERT_EQ(FlutterEngineSendWindowMetricsEvent(engine.get(), &event),
            kSuccess);

  ASSERT_TRUE(ImageMatchesFixture("impeller_test.png", rendered_scene));

  // The compositor presents, so the root surface never does.
  ASSERT_EQ(context.GetSurfacePresentCount(), 0u);
  ASSERT_EQ(context.GetCompositor().GetBackingStoresCreatedCount(), 1u);
}

TEST_F(EmbedderTest, CanRenderPlatformViewWithImpellerD3D12) {
  EmbedderTestContextD3D12& context =
      GetEmbedderContext<EmbedderTestContextD3D12>();

  EmbedderConfigBuilder builder(context);
  builder.AddCommandLineArgument("--enable-impeller");
  builder.SetSurface(DlISize(800, 600));
  builder.SetCompositor();
  builder.SetDartEntrypoint("render_impeller_platform_view");
  builder.SetRenderTargetType(
      EmbedderTestBackingStoreProducer::RenderTargetType::kD3D12Texture);

  auto rendered_scene = context.GetNextSceneImage();

  fml::CountDownLatch latch(3);

  context.AddFfiNativeCallback(
      "SignalNativeTest", CREATE_FFI_LAMBDA([&latch]() { latch.CountDown(); }));

  context.GetCompositor().SetPlatformViewRendererCallback(
      [&](const FlutterLayer& layer,
          GrDirectContext* context) -> sk_sp<SkImage> {
        auto surface = CreateRenderSurface(layer, context);
        auto canvas = surface->getCanvas();
        FML_CHECK(canvas != nullptr);

        switch (layer.platform_view->identifier) {
          case 1: {
            SkPaint paint;
            paint.setColor(SK_ColorGREEN);
            const auto& rect =
                SkRect::MakeWH(layer.size.width, layer.size.height);
            canvas->drawRect(rect, paint);
            latch.CountDown();
          } break;
          default:
            FML_CHECK(false)
                << "Test was asked to composite an unknown platform view.";
        }

        return surface->makeImageSnapshot();
      });

  auto engine = builder.LaunchEngine();
  ASSERT_TRUE(engine.is_valid());

  FlutterWindowMetricsEvent event = {};
  event.struct_size = sizeof(event);
  event.width = 800;
  event.height = 600;
  event.pixel_ratio = 1.0;
  ASSERT_EQ(FlutterEngineSendWindowMetricsEvent(engine.get(), &event),
            kSuccess);

  latch.Wait();

  ASSERT_TRUE(
      ImageMatchesFixture("impeller_render_platform_view.png", rendered_scene));
}

namespace {

constexpr int kWidth = 800;
constexpr int kHeight = 600;
constexpr int kTextureId = 1;

/// A texture whose top half is red and bottom half blue, the picture the
/// external texture fixture expects.
Microsoft::WRL::ComPtr<ID3D12Resource> CreateTextureWithPixels(
    const fml::RefPtr<TestD3D12Context>& context,
    int width,
    int height,
    DXGI_FORMAT format) {
  auto texture = context->CreateTexture({width, height}, format,
                                        /*render_target=*/false);
  if (!texture) {
    return nullptr;
  }
  const SkColorType color_type = format == DXGI_FORMAT_B8G8R8A8_UNORM
                                     ? kBGRA_8888_SkColorType
                                     : kRGBA_8888_SkColorType;
  SkBitmap bitmap;
  bitmap.allocPixels(
      SkImageInfo::Make(width, height, color_type, kPremul_SkAlphaType));
  SkCanvas canvas(bitmap);
  SkPaint red_paint;
  red_paint.setColor(SK_ColorRED);
  canvas.drawRect(SkRect::MakeWH(width, height / 2), red_paint);
  SkPaint blue_paint;
  blue_paint.setColor(SK_ColorBLUE);
  canvas.drawRect(SkRect::MakeXYWH(0, height / 2, width, height / 2),
                  blue_paint);
  if (!context->UploadPixels(texture.Get(), bitmap.pixmap())) {
    return nullptr;
  }
  return texture;
}

struct ExternalTextureState {
  fml::RefPtr<TestD3D12Context> context;
  DXGI_FORMAT format = DXGI_FORMAT_R8G8B8A8_UNORM;
  size_t frames_served = 0;
  size_t textures_destroyed = 0;
};

struct TextureHandle {
  ExternalTextureState* state;
  Microsoft::WRL::ComPtr<ID3D12Resource> texture;
};

void DestroyTextureHandle(void* user_data) {
  auto* handle = reinterpret_cast<TextureHandle*>(user_data);
  handle->state->textures_destroyed++;
  delete handle;
}

ExternalTextureState* g_external_texture_state = nullptr;

bool ExternalTextureFrameCallback(void* user_data,
                                  int64_t texture_id,
                                  size_t width,
                                  size_t height,
                                  FlutterD3D12ExternalTexture* texture) {
  ExternalTextureState* state = g_external_texture_state;
  auto resource =
      CreateTextureWithPixels(state->context, kWidth, kHeight, state->format);
  if (!resource) {
    return false;
  }
  auto* handle = new TextureHandle{state, resource};
  state->frames_served++;
  texture->resource = resource.Get();
  texture->format = state->format;
  texture->user_data = handle;
  texture->destruction_callback = DestroyTextureHandle;
  texture->width = width;
  texture->height = height;
  return true;
}

void RunExternalTextureTest(EmbedderTestContextD3D12& context,
                            DXGI_FORMAT format) {
  ExternalTextureState state;
  state.context = context.d3d12_context();
  state.format = format;
  g_external_texture_state = &state;
  context.GetRendererConfig().d3d12.external_texture_frame_callback =
      ExternalTextureFrameCallback;

  EmbedderConfigBuilder builder(context);
  fml::AutoResetWaitableEvent latch;
  ON_CALL(context.PresentCallbackMock(), Call()).WillByDefault([&] {
    latch.Signal();
  });
  builder.AddCommandLineArgument("--enable-impeller");
  builder.SetDartEntrypoint("render_texture_impeller_test");
  builder.SetSurface(DlISize(kWidth, kHeight));

  std::future<sk_sp<SkImage>> rendered_scene = context.GetNextSceneImage();
  UniqueEngine engine = builder.LaunchEngine();
  ASSERT_TRUE(engine.is_valid());
  flutter::EmbedderEngine* embedder_engine = ToEmbedderEngine(engine.get());
  ASSERT_TRUE(embedder_engine->RegisterTexture(kTextureId));

  FlutterWindowMetricsEvent event = {};
  event.struct_size = sizeof(event);
  event.width = kWidth;
  event.height = kHeight;
  event.pixel_ratio = 1.0;
  ASSERT_EQ(FlutterEngineSendWindowMetricsEvent(engine.get(), &event),
            kSuccess);

  latch.Wait();
  ASSERT_TRUE(
      ImageMatchesFixture("external_texture_impeller.png", rendered_scene));
  ASSERT_EQ(state.frames_served, 1u);

  // Each new frame fetches a fresh texture and releases the previous one once
  // the GPU is done with it.
  for (int i = 0; i < 3; i++) {
    std::future<sk_sp<SkImage>> next_scene = context.GetNextSceneImage();
    ASSERT_TRUE(embedder_engine->MarkTextureFrameAvailable(kTextureId));
    latch.Wait();
    ASSERT_TRUE(
        ImageMatchesFixture("external_texture_impeller.png", next_scene));
  }
  ASSERT_EQ(state.frames_served, 4u);
  ASSERT_GE(state.textures_destroyed, 2u);

  engine.reset();
  // Shutdown releases whatever the last frames still held.
  ASSERT_EQ(state.textures_destroyed, state.frames_served);
  context.GetRendererConfig().d3d12.external_texture_frame_callback = nullptr;
  g_external_texture_state = nullptr;
}

}  // namespace

TEST_F(EmbedderTest, RenderTextureWithImpellerD3D12) {
  RunExternalTextureTest(GetEmbedderContext<EmbedderTestContextD3D12>(),
                         DXGI_FORMAT_R8G8B8A8_UNORM);
}

// A BGRA texture renders with the channels in place.
TEST_F(EmbedderTest, RenderBGRATextureWithImpellerD3D12) {
  RunExternalTextureTest(GetEmbedderContext<EmbedderTestContextD3D12>(),
                         DXGI_FORMAT_B8G8R8A8_UNORM);
}

}  // namespace testing
}  // namespace flutter
