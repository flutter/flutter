// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/typographer/backends/skia/typographer_context_skia.h"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <numeric>
#include <string>
#include <utility>
#include <vector>

#include "flutter/fml/logging.h"
#include "flutter/fml/trace_event.h"
#include "fml/closure.h"

#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
#include "impeller/core/buffer_view.h"
#include "impeller/core/formats.h"
#include "impeller/core/host_buffer.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/geometry/rect.h"
#include "impeller/geometry/size.h"
#include "impeller/renderer/command_buffer.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/renderer/render_target.h"
#include "impeller/typographer/backends/skia/typeface_skia.h"
#include "impeller/typographer/font_glyph_pair.h"
#include "impeller/typographer/glyph.h"
#include "impeller/typographer/glyph_atlas.h"
#include "impeller/typographer/rectangle_packer.h"
#include "impeller/typographer/typographer_context.h"

#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "third_party/skia/include/core/SkBlendMode.h"
#include "third_party/skia/include/core/SkCanvas.h"
#include "third_party/skia/include/core/SkColor.h"
#include "third_party/skia/include/core/SkFont.h"
#include "third_party/skia/include/core/SkMatrix.h"
#include "third_party/skia/include/core/SkPaint.h"
#include "third_party/skia/include/core/SkSize.h"
#include "third_party/skia/include/core/SkSurface.h"
#include "third_party/skia/include/core/SkSurfaceProps.h"
#include "third_party/skia/src/core/SkGlyph.h"       // nogncheck
#include "third_party/skia/src/core/SkStrikeSpec.h"  // nogncheck

