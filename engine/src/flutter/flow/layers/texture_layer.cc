// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/flow/layers/texture_layer.h"

#include "flutter/common/graphics/texture.h"

namespace flutter {

TextureLayer::TextureLayer(const DlPoint& offset,
                           const DlSize& size,
                           int64_t texture_id,
                           bool freeze,
                           DlImageSampling sampling)
    : offset_(offset),
      size_(size),
      texture_id_(texture_id),
      freeze_(freeze),
      sampling_(sampling) {}

void TextureLayer::Diff(DiffContext* context, const Layer* old_layer) {
  DiffContext::AutoSubtreeRestore subtree(context);
  if (!context->IsSubtreeDirty()) {
    FML_DCHECK(old_layer);
    auto prev = old_layer->as_texture_layer();
    // A texture that identifies its frames is only repainted when it presents
    // a new one, and only where that frame changed when the texture knows;
    // any other texture may change on every paint.
    if (prev->offset_ != offset_ || prev->size_ != size_ ||
        prev->texture_id_ != texture_id_ || prev->freeze_ != freeze_ ||
        prev->sampling_ != sampling_) {
      context->MarkSubtreeDirty(context->GetOldLayerPaintRegion(prev));
    } else if (!context->IsOldLayerTextureFrameCurrent(prev, texture_id_)) {
      std::optional<DlRect> damage = MapTextureDamage(
          context->GetOldLayerTextureDamage(prev, texture_id_));
      if (damage.has_value()) {
        context->AddLayerDamage(damage.value());
      } else {
        context->MarkSubtreeDirty(context->GetOldLayerPaintRegion(prev));
      }
    }
  }

  // Make sure DiffContext knows there is a TextureLayer in this subtree.
  // This prevents ContainerLayer from skipping TextureLayer diffing when
  // TextureLayer is inside retained layer.
  // See ContainerLayer::DiffChildren
  // https://github.com/flutter/flutter/issues/92925
  context->MarkSubtreeHasTextureLayer();
  context->AddLayerBounds(DlRect::MakeOriginSize(offset_, size_));
  context->SetLayerPaintRegion(this, context->CurrentSubtreeRegion());
  context->SetLayerTextureFrame(this, texture_id_);
}

std::optional<DlRect> TextureLayer::MapTextureDamage(
    const std::optional<Texture::Damage>& damage) const {
  if (!damage.has_value() || damage->frame_size.IsEmpty()) {
    return std::nullopt;
  }
  if (damage->rect.IsEmpty()) {
    return DlRect();
  }
  // A changed pixel also changes what is sampled around it.
  int32_t margin;
  switch (sampling_) {
    case DlImageSampling::kNearestNeighbor:
    case DlImageSampling::kLinear:
      margin = 1;
      break;
    case DlImageSampling::kCubic:
      margin = 2;
      break;
    case DlImageSampling::kMipmapLinear:
      // A mipmap level averages ever larger areas of the texture.
      return std::nullopt;
  }
  DlIRect frame_bounds = DlIRect::MakeSize(damage->frame_size);
  DlIRect rect =
      damage->rect.Expand(margin, margin).IntersectionOrEmpty(frame_bounds);
  // The whole frame is stretched over the layer bounds.
  DlScalar scale_x = size_.width / damage->frame_size.width;
  DlScalar scale_y = size_.height / damage->frame_size.height;
  return DlRect::MakeLTRB(offset_.x + rect.GetLeft() * scale_x,
                          offset_.y + rect.GetTop() * scale_y,
                          offset_.x + rect.GetRight() * scale_x,
                          offset_.y + rect.GetBottom() * scale_y);
}

void TextureLayer::Preroll(PrerollContext* context) {
  set_paint_bounds(DlRect::MakeOriginSize(offset_, size_));
  context->has_texture_layer = true;
  context->renderable_state_flags = LayerStateStack::kCallerCanApplyOpacity;
}

void TextureLayer::Paint(PaintContext& context) const {
  FML_DCHECK(needs_painting(context));

  std::shared_ptr<Texture> texture =
      context.texture_registry
          ? context.texture_registry->GetTexture(texture_id_)
          : nullptr;
  if (!texture) {
    TRACE_EVENT_INSTANT0("flutter", "null texture");
    return;
  }
  DlPaint paint;
  // Set AA to false to preserve historical behavior. See
  // https://github.com/flutter/flutter/pull/193939
  paint.setAntiAlias(false);
  Texture::PaintContext ctx{
      .canvas = context.canvas,
      .gr_context = context.gr_context,
      .aiks_context = context.aiks_context,
      .paint = context.state_stack.fill(paint),
  };
  texture->Paint(ctx, paint_bounds(), freeze_, sampling_);
}

}  // namespace flutter
