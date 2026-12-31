// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>
#include <vector>

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/core/formats.h"
#include "impeller/entity/entity_pass_target.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/entity/render_target_cache.h"
#include "impeller/renderer/testing/mocks.h"

namespace impeller {
namespace testing {

using EntityPassTargetTest = EntityPlayground;
INSTANTIATE_PLAYGROUND_SUITE(EntityPassTargetTest);

TEST_P(EntityPassTargetTest, SwapWithMSAATexture) {
  if (GetContentContext()
          .GetDeviceCapabilities()
          .SupportsImplicitResolvingMSAA()) {
    GTEST_SKIP() << "Implicit MSAA is used on this device.";
  }
  ContentContext& content_context = GetContentContext();
  auto buffer = content_context.GetContext()->CreateCommandBuffer();
  auto render_target =
      GetContentContext().GetRenderTargetCache()->CreateOffscreenMSAA(
          *content_context.GetContext(), {100, 100},
          /*mip_count=*/1);

  auto entity_pass_target = EntityPassTarget(render_target, false, false);

  auto color0 = entity_pass_target.GetRenderTarget().GetColorAttachment(0);
  auto msaa_tex = color0.texture;
  auto resolve_tex = color0.resolve_texture;

  entity_pass_target.Flip(content_context);

  color0 = entity_pass_target.GetRenderTarget().GetColorAttachment(0);

  ASSERT_EQ(msaa_tex, color0.texture);
  ASSERT_NE(resolve_tex, color0.resolve_texture);
}

TEST_P(EntityPassTargetTest, SwapWithMSAAImplicitResolve) {
  ContentContext& content_context = GetContentContext();
  auto buffer = content_context.GetContext()->CreateCommandBuffer();
  auto context = content_context.GetContext();
  auto& allocator = *context->GetResourceAllocator();

  // Emulate implicit MSAA resolve by making color resolve and msaa texture the
  // same.
  RenderTarget render_target;
  {
    PixelFormat pixel_format =
        context->GetCapabilities()->GetDefaultColorFormat();

    // Create MSAA color texture.

    TextureDescriptor color0_tex_desc;
    color0_tex_desc.storage_mode = StorageMode::kDevicePrivate;
    color0_tex_desc.type = TextureType::kTexture2DMultisample;
    color0_tex_desc.sample_count = SampleCount::kCount4;
    color0_tex_desc.format = pixel_format;
    color0_tex_desc.size = ISize{100, 100};
    color0_tex_desc.usage = TextureUsage::kRenderTarget;

    auto color0_msaa_tex = allocator.CreateTexture(color0_tex_desc);

    // Color attachment.

    ColorAttachment color0;
    color0.load_action = LoadAction::kDontCare;
    color0.store_action = StoreAction::kStoreAndMultisampleResolve;
    color0.texture = color0_msaa_tex;
    color0.resolve_texture = color0_msaa_tex;

    render_target.SetColorAttachment(color0, 0u);
    render_target.SetStencilAttachment(std::nullopt);
  }

  auto entity_pass_target = EntityPassTarget(render_target, false, true);

  auto color0 = entity_pass_target.GetRenderTarget().GetColorAttachment(0);
  auto msaa_tex = color0.texture;
  auto resolve_tex = color0.resolve_texture;

  ASSERT_EQ(msaa_tex, resolve_tex);

  entity_pass_target.Flip(content_context);

  color0 = entity_pass_target.GetRenderTarget().GetColorAttachment(0);

  ASSERT_NE(msaa_tex, color0.texture);
  ASSERT_NE(resolve_tex, color0.resolve_texture);
  ASSERT_EQ(color0.texture, color0.resolve_texture);
}

class EntityPassTargetFlipTest : public ::testing::Test {
 protected:
  void SetUp() override {
    using ::testing::_;
    using ::testing::Return;
    using ::testing::ReturnRef;
    context_ = std::make_shared<::testing::NiceMock<MockImpellerContext>>();
    allocator_ = std::make_shared<::testing::NiceMock<MockAllocator>>();
    auto capabilities =
        std::make_shared<::testing::NiceMock<MockCapabilities>>();
    capabilities_ = capabilities;
    ON_CALL(*capabilities, GetDefaultDepthStencilFormat())
        .WillByDefault(Return(PixelFormat::kD24UnormS8Uint));
    ON_CALL(*capabilities, GetDefaultColorFormat())
        .WillByDefault(Return(PixelFormat::kR8G8B8A8UNormInt));
    ON_CALL(*capabilities, GetMinimumUniformAlignment())
        .WillByDefault(Return(256u));
    ON_CALL(*capabilities, SupportsOffscreenMSAA()).WillByDefault(Return(true));
    ON_CALL(*context_, GetCapabilities())
        .WillByDefault(ReturnRef(capabilities_));
    ON_CALL(*context_, GetResourceAllocator())
        .WillByDefault(Return(allocator_));
    ON_CALL(*allocator_, GetMaxTextureSizeSupported())
        .WillByDefault(Return(ISize{4096, 4096}));
    ON_CALL(*allocator_, OnCreateBuffer(_)).WillByDefault([](const auto& desc) {
      return std::make_shared<::testing::NiceMock<MockDeviceBuffer>>(desc);
    });
    ON_CALL(*allocator_, OnCreateTexture(_, _))
        .WillByDefault([this](const TextureDescriptor& desc, bool) {
          created_.push_back(desc);
          auto texture =
              std::make_shared<::testing::NiceMock<MockTexture>>(desc);
          ON_CALL(*texture, GetSize()).WillByDefault(Return(desc.size));
          ON_CALL(*texture, IsValid()).WillByDefault(Return(true));
          return texture;
        });
    // An invalid context skips eager pipeline compilation.
    ON_CALL(*context_, IsValid()).WillByDefault(Return(false));
    cache_ = std::make_shared<RenderTargetCache>(allocator_);
    content_ = std::make_unique<ContentContext>(context_, nullptr, cache_);
  }