namespace impeller {

constexpr auto kPadding = 2;

namespace {
SkPaint::Cap ToSkiaCap(Cap cap) {
  switch (cap) {
    case Cap::kButt:
      return SkPaint::Cap::kButt_Cap;
    case Cap::kRound:
      return SkPaint::Cap::kRound_Cap;
    case Cap::kSquare:
      return SkPaint::Cap::kSquare_Cap;
  }
  FML_UNREACHABLE();
}

SkPaint::Join ToSkiaJoin(Join join) {
  switch (join) {
    case Join::kMiter:
      return SkPaint::Join::kMiter_Join;
    case Join::kRound:
      return SkPaint::Join::kRound_Join;
    case Join::kBevel:
      return SkPaint::Join::kBevel_Join;
  }
  FML_UNREACHABLE();
}

bool HasLightGlyphs(const GlyphAtlas& atlas,
                    const std::vector<FontGlyphPair>& new_pairs,
                    size_t start_index,
                    size_t end_index) {
  if (atlas.GetType() != GlyphAtlas::Type::kAlphaBitmap) {
    return false;
  }
  for (size_t i = start_index; i < end_index; i++) {
    if (new_pairs[i].glyph.properties.tone_or_color ==
        GlyphProperties::kLightTone) {
      return true;
    }
  }
  return false;
}

// Create an A8 bitmap from an color bitmap.
absl::StatusOr<SkBitmap> ToA8Bitmap(const SkBitmap& src) {
  FML_DCHECK(src.colorType() == kRGBA_8888_SkColorType);

  SkBitmap a8_bitmap;
  a8_bitmap.setInfo(SkImageInfo::MakeA8(src.width(), src.height()));
  if (!a8_bitmap.tryAllocPixels()) {
    return absl::Status(absl::StatusCode::kResourceExhausted,
                        "Failed to allocate pixels for A8 bitmap");
  }
  if (!src.readPixels(a8_bitmap.pixmap())) {
    return absl::Status(absl::StatusCode::kInternal,
                        "Failed to read pixels into A8 bitmap");
  }
  return a8_bitmap;
}

}  // namespace

std::shared_ptr<TypographerContext> TypographerContextSkia::Make() {
  return std::make_shared<TypographerContextSkia>();
}

TypographerContextSkia::TypographerContextSkia() = default;

TypographerContextSkia::~TypographerContextSkia() = default;

std::shared_ptr<GlyphAtlasContext>
TypographerContextSkia::CreateGlyphAtlasContext(GlyphAtlas::Type type) const {
  return std::make_shared<GlyphAtlasContext>(type);
}

SkImageInfo TypographerContextSkia::GetImageInfo(const GlyphAtlas& atlas,
                                                 Size size,
                                                 bool support_light_glyphs) {
  SkISize skia_size = {static_cast<int32_t>(size.width),
                       static_cast<int32_t>(size.height)};

  switch (atlas.GetType()) {
    case GlyphAtlas::Type::kAlphaBitmap:
      return support_light_glyphs
                 ? SkImageInfo::Make(skia_size, kRGBA_8888_SkColorType,
                                     kPremul_SkAlphaType)
                 : SkImageInfo::MakeA8(skia_size);
    case GlyphAtlas::Type::kColorBitmap:
      return SkImageInfo::Make(skia_size, kRGBA_8888_SkColorType,
                               kPremul_SkAlphaType);
  }
  FML_UNREACHABLE();
}

/// Append as many glyphs to the texture as will fit, and return the first index
/// of [extra_pairs] that did not fit.
static size_t AppendToExistingAtlas(
    const std::shared_ptr<GlyphAtlas>& atlas,
    const std::vector<FontGlyphPair>& extra_pairs,
    std::vector<Rect>& glyph_positions,
    const std::vector<Rect>& glyph_sizes,
    ISize atlas_size,
    int64_t height_adjustment,
    const std::shared_ptr<RectanglePacker>& rect_packer) {
  TRACE_EVENT0("impeller", __FUNCTION__);
  if (!rect_packer || atlas_size.IsEmpty()) {
    return 0;
  }

  for (size_t i = 0; i < extra_pairs.size(); i++) {
    ISize glyph_size = ISize::Ceil(glyph_sizes[i].GetSize());
    IPoint16 location_in_atlas{};
    if (!rect_packer->AddRect(glyph_size.width + kPadding,   //
                              glyph_size.height + kPadding,  //
                              &location_in_atlas             //
                              )) {
      return i;
    }
    // Position the glyph in the center of the 1px padding.
    glyph_positions.push_back(Rect::MakeXYWH(
        location_in_atlas.x() + 1,                      //
        location_in_atlas.y() + height_adjustment + 1,  //
        glyph_size.width,                               //
        glyph_size.height                               //
        ));
  }

  return extra_pairs.size();
}

static size_t PairsFitInAtlasOfSize(
    const std::vector<FontGlyphPair>& pairs,
    const ISize& atlas_size,
    std::vector<Rect>& glyph_positions,
    const std::vector<Rect>& glyph_sizes,
    int64_t height_adjustment,
    const std::shared_ptr<RectanglePacker>& rect_packer,
    size_t start_index) {
  FML_DCHECK(!atlas_size.IsEmpty());

  for (size_t i = start_index; i < pairs.size(); i++) {
    ISize glyph_size = ISize::Ceil(glyph_sizes[i].GetSize());
    IPoint16 location_in_atlas{};
    if (!rect_packer->AddRect(glyph_size.width + kPadding,   //
                              glyph_size.height + kPadding,  //
                              &location_in_atlas             //
                              )) {
      return i;
    }
    glyph_positions.push_back(Rect::MakeXYWH(
        location_in_atlas.x() + 1,                      //
        location_in_atlas.y() + height_adjustment + 1,  //
        glyph_size.width,                               //
        glyph_size.height                               //
        ));
  }

  return pairs.size();
}

/// @brief Find the smallest atlas size that fits `extra_pairs` starting at
///        `glyph_index_start`, and pack them into a new rect packer that is
///        stored in `atlas_context`.
///
/// @return The size of the atlas, or an error if the glyphs don't fit in an
///         atlas of `max_texture_height`.
static absl::StatusOr<ISize> ComputeNextAtlasSize(
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    const std::vector<FontGlyphPair>& extra_pairs,
    std::vector<Rect>& glyph_positions,
    const std::vector<Rect>& glyph_sizes,
    size_t glyph_index_start,
    int64_t max_texture_height) {
  // Because we can't grow the skyline packer horizontally, pick a reasonable
  // large width for all atlases.
  static constexpr int64_t kAtlasWidth = 4096;
  static constexpr int64_t kMinAtlasHeight = 1024;

  ISize current_size = ISize(kAtlasWidth, kMinAtlasHeight);
  if (atlas_context->GetAtlasSize().height > current_size.height) {
    current_size.height = atlas_context->GetAtlasSize().height * 2;
  }

  auto height_adjustment = atlas_context->GetAtlasSize().height;
  while (current_size.height <= max_texture_height) {
    std::shared_ptr<RectanglePacker> rect_packer;
    if (atlas_context->GetRectPacker() || glyph_index_start) {
      rect_packer = RectanglePacker::Factory(
          kAtlasWidth,
          current_size.height - atlas_context->GetAtlasSize().height);
    } else {
      rect_packer = RectanglePacker::Factory(kAtlasWidth, current_size.height);
    }
    glyph_positions.erase(glyph_positions.begin() + glyph_index_start,
                          glyph_positions.end());
    atlas_context->UpdateRectPacker(rect_packer);
    auto next_index = PairsFitInAtlasOfSize(
        extra_pairs, current_size, glyph_positions, glyph_sizes,
        height_adjustment, rect_packer, glyph_index_start);
    if (next_index == extra_pairs.size()) {
      return current_size;
    }
    current_size = ISize(current_size.width, current_size.height * 2);
  }
  return absl::ResourceExhaustedError(
      "Glyphs don't fit in an atlas of the maximum height " +
      std::to_string(max_texture_height));
}

/// Replaces the atlas in |atlas_context| with an empty one.
///
/// Used when glyph positions have been recorded in an atlas whose pixels could
/// not be uploaded, so that later frames don't sample those glyphs from
/// uninitialized texture memory.
static void ResetAtlasContext(
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    GlyphAtlas::Type type,
    size_t generation) {
  atlas_context->UpdateRectPacker(nullptr);
  atlas_context->UpdateGlyphAtlas(
      std::make_shared<GlyphAtlas>(type, /*initial_generation=*/generation),
      /*size=*/{0, 0}, /*height_adjustment=*/0);
}

static Point SubpixelPositionToPoint(SubpixelPosition pos) {
  return Point((pos & 0xff) / 4.f, (pos >> 2 & 0xff) / 4.f);
}

static void DrawGlyph(SkCanvas* canvas,
                      const SkPoint position,
                      const ScaledFont& scaled_font,
                      const SubpixelGlyph& glyph,
                      const Rect& scaled_bounds,
                      const GlyphProperties& prop) {
  const auto& metrics = scaled_font.font.GetMetrics();
  SkGlyphID glyph_id = glyph.glyph.index;

  const Scalar scale = static_cast<Scalar>(scaled_font.scale);
  const bool is_color_bitmap = glyph.glyph.type == Glyph::Type::kBitmap;

  SkFont sk_font(
      TypefaceSkia::Cast(*scaled_font.font.GetTypeface()).GetSkiaTypeface(),
      metrics.point_size, metrics.scaleX, metrics.skewX);
  sk_font.setEdging(SkFont::Edging::kAntiAlias);
  sk_font.setHinting(SkFontHinting::kSlight);
  sk_font.setEmbolden(metrics.embolden);
  sk_font.setSubpixel(true);
  // Preserve the logical point size for color bitmap glyphs and apply the
  // device scale via the canvas matrix instead. Platform scalers such as
  // CoreText apply optical sizing based on the logical point size (e.g.
  // Apple Color Emoji below 24pt), which is lost if the scale is baked into
  // the font size.
  if (!is_color_bitmap) {
    sk_font.setSize(sk_font.getSize() * scale);
  }

  SkColor glyph_color;
  if (prop.tone_or_color == GlyphProperties::kDarkTone) {
    glyph_color = SK_ColorBLACK;
  } else if (prop.tone_or_color == GlyphProperties::kLightTone) {
    glyph_color = SK_ColorWHITE;
  } else {
    FML_DCHECK(std::holds_alternative<Color>(prop.tone_or_color));
    glyph_color = std::get<Color>(prop.tone_or_color).ToARGB();
  }

  SkPaint glyph_paint;
  glyph_paint.setColor(glyph_color);
  glyph_paint.setBlendMode(SkBlendMode::kSrc);
  if (prop.stroke.has_value()) {
    auto stroke = prop.stroke;
    glyph_paint.setStroke(true);
    glyph_paint.setStrokeWidth(is_color_bitmap ? stroke->width
                                               : stroke->width * scale);
    glyph_paint.setStrokeCap(ToSkiaCap(stroke->cap));
    glyph_paint.setStrokeJoin(ToSkiaJoin(stroke->join));
    glyph_paint.setStrokeMiter(stroke->miter_limit);
  }
  canvas->save();
  Point subpixel_offset = SubpixelPositionToPoint(glyph.subpixel_offset);
  if (is_color_bitmap) {
    canvas->translate(
        position.x() - scaled_bounds.GetLeft() + subpixel_offset.x,
        position.y() - scaled_bounds.GetTop() + subpixel_offset.y);
    canvas->scale(scale, scale);
    SkPoint zero = SkPoint::Make(0, 0);
    canvas->drawGlyphs({&glyph_id, 1u},  // glyphs
                       {&zero, 1u},      // positions
                       zero,             // origin
                       sk_font,          // font
                       glyph_paint       // paint
    );
  } else {
    canvas->translate(subpixel_offset.x, subpixel_offset.y);
    // Draw a single glyph in the bounds
    canvas->drawGlyphs({&glyph_id, 1u},  // glyphs
                       {&position, 1u},  // positions
                       SkPoint::Make(-scaled_bounds.GetLeft(),
                                     -scaled_bounds.GetTop()),  // origin
                       sk_font,                                 // font
                       glyph_paint                              // paint
    );
  }
  canvas->restore();
}

/// @brief Batch render to a single surface.
///
/// This is only safe for use when updating a fresh texture.
///
/// @return OK if the upload was encoded successfully. Otherwise, glyphs may
///         have positions in `atlas` but no pixels in `texture`.
static absl::Status BulkUpdateAtlasBitmap(
    const GlyphAtlas& atlas,
    std::shared_ptr<BlitPass>& blit_pass,
    HostBuffer& data_host_buffer,
    const std::shared_ptr<Texture>& texture,
    const std::vector<FontGlyphPair>& new_pairs,
    size_t start_index,
    size_t end_index) {
  TRACE_EVENT0("impeller", __FUNCTION__);

  bool has_light_glyphs =
      HasLightGlyphs(atlas, new_pairs, start_index, end_index);

  SkBitmap bitmap;
  bitmap.setInfo(TypographerContextSkia::GetImageInfo(
      atlas, Size(texture->GetSize()), has_light_glyphs));
  if (!bitmap.tryAllocPixels()) {
    return absl::ResourceExhaustedError(
        "Failed to allocate pixels for glyph atlas bitmap");
  }

  auto surface = SkSurfaces::WrapPixels(bitmap.pixmap());
  if (!surface) {
    return absl::InternalError("Failed to create surface for glyph atlas");
  }
  auto canvas = surface->getCanvas();
  if (!canvas) {
    return absl::InternalError("Failed to get canvas for glyph atlas");
  }

  for (size_t i = start_index; i < end_index; i++) {
    const FontGlyphPair& pair = new_pairs[i];
    auto data = atlas.FindFontGlyphBounds(pair);
    if (!data.has_value()) {
      continue;
    }
    auto [pos, bounds, placeholder] = data.value();
    FML_DCHECK(!placeholder);
    Size size = pos.GetSize();
    if (size.IsEmpty()) {
      continue;
    }

    DrawGlyph(canvas, SkPoint::Make(pos.GetLeft(), pos.GetTop()),
              pair.scaled_font, pair.glyph, bounds, pair.glyph.properties);
  }

  if (has_light_glyphs) {
    absl::StatusOr<SkBitmap> a8_bitmap = ToA8Bitmap(bitmap);
    if (!a8_bitmap.ok()) {
      return a8_bitmap.status();
    }
    bitmap = std::move(a8_bitmap).value();
  }

  // Writing to a malloc'd buffer and then copying to the staging buffers
  // benchmarks as substantially faster on a number of Android devices.
  BufferView buffer_view = data_host_buffer.Emplace(
      bitmap.getAddr(0, 0),
      texture->GetSize().Area() *
          BytesPerPixelForPixelFormat(
              atlas.GetTexture()->GetTextureDescriptor().format),
      data_host_buffer.GetMinimumUniformAlignment());

  if (!blit_pass->AddCopy(std::move(buffer_view),  //
                          texture,                 //
                          IRect::MakeXYWH(0, 0, texture->GetSize().width,
                                          texture->GetSize().height))) {
    return absl::InternalError("Failed to encode glyph atlas upload");
  }
  return absl::OkStatus();
}

/// @brief Render glyphs individually and upload them into an existing texture.
///
/// Each glyph in `new_pairs[start_index, end_index)` is drawn into its own
/// bitmap, padded by 1px on each side, and copied into `texture` at the
/// position already recorded for it in `atlas`. Glyphs without a recorded
/// position or with empty bounds are skipped. Unlike BulkUpdateAtlasBitmap,
/// this leaves the rest of the texture untouched, so it is safe to use for
/// appending glyphs to an atlas that already contains glyphs.
///
/// @param[in] atlas            The atlas holding the glyph positions.
/// @param[in] blit_pass        The blit pass the uploads are encoded into.
/// @param[in] data_host_buffer The host buffer used to stage the glyph pixels.
/// @param[in] texture          The atlas texture to upload into.
/// @param[in] new_pairs        The glyphs to render.
/// @param[in] start_index      The index of the first glyph to render.
/// @param[in] end_index        One past the index of the last glyph to render.
///
/// @return OK if all of the uploads were encoded successfully. Otherwise, some
///         glyphs may have positions in `atlas` but no pixels in `texture`.
static absl::Status UpdateAtlasBitmap(
    const GlyphAtlas& atlas,
    std::shared_ptr<BlitPass>& blit_pass,
    HostBuffer& data_host_buffer,
    const std::shared_ptr<Texture>& texture,
    const std::vector<FontGlyphPair>& new_pairs,
    size_t start_index,
    size_t end_index) {
  TRACE_EVENT0("impeller", __FUNCTION__);

  for (size_t i = start_index; i < end_index; i++) {
    const FontGlyphPair& pair = new_pairs[i];
    auto data = atlas.FindFontGlyphBounds(pair);
    if (!data.has_value()) {
      continue;
    }
    auto [pos, bounds, placeholder] = data.value();
    FML_DCHECK(!placeholder);

    Size size = pos.GetSize();
    if (size.IsEmpty()) {
      continue;
    }
    // The uploaded bitmap is expanded by 1px of padding
    // on each side.
    size.width += 2;
    size.height += 2;

    SkBitmap bitmap;
    bool is_light_glyph =
        pair.glyph.properties.tone_or_color == GlyphProperties::kLightTone;

    bitmap.setInfo(
        TypographerContextSkia::GetImageInfo(atlas, size, is_light_glyph));
    if (!bitmap.tryAllocPixels()) {
      return absl::ResourceExhaustedError(
          "Failed to allocate pixels for glyph bitmap");
    }

    auto surface = SkSurfaces::WrapPixels(bitmap.pixmap());
    if (!surface) {
      return absl::InternalError("Failed to create surface for glyph bitmap");
    }
    auto canvas = surface->getCanvas();
    if (!canvas) {
      return absl::InternalError("Failed to get canvas for glyph bitmap");
    }

    DrawGlyph(canvas, SkPoint::Make(1, 1), pair.scaled_font, pair.glyph, bounds,
              pair.glyph.properties);

    if (is_light_glyph) {
      absl::StatusOr<SkBitmap> a8_bitmap = ToA8Bitmap(bitmap);
      if (!a8_bitmap.ok()) {
        return a8_bitmap.status();
      }
      bitmap = std::move(a8_bitmap).value();
    }

    // Writing to a malloc'd buffer and then copying to the staging buffers
    // benchmarks as substantially faster on a number of Android devices.
    BufferView buffer_view = data_host_buffer.Emplace(
        bitmap.getAddr(0, 0),
        size.Area() * BytesPerPixelForPixelFormat(
                          atlas.GetTexture()->GetTextureDescriptor().format),
        data_host_buffer.GetMinimumUniformAlignment());

    // convert_to_read is set to false so that the texture remains in a transfer
    // dst layout until we finish writing to it below. This only has an impact
    // on Vulkan where we are responsible for managing image layouts.
    if (!blit_pass->AddCopy(std::move(buffer_view),  //
                            texture,                 //
                            IRect::MakeXYWH(pos.GetLeft() - 1, pos.GetTop() - 1,
                                            size.width, size.height),  //
                            /*label=*/"",                              //
                            /*mip_level=*/0,                           //
                            /*slice=*/0,                               //
                            /*convert_to_read=*/false                  //
                            )) {
      return absl::InternalError("Failed to encode glyph upload");
    }
  }
  if (!blit_pass->ConvertTextureToShaderRead(texture)) {
    return absl::InternalError(
        "Failed to transition glyph atlas texture to shader read");
  }
  return absl::OkStatus();
}

static Rect ComputeGlyphSize(const SkFont& font,
                             const SubpixelGlyph& glyph,
                             Scalar scale) {
  SkRect scaled_bounds;
  SkPaint glyph_paint;
  const bool is_color_bitmap = glyph.glyph.type == Glyph::Type::kBitmap;
  if (glyph.properties.stroke.has_value()) {
    glyph_paint.setStroke(true);
    glyph_paint.setStrokeWidth(
        is_color_bitmap ? glyph.properties.stroke->width
                        : glyph.properties.stroke->width * scale);
    glyph_paint.setStrokeCap(ToSkiaCap(glyph.properties.stroke->cap));
    glyph_paint.setStrokeJoin(ToSkiaJoin(glyph.properties.stroke->join));
    glyph_paint.setStrokeMiter(glyph.properties.stroke->miter_limit);
  }
  if (is_color_bitmap) {
    // Keep the logical point size on the font and pass the scale through the
    // device matrix so platform scalers (e.g. CoreText for sbix color fonts)
    // compute optical-size bounds matching DrawGlyph.
    SkStrikeSpec strike_spec = SkStrikeSpec::MakeMask(
        font, glyph_paint, SkSurfaceProps(),
        SkScalerContextFlags::kFakeGammaAndBoostContrast,
        SkMatrix::Scale(scale, scale));
    SkBulkGlyphMetrics metrics{strike_spec};
    const SkGlyph* sk_glyph = metrics.glyph(glyph.glyph.index);
    scaled_bounds = sk_glyph ? sk_glyph->rect() : SkRect::MakeEmpty();
  } else {
    // Rather than computing the bounds at the requested point size and
    // scaling up the bounds, we scale up the font size and request the
    // bounds. This seems to give more accurate bounds information.
    SkFont scaled_font = font;
    scaled_font.setSize(font.getSize() * scale);
    // Get bounds for a single glyph
    scaled_font.getBounds({&glyph.glyph.index, 1}, {&scaled_bounds, 1},
                          &glyph_paint);
  }

  // Expand the bounds of glyphs at subpixel offsets by 2 in the x direction.
  Scalar adjustment = 0.0;
  if (glyph.subpixel_offset != SubpixelPosition::kSubpixel00) {
    adjustment = 1.0;
  }
  return Rect::MakeLTRB(scaled_bounds.fLeft - adjustment, scaled_bounds.fTop,
                        scaled_bounds.fRight + adjustment,
                        scaled_bounds.fBottom);
};

std::pair<std::vector<FontGlyphPair>, std::vector<Rect>>
TypographerContextSkia::CollectNewGlyphs(
    const std::shared_ptr<GlyphAtlas>& atlas,
    const std::vector<RenderableText>& renderable_texts) {
  std::vector<FontGlyphPair> new_glyphs;
  std::vector<Rect> glyph_sizes;
  for (const auto& frame : renderable_texts) {
    Rational rounded_scale = TextFrame::RoundScaledFontSize(
        frame.origin_transform.GetMaxBasisLengthXY());
    for (const auto& run : frame.text_frame->GetRuns()) {
      auto metrics = run.GetFont().GetMetrics();

      ScaledFont scaled_font{.font = run.GetFont(), .scale = rounded_scale};

      FontGlyphAtlas* font_glyph_atlas =
          atlas->GetOrCreateFontGlyphAtlas(scaled_font);
      FML_DCHECK(!!font_glyph_atlas);

      SkFont sk_font(
          TypefaceSkia::Cast(*scaled_font.font.GetTypeface()).GetSkiaTypeface(),
          metrics.point_size, metrics.scaleX, metrics.skewX);
      sk_font.setEdging(SkFont::Edging::kAntiAlias);
      sk_font.setHinting(SkFontHinting::kSlight);
      sk_font.setEmbolden(metrics.embolden);
      sk_font.setSubpixel(true);

      for (const auto& glyph_position : run.GetGlyphPositions()) {
        SubpixelPosition subpixel = TextFrame::ComputeSubpixelPosition(
            glyph_position, scaled_font.font.GetAxisAlignment(),
            frame.origin_transform);
        SubpixelGlyph subpixel_glyph(glyph_position.glyph, subpixel,
                                     frame.properties);
        const auto& font_glyph_bounds =
            font_glyph_atlas->FindGlyphBounds(subpixel_glyph);

        if (!font_glyph_bounds.has_value()) {
          new_glyphs.push_back(FontGlyphPair{scaled_font, subpixel_glyph});
          auto glyph_bounds = ComputeGlyphSize(
              sk_font, subpixel_glyph, static_cast<Scalar>(scaled_font.scale));
          glyph_sizes.push_back(glyph_bounds);

          auto frame_bounds = FrameBounds{
              Rect::MakeLTRB(0, 0, 0, 0),  //
              glyph_bounds,                //
              /*placeholder=*/true         //
          };

          font_glyph_atlas->AppendGlyph(subpixel_glyph, frame_bounds);
        }
      }
    }
  }
  return {std::move(new_glyphs), std::move(glyph_sizes)};
}

std::shared_ptr<GlyphAtlas> TypographerContextSkia::CreateGlyphAtlas(
    Context& context,
    GlyphAtlas::Type type,
    HostBuffer& data_host_buffer,
    const std::shared_ptr<GlyphAtlasContext>& atlas_context,
    const std::vector<RenderableText>& renderable_texts) const {
  TRACE_EVENT0("impeller", __FUNCTION__);
  if (!IsValid()) {
    return nullptr;
  }
  std::shared_ptr<GlyphAtlas> last_atlas = atlas_context->GetGlyphAtlas();
  FML_DCHECK(last_atlas->GetType() == type);

  if (renderable_texts.empty()) {
    return last_atlas;
  }

  // ---------------------------------------------------------------------------
  // Step 1: Determine if the atlas type and font glyph pairs are compatible
  //         with the current atlas and reuse if possible. For each new font and
  //         glyph pair, compute the glyph size at scale.
  // ---------------------------------------------------------------------------
  auto [new_glyphs, glyph_sizes] =
      CollectNewGlyphs(last_atlas, renderable_texts);
  if (new_glyphs.size() == 0) {
    return last_atlas;
  }

  // ---------------------------------------------------------------------------
  // Step 2: Determine if the additional missing glyphs can be appended to the
  //         existing bitmap without recreating the atlas.
  // ---------------------------------------------------------------------------
  std::vector<Rect> glyph_positions;
  glyph_positions.reserve(new_glyphs.size());
  size_t first_missing_index = 0;

  if (last_atlas->GetTexture()) {
    // Append all glyphs that fit into the current atlas.
    first_missing_index = AppendToExistingAtlas(
        last_atlas, new_glyphs, glyph_positions, glyph_sizes,
        atlas_context->GetAtlasSize(), atlas_context->GetHeightAdjustment(),
        atlas_context->GetRectPacker());

    // ---------------------------------------------------------------------------
    // Step 3a: Record the positions in the glyph atlas of the newly added
    //          glyphs.
    // ---------------------------------------------------------------------------
    for (size_t i = 0; i < first_missing_index; i++) {
      last_atlas->AddTypefaceGlyphPositionAndBounds(
          new_glyphs[i], glyph_positions[i], glyph_sizes[i]);
    }

    std::shared_ptr<CommandBuffer> cmd_buffer = context.CreateCommandBuffer();
    std::shared_ptr<BlitPass> blit_pass = cmd_buffer->CreateBlitPass();

    fml::ScopedCleanupClosure closure([&]() {
      blit_pass->EncodeCommands();
      if (!context.EnqueueCommandBuffer(std::move(cmd_buffer))) {
        VALIDATION_LOG << "Failed to submit glyph atlas command buffer";
      }
    });

    // ---------------------------------------------------------------------------
    // Step 4a: Draw new font-glyph pairs into the a host buffer and encode
    // the uploads into the blit pass.
    // ---------------------------------------------------------------------------
    absl::Status status = UpdateAtlasBitmap(
        *last_atlas, blit_pass, data_host_buffer, last_atlas->GetTexture(),
        new_glyphs, 0, first_missing_index);
    if (!status.ok()) {
      VALIDATION_LOG << "Failed to update glyph atlas: " << status.message();
      ResetAtlasContext(atlas_context, type,
                        last_atlas->GetAtlasGeneration() + 1);
      return nullptr;
    }

    // If all glyphs fit, just return the old atlas.
    if (first_missing_index == new_glyphs.size()) {
      return last_atlas;
    }
  }

  // Growing the atlas below can fail. When it does, the atlas context is
  // restored to this state so that it keeps describing the texture of
  // |last_atlas|, which is still valid. Otherwise later frames would place new
  // glyphs on top of existing glyphs or outside of the texture. The glyphs
  // that couldn't be added are removed so that they are tried again on the
  // next frame instead of being skipped as placeholders.
  const ISize last_atlas_size = atlas_context->GetAtlasSize();
  const int64_t last_height_adjustment = atlas_context->GetHeightAdjustment();
  const std::shared_ptr<RectanglePacker> last_rect_packer =
      atlas_context->GetRectPacker();
  auto restore_atlas_context = [&]() {
    last_atlas->RemovePlaceholderGlyphs();
    atlas_context->UpdateRectPacker(last_rect_packer);
    atlas_context->UpdateGlyphAtlas(last_atlas, last_atlas_size,
                                    last_height_adjustment);
  };

  int64_t height_adjustment = atlas_context->GetAtlasSize().height;
  const int64_t max_texture_height =
      context.GetResourceAllocator()->GetMaxTextureSizeSupported().height;

  // IF the current atlas size is as big as it can get, then "GC" and create an
  // atlas with only the required glyphs. OpenGLES cannot reliably perform the
  // blit required here, as 1) it requires attaching textures as read and write
  // framebuffers which has substantially smaller size limits that max textures
  // and 2) is missing a GLES 2.0 implementation and cap check.
  bool blit_old_atlas = true;
  std::shared_ptr<GlyphAtlas> new_atlas = last_atlas;
  if (atlas_context->GetAtlasSize().height >= max_texture_height ||
      context.GetBackendType() == Context::BackendType::kOpenGLES) {
    blit_old_atlas = false;
    new_atlas = std::make_shared<GlyphAtlas>(
        type, /*initial_generation=*/last_atlas->GetAtlasGeneration() + 1);

    auto [update_glyphs, update_sizes] =
        CollectNewGlyphs(new_atlas, renderable_texts);
    new_glyphs = std::move(update_glyphs);
    glyph_sizes = std::move(update_sizes);

    glyph_positions.clear();
    glyph_positions.reserve(new_glyphs.size());
    first_missing_index = 0;

    height_adjustment = 0;
    atlas_context->UpdateRectPacker(nullptr);
    atlas_context->UpdateGlyphAtlas(new_atlas, /*size=*/{0, 0},
                                    /*height_adjustment=*/0);
  }

  // A new glyph atlas must be created.
  absl::StatusOr<ISize> next_atlas_size =
      ComputeNextAtlasSize(atlas_context,        //
                           new_glyphs,           //
                           glyph_positions,      //
                           glyph_sizes,          //
                           first_missing_index,  //
                           max_texture_height    //
      );
  if (!next_atlas_size.ok()) {
    FML_DLOG(INFO) << "Failed to grow glyph atlas: "
                   << next_atlas_size.status().message();
    // Keep rendering from the last atlas. Glyphs that couldn't be added are
    // skipped.
    restore_atlas_context();
    return last_atlas;
  }
  const ISize atlas_size = next_atlas_size.value();
  atlas_context->UpdateGlyphAtlas(new_atlas, atlas_size, height_adjustment);
  FML_DCHECK(new_glyphs.size() == glyph_positions.size());

  TextureDescriptor descriptor;
  switch (type) {
    case GlyphAtlas::Type::kAlphaBitmap:
      descriptor.format =
          context.GetCapabilities()->GetDefaultGlyphAtlasFormat();
      break;
    case GlyphAtlas::Type::kColorBitmap:
      descriptor.format = PixelFormat::kR8G8B8A8UNormInt;
      break;
  }
  descriptor.size = atlas_size;
  descriptor.storage_mode = StorageMode::kDevicePrivate;
  descriptor.usage = TextureUsage::kShaderRead;
  std::shared_ptr<Texture> new_texture =
      context.GetResourceAllocator()->CreateTexture(descriptor);
  if (!new_texture) {
    // Keep rendering from the last atlas. Glyphs that couldn't be added are
    // skipped.
    FML_DLOG(ERROR) << "Failed to allocate new glyph atlas.";
    restore_atlas_context();
    return last_atlas;
  }

  new_texture->SetLabel("GlyphAtlas");

  std::shared_ptr<CommandBuffer> cmd_buffer = context.CreateCommandBuffer();
  std::shared_ptr<BlitPass> blit_pass = cmd_buffer->CreateBlitPass();

  fml::ScopedCleanupClosure closure([&]() {
    blit_pass->EncodeCommands();
    if (!context.EnqueueCommandBuffer(std::move(cmd_buffer))) {
      VALIDATION_LOG << "Failed to submit glyph atlas command buffer";
    }
  });

  // Now append all remaining glyphs. This should never have any missing data...
  auto old_texture = new_atlas->GetTexture();
  new_atlas->SetTexture(std::move(new_texture));

  // ---------------------------------------------------------------------------
  // Step 3a: Record the positions in the glyph atlas of the newly added
  //          glyphs.
  // ---------------------------------------------------------------------------
  for (size_t i = first_missing_index; i < glyph_positions.size(); i++) {
    new_atlas->AddTypefaceGlyphPositionAndBounds(
        new_glyphs[i], glyph_positions[i], glyph_sizes[i]);
  }

  // ---------------------------------------------------------------------------
  // Step 4a: Draw new font-glyph pairs into the a host buffer and encode
  // the uploads into the blit pass.
  // ---------------------------------------------------------------------------
  absl::Status status = BulkUpdateAtlasBitmap(
      *new_atlas, blit_pass, data_host_buffer, new_atlas->GetTexture(),
      new_glyphs, first_missing_index, new_glyphs.size());
  if (!status.ok()) {
    FML_DLOG(ERROR) << "Failed to populate glyph atlas: " << status.message();
    // Glyph positions have already been recorded in |new_atlas|, which may be
    // |last_atlas|, so neither atlas can be used anymore.
    ResetAtlasContext(atlas_context, type, new_atlas->GetAtlasGeneration() + 1);
    return nullptr;
  }

  // Blit the old texture to the top left of the new atlas.
  if (blit_old_atlas && old_texture) {
    blit_pass->AddCopy(old_texture, new_atlas->GetTexture(),
                       IRect::MakeSize(new_atlas->GetTexture()->GetSize()),
                       {0, 0});
  }

  // ---------------------------------------------------------------------------
  // Step 8b: Record the texture in the glyph atlas.
  // ---------------------------------------------------------------------------

  return new_atlas;
}

}  // namespace impeller
