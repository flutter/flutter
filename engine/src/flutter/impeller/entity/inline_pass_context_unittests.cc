// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/inline_pass_context.h"

#include <memory>

#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/base/validation.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/entity_pass_target.h"
#include "impeller/renderer/capabilities.h"
#include "impeller/renderer/render_target.h"
#include "impeller/renderer/testing/mocks.h"
#include "third_party/abseil-cpp/absl/status/status.h"

namespace impeller {
namespace testing {

namespace {

using ::testing::_;
using ::testing::NiceMock;
using ::testing::Return;
using ::testing::ReturnRef;

class InlinePassContextTest : public ::testing::Test {
 public:
  void SetUp() override {
    capabilities_ =
        CapabilitiesBuilder()
            .SetDefaultColorFormat(PixelFormat::kR8G8B8A8UNormInt)
            .SetDefaultDepthStencilFormat(PixelFormat::kD24UnormS8Uint)
            .SetDefaultGlyphAtlasFormat(PixelFormat::kA8UNormInt)
            .Build();
    ON_CALL(*allocator_, OnCreateBuffer(_))
        .WillByDefault([](const DeviceBufferDescriptor& desc) {
          return std::make_shared<NiceMock<MockDeviceBuffer>>(desc);
        });
    // Mark context invalid so ContentContext skips pipeline/empty-texture setup
    // while still exposing GetContext() for InlinePassContext.
    ON_CALL(*context_, IsValid()).WillByDefault(Return(false));
    ON_CALL(*context_, GetCapabilities())
        .WillByDefault(ReturnRef(capabilities_));
    ON_CALL(*context_, GetResourceAllocator())
        .WillByDefault(Return(allocator_));
    ON_CALL(*context_, GetCommandQueue()).WillByDefault(Return(command_queue_));
    content_context_ = std::make_unique<ContentContext>(
        context_, /*typographer_context=*/nullptr);
  }

  EntityPassTarget MakePassTarget(size_t mip_count) {
    TextureDescriptor color_desc;
    color_desc.storage_mode = StorageMode::kDevicePrivate;
    color_desc.format = PixelFormat::kR8G8B8A8UNormInt;
    color_desc.size = ISize{64, 64};
    color_desc.mip_count = mip_count;
    color_desc.usage = TextureUsage::kRenderTarget | TextureUsage::kShaderRead;
    auto color_tex = std::make_shared<NiceMock<MockTexture>>(color_desc);
    ON_CALL(*color_tex, IsValid()).WillByDefault(Return(true));
    ON_CALL(*color_tex, GetSize()).WillByDefault(Return(color_desc.size));

    TextureDescriptor ds_desc;
    ds_desc.storage_mode = StorageMode::kDeviceTransient;
    ds_desc.format = PixelFormat::kD24UnormS8Uint;
    ds_desc.size = ISize{64, 64};
    ds_desc.usage = TextureUsage::kRenderTarget;
    auto ds_tex = std::make_shared<NiceMock<MockTexture>>(ds_desc);
    ON_CALL(*ds_tex, IsValid()).WillByDefault(Return(true));
    ON_CALL(*ds_tex, GetSize()).WillByDefault(Return(ds_desc.size));

    ColorAttachment color0;
    color0.texture = color_tex;
    DepthAttachment depth;
    depth.texture = ds_tex;
    depth.store_action = StoreAction::kDontCare;
    StencilAttachment stencil;
    stencil.texture = ds_tex;
    stencil.store_action = StoreAction::kDontCare;

    RenderTarget target;
    target.SetColorAttachment(color0, 0);
    target.SetDepthAttachment(depth);
    target.SetStencilAttachment(stencil);
    return EntityPassTarget(target, /*supports_read_from_resolve=*/false,
                            /*supports_implicit_msaa=*/false);
  }

  // Use a separate context for MockRenderPass so gmock actions on context_ and
  // command_buffer do not form a shared_ptr cycle (context_ -> command_buffer
  // -> render_pass -> context_).
  std::shared_ptr<NiceMock<MockRenderPass>> MakeRenderPass(
      const RenderTarget& target) {
    auto pass_owner_context = std::make_shared<NiceMock<MockImpellerContext>>();
    auto render_pass = std::make_shared<NiceMock<MockRenderPass>>(
        std::move(pass_owner_context), target);
    ON_CALL(*render_pass, IsValid()).WillByDefault(Return(true));
    return render_pass;
  }