  RenderTarget MakeMSAATarget() {
    cache_->Start();
    RenderTarget target = cache_->CreateOffscreenMSAA(*context_, {100, 100}, 1);
    created_.clear();
    return target;
  }

  std::shared_ptr<::testing::NiceMock<MockImpellerContext>> context_;
  std::shared_ptr<::testing::NiceMock<MockAllocator>> allocator_;
  std::shared_ptr<const Capabilities> capabilities_;
  std::shared_ptr<RenderTargetCache> cache_;
  std::unique_ptr<ContentContext> content_;
  std::vector<TextureDescriptor> created_;
};

TEST_F(EntityPassTargetFlipTest,
       ExplicitResolveFlipAllocatesSingleSampleWithoutDepthStencil) {
  const RenderTarget target = MakeMSAATarget();
  ASSERT_TRUE(target.IsValid());
  ASSERT_EQ(cache_->CachedTextureCount(), 1u);

  EntityPassTarget pass_target(target, /*supports_read_from_resolve=*/false,
                               /*supports_implicit_msaa=*/false);
  ASSERT_TRUE(pass_target.Flip(*content_));

  ASSERT_EQ(created_.size(), 1u);
  const TextureDescriptor& secondary = created_.front();
  EXPECT_EQ(secondary.sample_count, SampleCount::kCount1);
  EXPECT_EQ(secondary.type, TextureType::kTexture2D);
  EXPECT_EQ(secondary.size, ISize(100, 100));
  EXPECT_EQ(secondary.format, PixelFormat::kR8G8B8A8UNormInt);
  EXPECT_EQ(secondary.usage,
            TextureUsage::kRenderTarget | TextureUsage::kShaderRead);
  EXPECT_EQ(secondary.storage_mode, StorageMode::kDevicePrivate);

  // Verify no MSAA or depth/stencil target was added to the cache for the
  // secondary.
  ASSERT_EQ(cache_->CachedTextureCount(), 2u);
  size_t msaa_entries = 0u;
  size_t depth_stencil_entries = 0u;
  size_t single_sample_color_only_entries = 0u;
  for (auto it = cache_->GetRenderTargetDataBegin();
       it != cache_->GetRenderTargetDataEnd(); ++it) {
    if (it->config.has_msaa) {
      ++msaa_entries;
    }
    if (it->config.has_depth_stencil) {
      ++depth_stencil_entries;
    }
    if (!it->config.has_msaa && !it->config.has_depth_stencil) {
      ++single_sample_color_only_entries;
    }
  }
  EXPECT_EQ(msaa_entries, 1u);
  EXPECT_EQ(depth_stencil_entries, 1u);
  EXPECT_EQ(single_sample_color_only_entries, 1u);
}

TEST_F(EntityPassTargetFlipTest, SecondFlipAllocatesNothing) {
  EntityPassTarget pass_target(MakeMSAATarget(),
                               /*supports_read_from_resolve=*/false,
                               /*supports_implicit_msaa=*/false);
  ASSERT_TRUE(pass_target.Flip(*content_));
  ASSERT_TRUE(pass_target.Flip(*content_));
  ASSERT_TRUE(pass_target.Flip(*content_));
  EXPECT_EQ(created_.size(), 1u);
}

TEST_F(EntityPassTargetFlipTest, FlipSwapAndReturnContractPreserved) {
  EntityPassTarget pass_target(MakeMSAATarget(),
                               /*supports_read_from_resolve=*/false,
                               /*supports_implicit_msaa=*/false);
  const ColorAttachment before =
      pass_target.GetRenderTarget().GetColorAttachment(0);

  const auto first_backdrop = pass_target.Flip(*content_);
  const ColorAttachment after_first =
      pass_target.GetRenderTarget().GetColorAttachment(0);
  EXPECT_EQ(first_backdrop, before.resolve_texture);
  EXPECT_EQ(after_first.texture, before.texture);
  EXPECT_NE(after_first.resolve_texture, before.resolve_texture);

  const auto second_backdrop = pass_target.Flip(*content_);
  const ColorAttachment after_second =
      pass_target.GetRenderTarget().GetColorAttachment(0);
  EXPECT_EQ(second_backdrop, after_first.resolve_texture);
  EXPECT_EQ(after_second.resolve_texture, before.resolve_texture);
  EXPECT_EQ(after_second.texture, before.texture);
}

}  // namespace testing
}  // namespace impeller
