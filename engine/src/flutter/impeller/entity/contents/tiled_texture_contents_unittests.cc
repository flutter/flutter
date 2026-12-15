// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>

#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/entity/contents/filters/color_filter_contents.h"
#include "impeller/entity/contents/filters/inputs/filter_input.h"
#include "impeller/entity/contents/test/recording_render_pass.h"
#include "impeller/entity/contents/texture_contents.h"
#include "impeller/entity/contents/tiled_texture_contents.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/playground/playground_test.h"
#include "third_party/googletest/googletest/include/gtest/gtest.h"

namespace impeller {
namespace testing {

using EntityTest = EntityPlayground;

TEST_P(EntityTest, TiledTextureContentsRendersWithCorrectPipeline) {
  TextureDescriptor texture_desc;
  texture_desc.size = {100, 100};
  texture_desc.type = TextureType::kTexture2D;
  texture_desc.format = PixelFormat::kR8G8B8A8UNormInt;
  texture_desc.storage_mode = StorageMode::kDevicePrivate;
  auto texture =
      GetContext()->GetResourceAllocator()->CreateTexture(texture_desc);

  auto geom = Geometry::MakeCover();
  TiledTextureContents contents(geom.get());
  contents.SetTexture(texture);

  ContentContext& content_context = GetContentContext();
  auto buffer = content_context.GetContext()->CreateCommandBuffer();
  auto render_target =
      GetContentContext().GetRenderTargetCache()->CreateOffscreenMSAA(
          *content_context.GetContext(), {100, 100},
          /*mip_count=*/1);
  auto render_pass = buffer->CreateRenderPass(render_target);
  auto recording_pass = std::make_shared<RecordingRenderPass>(
      render_pass, GetContext(), render_target);

  ASSERT_TRUE(contents.Render(GetContentContext(), {}, *recording_pass));
  const std::vector<Command>& commands = recording_pass->GetCommands();

  ASSERT_EQ(commands.size(), 1u);
#ifdef IMPELLER_DEBUG
  EXPECT_TRUE(commands[0].pipeline->GetDescriptor().GetLabel().find(
                  "TextureFill Pipeline") != std::string::npos);
#endif  // IMPELLER_DEBUG
  auto options = OptionsFromPassAndEntity(*recording_pass, {});
  options.primitive_type = PrimitiveType::kTriangleStrip;
  EXPECT_EQ(commands[0].pipeline,
            GetContentContext().GetTiledTexturePipeline(options));

  if (GetParam() == PlaygroundBackend::kMetal) {
    recording_pass->EncodeCommands();
  }
}

// An axis-aligned rect that fits in the texture can be snapshotted as the
// texture itself, but not when there is a color filter, which is only applied
// when rendering.
TEST_P(EntityTest, TiledTextureContentsSnapshotAppliesColorFilter) {
  TextureDescriptor texture_desc;
  texture_desc.size = {100, 100};
  texture_desc.type = TextureType::kTexture2D;
  texture_desc.format = PixelFormat::kR8G8B8A8UNormInt;
  texture_desc.storage_mode = StorageMode::kDevicePrivate;
  auto texture =
      GetContext()->GetResourceAllocator()->CreateTexture(texture_desc);

  auto geom = Geometry::MakeRect(Rect::MakeXYWH(0, 0, 100, 100));
  TiledTextureContents contents(geom.get());
  contents.SetTexture(texture);

  // Without a color filter, the texture itself is the snapshot.
  std::optional<Snapshot> snapshot =
      contents.RenderToSnapshot(GetContentContext(), {}, {});
  ASSERT_TRUE(snapshot.has_value());
  EXPECT_EQ(snapshot->texture, texture);

  // With a color filter, the snapshot must be rendered.
  contents.SetColorFilter([](const FilterInput::Ref& input) {
    return ColorFilterContents::MakeBlend(BlendMode::kModulate, {input},
                                          Color::Green());
  });
  snapshot = contents.RenderToSnapshot(GetContentContext(), {}, {});
  ASSERT_TRUE(snapshot.has_value());
  EXPECT_NE(snapshot->texture, texture);
}

// GL_OES_EGL_image_external isn't supported on MacOS hosts.
#if !defined(FML_OS_MACOSX)
TEST_P(EntityTest, TiledTextureContentsRendersWithCorrectPipelineExternalOES) {
  if (GetParam() != PlaygroundBackend::kOpenGLES &&
      GetParam() != PlaygroundBackend::kOpenGLESSDF) {
    GTEST_SKIP()
        << "External OES textures are only valid for the OpenGLES backend.";
  }

  TextureDescriptor texture_desc;
  texture_desc.size = {100, 100};
  texture_desc.type = TextureType::kTextureExternalOES;
  texture_desc.format = PixelFormat::kR8G8B8A8UNormInt;
  texture_desc.storage_mode = StorageMode::kDevicePrivate;
  auto texture =
      GetContext()->GetResourceAllocator()->CreateTexture(texture_desc);
  auto contents = TextureContents::MakeRect(Rect::MakeSize(texture->GetSize()));
  contents->SetTexture(texture);
  contents->SetSourceRect(Rect::MakeSize(texture->GetSize()));
  contents->SetStrictSourceRect(false);

  ContentContext& content_context = GetContentContext();
  auto buffer = content_context.GetContext()->CreateCommandBuffer();
  auto render_target =
      GetContentContext().GetRenderTargetCache()->CreateOffscreenMSAA(
          *content_context.GetContext(), {100, 100},
          /*mip_count=*/1);
  auto render_pass = buffer->CreateRenderPass(render_target);

  ASSERT_TRUE(contents->Render(GetContentContext(), {}, *render_pass));
  const std::vector<Command>& commands = render_pass->GetCommands();

  ASSERT_EQ(commands.size(), 1u);

  auto options = OptionsFromPassAndEntity(*render_pass, {});
  options.primitive_type = PrimitiveType::kTriangleStrip;
  EXPECT_EQ(commands[0].pipeline,
            GetContentContext().GetTiledTextureExternalPipeline(options));
}
#endif

}  // namespace testing
}  // namespace impeller
