// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>

#include "flutter/testing/testing.h"
#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/entity/render_target_cache.h"
#include "impeller/playground/playground_test.h"
#include "impeller/renderer/testing/mocks.h"

namespace impeller {
namespace testing {

using RenderTargetCacheTest = EntityPlayground;
INSTANTIATE_PLAYGROUND_SUITE(RenderTargetCacheTest);

class TestAllocator : public Allocator {
 public:
  TestAllocator() = default;

  ~TestAllocator() = default;

  ISize GetMaxTextureSizeSupported() const override {
    return ISize(1024, 1024);
  };

  std::shared_ptr<DeviceBuffer> OnCreateBuffer(
      const DeviceBufferDescriptor& desc) override {
    if (should_fail) {
      return nullptr;
    }
    return std::make_shared<MockDeviceBuffer>(desc);
  };

  virtual std::shared_ptr<Texture> OnCreateTexture(
      const TextureDescriptor& desc,
      bool threadsafe) override {
    if (should_fail) {
      return nullptr;
    }
    return std::make_shared<MockTexture>(desc);
  };

  bool should_fail = false;
};

class DepthStencilFailingAllocator : public Allocator {
 public:
  DepthStencilFailingAllocator(std::shared_ptr<Allocator> delegate,
                               PixelFormat depth_stencil_format)
      : delegate_(std::move(delegate)),
        depth_stencil_format_(depth_stencil_format) {}

  ISize GetMaxTextureSizeSupported() const override {
    return delegate_->GetMaxTextureSizeSupported();
  }

  std::shared_ptr<DeviceBuffer> OnCreateBuffer(
      const DeviceBufferDescriptor& desc) override {
    return delegate_->CreateBuffer(desc);
  }

  std::shared_ptr<Texture> OnCreateTexture(const TextureDescriptor& desc,
                                           bool threadsafe) override {
    if (desc.format == depth_stencil_format_) {
      depth_stencil_failures++;
      return nullptr;
    }
    auto texture = delegate_->CreateTexture(desc);
    if (texture) {
      color_allocations++;
    }
    return texture;
  }

  size_t color_allocations = 0u;
  size_t depth_stencil_failures = 0u;

 private:
  std::shared_ptr<Allocator> delegate_;
  PixelFormat depth_stencil_format_;
};

TEST_P(RenderTargetCacheTest, CachesUsedTexturesAcrossFrames) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/0);

  render_target_cache.Start();
  // Create two render targets of the same exact size/shape. Both should be
  // marked as used this frame, so the cached data set will contain two.
  render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);

  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  render_target_cache.End();
  render_target_cache.Start();

  // Next frame, only create one texture. The set will still contain two,
  // but one will be removed at the end of the frame.
  render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  render_target_cache.End();
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 1u);
}

TEST_P(RenderTargetCacheTest, CachesUsedTexturesAcrossFramesWithKeepAlive) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/3);

  render_target_cache.Start();
  // Create two render targets of the same exact size/shape. Both should be
  // marked as used this frame, so the cached data set will contain two.
  render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);

  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  render_target_cache.End();
  render_target_cache.Start();

  // The unused texture is kept alive until the keep alive countdown
  // reaches 0.
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  for (auto i = 0; i < 3; i++) {
    render_target_cache.Start();
    render_target_cache.End();
    EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);
  }
  // After the countdown has elapsed the texture is removed.
  render_target_cache.Start();
  render_target_cache.End();
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 0u);
}

TEST_P(RenderTargetCacheTest, DoesNotPersistFailedAllocations) {
  ScopedValidationDisable disable;
  auto allocator = std::make_shared<TestAllocator>();
  auto render_target_cache =
      RenderTargetCache(allocator, /*keep_alive_frame_count=*/0);

  render_target_cache.Start();
  allocator->should_fail = true;

  auto render_target =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);

  EXPECT_FALSE(render_target.IsValid());
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 0u);
}

