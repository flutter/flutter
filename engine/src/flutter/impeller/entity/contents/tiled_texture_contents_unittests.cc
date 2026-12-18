// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <memory>

#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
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

// The texture itself can be the snapshot only when the geometry is exactly the
// texture's bounds. For a smaller rect inside them, the snapshot must be
// rendered, so the texture is cropped by the rect instead of stretched over it.
TEST_P(EntityTest, TiledTextureContentsSnapshotCropsToGeometry) {
  TextureDescriptor texture_desc;
  texture_desc.size = {100, 100};
  texture_desc.type = TextureType::kTexture2D;
  texture_desc.format = PixelFormat::kR8G8B8A8UNormInt;
  texture_desc.storage_mode = StorageMode::kDevicePrivate;
  auto texture =
      GetContext()->GetResourceAllocator()->CreateTexture(texture_desc);

  Entity entity;
  entity.SetTransform(Matrix::MakeTranslation({10, 20}) *
                      Matrix::MakeScale(Vector2(2, 2)));

  // The geometry is the texture's bounds: the texture itself is the snapshot,
  // placed by the entity transform.
  auto full_geom = Geometry::MakeRect(Rect::MakeXYWH(0, 0, 100, 100));
  TiledTextureContents full_contents(full_geom.get());
  full_contents.SetTexture(texture);
  std::optional<Snapshot> snapshot =
      full_contents.RenderToSnapshot(GetContentContext(), entity, {});
  ASSERT_TRUE(snapshot.has_value());
  EXPECT_EQ(snapshot->texture, texture);
  EXPECT_EQ(snapshot->transform, entity.GetTransform());

  // The geometry is inside the texture's bounds: the snapshot is rendered.
  auto inner_geom = Geometry::MakeRect(Rect::MakeXYWH(25, 25, 50, 50));
  TiledTextureContents inner_contents(inner_geom.get());
  inner_contents.SetTexture(texture);
  snapshot = inner_contents.RenderToSnapshot(GetContentContext(), entity, {});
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