 protected:
  std::shared_ptr<const Capabilities> capabilities_;
  std::shared_ptr<NiceMock<MockAllocator>> allocator_ =
      std::make_shared<NiceMock<MockAllocator>>();
  std::shared_ptr<NiceMock<MockCommandQueue>> command_queue_ =
      std::make_shared<NiceMock<MockCommandQueue>>();
  std::shared_ptr<NiceMock<MockImpellerContext>> context_ =
      std::make_shared<NiceMock<MockImpellerContext>>();
  std::unique_ptr<ContentContext> content_context_;
};

}  // namespace

TEST_F(InlinePassContextTest, EndPassSubmitsAndDeactivatesOnSuccess) {
  EntityPassTarget target = MakePassTarget(/*mip_count=*/1);
  auto command_buffer = std::make_shared<NiceMock<MockCommandBuffer>>(context_);
  auto render_pass = MakeRenderPass(target.GetRenderTarget());

  EXPECT_CALL(*context_, CreateCommandBuffer())
      .WillOnce(Return(command_buffer));
  EXPECT_CALL(*command_buffer, OnCreateRenderPass(_))
      .WillOnce(Return(render_pass));
  EXPECT_CALL(*render_pass, OnEncodeCommands(_))
      .Times(1)
      .WillOnce(Return(true));
  EXPECT_CALL(*command_queue_, Submit(_, _))
      .Times(1)
      .WillOnce(Return(absl::OkStatus()));

  {
    InlinePassContext pass_context(*content_context_, target);
    ASSERT_EQ(pass_context.GetRenderPass(), render_pass);
    ASSERT_TRUE(pass_context.IsActive());

    EXPECT_TRUE(pass_context.EndPass());
    EXPECT_FALSE(pass_context.IsActive());
  }
}

TEST_F(InlinePassContextTest, EndPassClearsActivePassWhenEncodeCommandsFails) {
  ScopedValidationDisable disable_validation;

  EntityPassTarget target = MakePassTarget(/*mip_count=*/1);
  auto command_buffer = std::make_shared<NiceMock<MockCommandBuffer>>(context_);
  auto render_pass = MakeRenderPass(target.GetRenderTarget());

  EXPECT_CALL(*context_, CreateCommandBuffer())
      .WillOnce(Return(command_buffer));
  EXPECT_CALL(*command_buffer, OnCreateRenderPass(_))
      .WillOnce(Return(render_pass));
  EXPECT_CALL(*render_pass, OnEncodeCommands(_))
      .Times(1)
      .WillOnce(Return(false));
  EXPECT_CALL(*command_queue_, Submit(_, _)).Times(0);

  {
    InlinePassContext pass_context(*content_context_, target);
    ASSERT_EQ(pass_context.GetRenderPass(), render_pass);
    ASSERT_TRUE(pass_context.IsActive());

    EXPECT_FALSE(pass_context.EndPass());
    EXPECT_FALSE(pass_context.IsActive());
    // A subsequent explicit EndPass (and ~InlinePassContext on scope exit)
    // must not re-encode the already-failed pass.
    EXPECT_TRUE(pass_context.EndPass());
  }
}

TEST_F(InlinePassContextTest,
       EndPassClearsActivePassWhenMipmapGenerationFails) {
  EntityPassTarget target = MakePassTarget(/*mip_count=*/2);
  auto command_buffer = std::make_shared<NiceMock<MockCommandBuffer>>(context_);
  auto render_pass = MakeRenderPass(target.GetRenderTarget());
  auto blit_pass = std::make_shared<NiceMock<MockBlitPass>>();
  ON_CALL(*blit_pass, IsValid()).WillByDefault(Return(true));

  EXPECT_CALL(*context_, CreateCommandBuffer())
      .WillOnce(Return(command_buffer));
  EXPECT_CALL(*command_buffer, OnCreateRenderPass(_))
      .WillOnce(Return(render_pass));
  EXPECT_CALL(*command_buffer, OnCreateBlitPass()).WillOnce(Return(blit_pass));
  EXPECT_CALL(*render_pass, OnEncodeCommands(_))
      .Times(1)
      .WillOnce(Return(true));
  EXPECT_CALL(*blit_pass, OnGenerateMipmapCommand(_, _))
      .Times(1)
      .WillOnce(Return(false));
  EXPECT_CALL(*command_queue_, Submit(_, _)).Times(0);

  {
    InlinePassContext pass_context(*content_context_, target);
    ASSERT_EQ(pass_context.GetRenderPass(), render_pass);
    ASSERT_TRUE(pass_context.IsActive());

    EXPECT_FALSE(pass_context.EndPass());
    EXPECT_FALSE(pass_context.IsActive());
    // ~InlinePassContext (and any retry) must not call EncodeCommands a second
    // time after RenderPass::EncodeCommands already succeeded.
    EXPECT_TRUE(pass_context.EndPass());
  }
}

}  // namespace testing
}  // namespace impeller