TEST_P(RenderTargetCacheTest, DoesNotPersistDepthStencilAllocationFailure) {
  ScopedValidationDisable disable;
  auto allocator = std::make_shared<DepthStencilFailingAllocator>(
      GetContext()->GetResourceAllocator(),
      GetContext()->GetCapabilities()->GetDefaultDepthStencilFormat());
  auto render_target_cache =
      RenderTargetCache(allocator, /*keep_alive_frame_count=*/0);

  render_target_cache.Start();
  RenderTarget offscreen =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  RenderTarget offscreen_msaa =
      render_target_cache.CreateOffscreenMSAA(*GetContext(), {100, 100}, 1);
  render_target_cache.End();

  // Both color allocations succeed, but failing depth/stencil setup must mark
  // the targets invalid so neither enters the cache.
  EXPECT_FALSE(offscreen.IsValid());
  EXPECT_FALSE(offscreen_msaa.IsValid());
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 0u);
  EXPECT_GE(allocator->color_allocations, 2u);
  EXPECT_EQ(allocator->depth_stencil_failures, 2u);
}

TEST_P(RenderTargetCacheTest, CachedTextureGetsNewAttachmentConfig) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/0);

  render_target_cache.Start();
  RenderTarget::AttachmentConfig color_attachment_config =
      RenderTarget::kDefaultColorAttachmentConfig;
  RenderTarget target1 = render_target_cache.CreateOffscreen(
      *GetContext(), {100, 100}, 1, "Offscreen1", color_attachment_config);
  render_target_cache.End();

  render_target_cache.Start();
  color_attachment_config.clear_color = Color::Red();
  RenderTarget target2 = render_target_cache.CreateOffscreen(
      *GetContext(), {100, 100}, 1, "Offscreen2", color_attachment_config);
  render_target_cache.End();

  ColorAttachment color1 = target1.GetColorAttachment(0);
  ColorAttachment color2 = target2.GetColorAttachment(0);
  // The second color attachment should reuse the first attachment's texture
  // but with attributes from the second AttachmentConfig.
  EXPECT_EQ(color2.texture, color1.texture);
  EXPECT_EQ(color2.clear_color, Color::Red());
}

TEST_P(RenderTargetCacheTest, CreateWithEmptySize) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/0);

  render_target_cache.Start();
  RenderTarget empty_target =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 0}, 1);
  RenderTarget empty_target_msaa =
      render_target_cache.CreateOffscreenMSAA(*GetContext(), {0, 0}, 1);
  render_target_cache.End();

  {
    ScopedValidationDisable disable_validation;
    EXPECT_FALSE(empty_target.IsValid());
    EXPECT_FALSE(empty_target_msaa.IsValid());
  }
}

TEST_P(RenderTargetCacheTest, ClearDropsAllCachedTextures) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/4);

  render_target_cache.Start();
  RenderTarget target1 =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  RenderTarget target2 =
      render_target_cache.CreateOffscreen(*GetContext(), {200, 200}, 1);
  render_target_cache.End();

  EXPECT_TRUE(target1.IsValid());
  EXPECT_TRUE(target2.IsValid());
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  render_target_cache.Clear();

  EXPECT_EQ(render_target_cache.CachedTextureCount(), 0u);
}

TEST_P(RenderTargetCacheTest, RemovedTextureIsNotReused) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/4);

  render_target_cache.Start();
  RenderTarget removed =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  RenderTarget kept =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  render_target_cache.RemoveFromCache(removed.GetRenderTargetTexture());
  render_target_cache.End();

  EXPECT_EQ(render_target_cache.CachedTextureCount(), 1u);

  render_target_cache.Start();
  RenderTarget first =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  RenderTarget second =
      render_target_cache.CreateOffscreen(*GetContext(), {100, 100}, 1);
  render_target_cache.End();

  EXPECT_EQ(first.GetRenderTargetTexture(), kept.GetRenderTargetTexture());
  EXPECT_NE(second.GetRenderTargetTexture(), removed.GetRenderTargetTexture());
}

