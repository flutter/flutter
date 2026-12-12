// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/flow/layers/texture_layer.h"

#include "flutter/flow/layers/transform_layer.h"

#include "flutter/flow/testing/diff_context_test.h"
#include "flutter/flow/testing/layer_test.h"
#include "flutter/flow/testing/mock_layer.h"
#include "flutter/flow/testing/mock_texture.h"
#include "flutter/fml/macros.h"
#include "flutter/testing/display_list_testing.h"

namespace flutter {
namespace testing {

using TextureLayerTest = LayerTest;

TEST_F(TextureLayerTest, InvalidTexture) {
  const DlPoint layer_offset = DlPoint(0.0f, 0.0f);
  const DlSize layer_size = DlSize(8.0f, 8.0f);
  auto layer = std::make_shared<TextureLayer>(
      layer_offset, layer_size, 0, false, DlImageSampling::kNearestNeighbor);

  layer->Preroll(preroll_context());
  EXPECT_EQ(layer->paint_bounds(),
            DlRect::MakeOriginSize(layer_offset, layer_size));
  EXPECT_TRUE(layer->needs_painting(paint_context()));

  layer->Paint(display_list_paint_context());
  EXPECT_TRUE(display_list()->Equals(DisplayList()));
}

#ifndef NDEBUG
TEST_F(TextureLayerTest, PaintingEmptyLayerDies) {
  const DlPoint layer_offset = DlPoint(0.0f, 0.0f);
  const DlSize layer_size = DlSize(0.0f, 0.0f);
  const int64_t texture_id = 0;
  auto mock_texture = std::make_shared<MockTexture>(texture_id);
  auto layer =
      std::make_shared<TextureLayer>(layer_offset, layer_size, texture_id,
                                     false, DlImageSampling::kNearestNeighbor);

  // Ensure the texture is located by the Layer.
  preroll_context()->texture_registry->RegisterTexture(mock_texture);

  layer->Preroll(preroll_context());
  EXPECT_EQ(layer->paint_bounds(), DlRect());
  EXPECT_FALSE(layer->needs_painting(paint_context()));

  EXPECT_DEATH_IF_SUPPORTED(layer->Paint(paint_context()),
                            "needs_painting\\(context\\)");
}

TEST_F(TextureLayerTest, PaintBeforePrerollDies) {
  const DlPoint layer_offset = DlPoint(0.0f, 0.0f);
  const DlSize layer_size = DlSize(8.0f, 8.0f);
  const int64_t texture_id = 0;
  auto mock_texture = std::make_shared<MockTexture>(texture_id);
  auto layer = std::make_shared<TextureLayer>(
      layer_offset, layer_size, texture_id, false, DlImageSampling::kLinear);

  // Ensure the texture is located by the Layer.
  preroll_context()->texture_registry->RegisterTexture(mock_texture);

  EXPECT_DEATH_IF_SUPPORTED(layer->Paint(paint_context()),
                            "needs_painting\\(context\\)");
}
#endif

TEST_F(TextureLayerTest, PaintingWithLinearSampling) {
  const DlPoint layer_offset = DlPoint(0.0f, 0.0f);
  const DlSize layer_size = DlSize(8.0f, 8.0f);
  const DlRect layer_bounds = DlRect::MakeOriginSize(layer_offset, layer_size);
  const int64_t texture_id = 0;
  const auto texture_image = MockTexture::MakeTestTexture(20, 20, 5);
  auto mock_texture = std::make_shared<MockTexture>(texture_id, texture_image);
  auto layer = std::make_shared<TextureLayer>(
      layer_offset, layer_size, texture_id, false, DlImageSampling::kLinear);

  // Ensure the texture is located by the Layer.
  preroll_context()->texture_registry->RegisterTexture(mock_texture);

  layer->Preroll(preroll_context());
  EXPECT_EQ(layer->paint_bounds(), layer_bounds);
  EXPECT_TRUE(layer->needs_painting(paint_context()));

  layer->Paint(display_list_paint_context());
  DisplayListBuilder expected_builder;
  /* (Texture)layer::Paint */ {
    expected_builder.DrawImageRect(texture_image, layer_bounds,
                                   DlImageSampling::kLinear);
  }
  EXPECT_TRUE(DisplayListsEQ_Verbose(display_list(), expected_builder.Build()));
}

using TextureLayerDiffTest = DiffContextTest;

TEST_F(TextureLayerDiffTest, TextureInRetainedLayer) {
  MockLayerTree tree1;
  auto container = std::make_shared<ContainerLayer>();
  tree1.root()->Add(container);
  auto layer = std::make_shared<TextureLayer>(DlPoint(), DlSize(100, 100), 0,
                                              false, DlImageSampling::kLinear);
  container->Add(layer);

  MockLayerTree tree2;
  tree2.root()->Add(container);  // retained layer

  Damage damage = DiffLayerTree(tree1, MockLayerTree());
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));

  damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

namespace {

std::shared_ptr<TextureLayer> MakeTextureLayer(
    int64_t texture_id,
    const DlPoint& offset = DlPoint()) {
  return std::make_shared<TextureLayer>(offset, DlSize(100, 100), texture_id,
                                        false, DlImageSampling::kLinear);
}

}  // namespace

// Textures that do not identify their frames (such as Android's) keep being
// damaged on every frame.
TEST_F(TextureLayerDiffTest, TextureWithoutFrameIdsIsAlwaysDamaged) {
  auto texture = std::make_shared<MockTexture>(0);
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0));
  Damage damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerDiffTest, TextureWithoutNewFrameIsNotDamaged) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  Damage damage = DiffLayerTree(tree1, MockLayerTree());
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));

  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0));
  damage = DiffLayerTree(tree2, tree1);
  EXPECT_TRUE(damage.frame_damage.IsEmpty());

  texture->MarkNewFrameAvailable();
  MockLayerTree tree3;
  tree3.root()->Add(MakeTextureLayer(0));
  damage = DiffLayerTree(tree3, tree2);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerDiffTest, RetainedTextureWithoutNewFrameIsNotDamaged) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  auto container = std::make_shared<ContainerLayer>();
  tree1.root()->Add(container);
  container->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  MockLayerTree tree2;
  tree2.root()->Add(container);  // retained layer
  Damage damage = DiffLayerTree(tree2, tree1);
  EXPECT_TRUE(damage.frame_damage.IsEmpty());

  texture->MarkNewFrameAvailable();
  MockLayerTree tree3;
  tree3.root()->Add(container);  // retained layer
  damage = DiffLayerTree(tree3, tree2);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerDiffTest, MovedTextureIsDamaged) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0, DlPoint(50, 0)));
  Damage damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 150, 100));
}

TEST_F(TextureLayerDiffTest, ReplacedTextureIsDamaged) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  // Another texture registered under the same id.
  texture_registry()->UnregisterTexture(0);
  auto replacement = std::make_shared<MockTexture>(0);
  replacement->IdentifyFrames();
  texture_registry()->RegisterTexture(replacement);

  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0));
  Damage damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerDiffTest, TextureDamageIsMappedToTheLayer) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  // A 200x100 frame shown at half its size.
  auto make_layer = [] {
    return std::make_shared<TextureLayer>(DlPoint(10, 10), DlSize(100, 50), 0,
                                          false, DlImageSampling::kLinear);
  };
  MockLayerTree tree1;
  tree1.root()->Add(make_layer());
  DiffLayerTree(tree1, MockLayerTree());

  texture->MarkNewFrameAvailable();
  texture->set_damage(Texture::Damage{
      .frame_size = DlISize(200, 100),
      .rect = DlIRect::MakeLTRB(20, 20, 40, 40),
  });
  MockLayerTree tree2;
  tree2.root()->Add(make_layer());
  auto damage = DiffLayerTree(tree2, tree1);
  // One more pixel around the damage for linear sampling: (19, 19, 41, 41),
  // halved and offset by the layer.
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(19, 19, 31, 31));
}

TEST_F(TextureLayerDiffTest, TextureDamageFollowsTransform) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  auto make_transform = [] {
    auto transform =
        std::make_shared<TransformLayer>(DlMatrix::MakeTranslation({100, 200}));
    transform->Add(
        std::make_shared<TextureLayer>(DlPoint(), DlSize(100, 100), 0, false,
                                       DlImageSampling::kNearestNeighbor));
    return transform;
  };
  auto transform1 = make_transform();
  MockLayerTree tree1;
  tree1.root()->Add(transform1);
  DiffLayerTree(tree1, MockLayerTree());

  texture->MarkNewFrameAvailable();
  texture->set_damage(Texture::Damage{
      .frame_size = DlISize(100, 100),
      .rect = DlIRect::MakeLTRB(10, 10, 20, 20),
  });
  auto transform2 = make_transform();
  transform2->AssignOldLayer(transform1.get());
  MockLayerTree tree2;
  tree2.root()->Add(transform2);
  auto damage = DiffLayerTree(tree2, tree1);
  // One more pixel around the damage, translated.
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(109, 209, 121, 221));
}