TEST_P(RenderTargetCacheTest, DoesNotReuseTextureOfADifferentFormat) {
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/4);
  const PixelFormat default_format =
      GetContext()->GetCapabilities()->GetDefaultColorFormat();
  const PixelFormat other_format =
      default_format == PixelFormat::kR8G8B8A8UNormInt
          ? PixelFormat::kB8G8R8A8UNormInt
          : PixelFormat::kR8G8B8A8UNormInt;
  auto create = [&](std::optional<PixelFormat> format) {
    return render_target_cache.CreateOffscreen(
        *GetContext(), {100, 100}, 1, "Offscreen",
        RenderTarget::kDefaultColorAttachmentConfig,
        RenderTarget::kDefaultStencilAttachmentConfig, nullptr, nullptr,
        format);
  };

  render_target_cache.Start();
  RenderTarget default_target = create(std::nullopt);
  render_target_cache.End();
  ASSERT_TRUE(default_target.IsValid());
  EXPECT_EQ(default_target.GetRenderTargetPixelFormat(), default_format);

  // A target of another format gets a new texture.
  render_target_cache.Start();
  RenderTarget other_target = create(other_format);
  render_target_cache.End();
  ASSERT_TRUE(other_target.IsValid());
  EXPECT_NE(other_target.GetRenderTargetTexture(),
            default_target.GetRenderTargetTexture());
  EXPECT_EQ(other_target.GetRenderTargetPixelFormat(), other_format);
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);

  // Each cached texture is reused for a target of its own format, whether the
  // default format is requested explicitly or not.
  render_target_cache.Start();
  RenderTarget explicit_default_target = create(default_format);
  RenderTarget other_target_again = create(other_format);
  render_target_cache.End();
  EXPECT_EQ(explicit_default_target.GetRenderTargetTexture(),
            default_target.GetRenderTargetTexture());
  EXPECT_EQ(other_target_again.GetRenderTargetTexture(),
            other_target.GetRenderTargetTexture());
  EXPECT_EQ(render_target_cache.CachedTextureCount(), 2u);
}

TEST_P(RenderTargetCacheTest, DoesNotReuseMSAATextureOfADifferentFormat) {
  if (!GetContext()->GetCapabilities()->SupportsOffscreenMSAA()) {
    GTEST_SKIP() << "Offscreen MSAA is not supported.";
  }
  auto render_target_cache = RenderTargetCache(
      GetContext()->GetResourceAllocator(), /*keep_alive_frame_count=*/4);
  const PixelFormat default_format =
      GetContext()->GetCapabilities()->GetDefaultColorFormat();
  const PixelFormat other_format =
      default_format == PixelFormat::kR8G8B8A8UNormInt
          ? PixelFormat::kB8G8R8A8UNormInt
          : PixelFormat::kR8G8B8A8UNormInt;
  auto create = [&](std::optional<PixelFormat> format) {
    return render_target_cache.CreateOffscreenMSAA(
        *GetContext(), {100, 100}, 1, "Offscreen MSAA",
        RenderTarget::kDefaultColorAttachmentConfigMSAA,
        RenderTarget::kDefaultStencilAttachmentConfig, nullptr, nullptr,
        nullptr, format);
  };

  render_target_cache.Start();
  RenderTarget default_target = create(std::nullopt);
  render_target_cache.End();
  ASSERT_TRUE(default_target.IsValid());

  render_target_cache.Start();
  RenderTarget other_target = create(other_format);
  render_target_cache.End();
  ASSERT_TRUE(other_target.IsValid());
  EXPECT_NE(other_target.GetRenderTargetTexture(),
            default_target.GetRenderTargetTexture());
  EXPECT_EQ(other_target.GetRenderTargetPixelFormat(), other_format);

  render_target_cache.Start();
  RenderTarget default_target_again = create(std::nullopt);
  render_target_cache.End();
  EXPECT_EQ(default_target_again.GetRenderTargetTexture(),
            default_target.GetRenderTargetTexture());
}

}  // namespace testing
}  // namespace impeller