TEST_F(TextureLayerDiffTest, EmptyTextureDamageDamagesNothing) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  texture->MarkNewFrameAvailable();
  texture->set_damage(Texture::Damage{
      .frame_size = DlISize(100, 100),
      .rect = DlIRect(),
  });
  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0));
  auto damage = DiffLayerTree(tree2, tree1);
  EXPECT_TRUE(damage.frame_damage.IsEmpty());
}

TEST_F(TextureLayerDiffTest, UnknownTextureDamageDamagesTheWholeLayer) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  MockLayerTree tree1;
  tree1.root()->Add(MakeTextureLayer(0));
  DiffLayerTree(tree1, MockLayerTree());

  texture->MarkNewFrameAvailable();
  texture->set_damage(std::nullopt);
  MockLayerTree tree2;
  tree2.root()->Add(MakeTextureLayer(0));
  auto damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerDiffTest, MipmappedTextureDamageDamagesTheWholeLayer) {
  auto texture = std::make_shared<MockTexture>(0);
  texture->IdentifyFrames();
  texture_registry()->RegisterTexture(texture);

  auto make_layer = [] {
    return std::make_shared<TextureLayer>(DlPoint(), DlSize(100, 100), 0, false,
                                          DlImageSampling::kMipmapLinear);
  };
  MockLayerTree tree1;
  tree1.root()->Add(make_layer());
  DiffLayerTree(tree1, MockLayerTree());

  texture->MarkNewFrameAvailable();
  texture->set_damage(Texture::Damage{
      .frame_size = DlISize(100, 100),
      .rect = DlIRect::MakeLTRB(10, 10, 20, 20),
  });
  MockLayerTree tree2;
  tree2.root()->Add(make_layer());
  auto damage = DiffLayerTree(tree2, tree1);
  EXPECT_EQ(damage.frame_damage, DlIRect::MakeLTRB(0, 0, 100, 100));
}

TEST_F(TextureLayerTest, OpacityInheritance) {
  const DlPoint layer_offset = DlPoint();
  const DlSize layer_size = DlSize(8.0f, 8.0f);
  const DlRect layer_bounds = DlRect::MakeOriginSize(layer_offset, layer_size);
  const int64_t texture_id = 0;
  const auto texture_image = MockTexture::MakeTestTexture(20, 20, 5);
  auto mock_texture = std::make_shared<MockTexture>(texture_id, texture_image);
  uint8_t alpha = 0x7f;
  auto texture_layer = std::make_shared<TextureLayer>(
      layer_offset, layer_size, texture_id, false, DlImageSampling::kLinear);
  auto layer = std::make_shared<OpacityLayer>(alpha, DlPoint());
  layer->Add(texture_layer);

  // Ensure the texture is located by the Layer.
  PrerollContext* context = preroll_context();
  context->texture_registry->RegisterTexture(mock_texture);

  // The texture layer always reports opacity compatibility.
  texture_layer->Preroll(context);
  EXPECT_EQ(context->renderable_state_flags,
            LayerStateStack::kCallerCanApplyOpacity);

  // Reset has_texture_layer since it is not supposed to be sent as we
  // descend a tree in Preroll, but it was set by the previous test.
  context->has_texture_layer = false;
  layer->Preroll(context);
  EXPECT_EQ(context->renderable_state_flags,
            LayerStateStack::kCallerCanApplyOpacity);

  DlPaint texture_paint;
  texture_paint.setAntiAlias(false);
  texture_paint.setAlpha(alpha);

  layer->Paint(display_list_paint_context());
  DisplayListBuilder expected_builder;
  /* (Opacity)layer::Paint */ {
    expected_builder.Save();
    {
      /* texture_layer::Paint */ {
        expected_builder.DrawImageRect(texture_image, layer_bounds,
                                       DlImageSampling::kLinear,
                                       &texture_paint);
      }
    }
    expected_builder.Restore();
  }
  EXPECT_TRUE(DisplayListsEQ_Verbose(display_list(), expected_builder.Build()));
}

}  // namespace testing
}  // namespace flutter
