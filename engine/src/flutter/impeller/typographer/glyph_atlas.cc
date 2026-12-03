// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/typographer/glyph_atlas.h"

#include <numeric>
#include <utility>

#include "impeller/typographer/font_glyph_pair.h"
#include "impeller/typographer/text_frame.h"

namespace impeller {

GlyphAtlasContext::GlyphAtlasContext(GlyphAtlas::Type type)
    : atlas_(std::make_shared<GlyphAtlas>(type, /*initial_generation=*/0)),
      atlas_size_(ISize(0, 0)) {}

GlyphAtlasContext::~GlyphAtlasContext() {}

std::shared_ptr<GlyphAtlas> GlyphAtlasContext::GetGlyphAtlas() const {
  return atlas_;
}

const ISize& GlyphAtlasContext::GetAtlasSize() const {
  return atlas_size_;
}

int64_t GlyphAtlasContext::GetHeightAdjustment() const {
  return height_adjustment_;
}

std::shared_ptr<RectanglePacker> GlyphAtlasContext::GetRectPacker() const {
  return rect_packer_;
}

void GlyphAtlasContext::UpdateGlyphAtlas(std::shared_ptr<GlyphAtlas> atlas,
                                         ISize size,
                                         int64_t height_adjustment) {
  if (atlas_ != atlas) {
    verified_frames_.clear();
  }
  atlas_ = std::move(atlas);
  atlas_size_ = size;
  height_adjustment_ = height_adjustment;
}

void GlyphAtlasContext::UpdateRectPacker(
    std::shared_ptr<RectanglePacker> rect_packer) {
  rect_packer_ = std::move(rect_packer);
}

namespace {

Matrix GetGlyphTransform(const TextFrame& frame, Matrix transform) {
  bool uses_x = false;
  bool uses_y = false;
  for (const auto& run : frame.GetRuns()) {
    const auto axis = run.GetFont().GetAxisAlignment();
    uses_x |= axis == AxisAlignment::kX || axis == AxisAlignment::kAll;
    uses_y |= axis == AxisAlignment::kY || axis == AxisAlignment::kAll;
  }
  // Keep the basis and perspective used for scale and subpixel positioning.
  if (!uses_x) {
    transform.m[12] = 0;
  }
  if (!uses_y) {
    transform.m[13] = 0;
  }
  return transform;
}

bool EqualGlyphProperties(const GlyphProperties& a, const GlyphProperties& b) {
  // Use atlas key equality too: older atlas keys can distinguish colors that
  // rasterize to the same ARGB value.
  if (!GlyphProperties::Equal{}(a, b)) {
    return false;
  }
  const auto* color = std::get_if<Color>(&a.tone_or_color);
  return !color || color->ToARGB() == std::get<Color>(b.tone_or_color).ToARGB();
}

}  // namespace

bool GlyphAtlasContext::SyncVerifiedFrames() {
  const auto& texture = atlas_->GetTexture();
  const auto generation = atlas_->GetAtlasGeneration();
  if (!texture || verified_texture_.lock() != texture ||
      verified_generation_ != generation) {
    verified_frames_.clear();
    verified_texture_ = texture;
    verified_generation_ = generation;
  }
  return !!texture;
}

bool GlyphAtlasContext::IsFrameVerified(
    const std::shared_ptr<TextFrame>& frame,
    const Matrix& origin_transform,
    const GlyphProperties& properties) const {
  const auto found = verified_frames_.find(frame.get());
  if (found == verified_frames_.end()) {
    return false;
  }
  const auto& entry = found->second;
  return !entry.frame.owner_before(frame) && !frame.owner_before(entry.frame) &&
         entry.transform == GetGlyphTransform(*frame, origin_transform) &&
         EqualGlyphProperties(entry.properties, properties);
}

void GlyphAtlasContext::RecordVerifiedFrame(
    const std::shared_ptr<TextFrame>& frame,
    const Matrix& origin_transform,
    const GlyphProperties& properties) {
  if (!frame) {
    return;
  }
  const auto* key = frame.get();
  if (verified_frames_.size() >= kMaxVerifiedFrames &&
      !verified_frames_.contains(key)) {
    absl::erase_if(verified_frames_, [](const auto& entry) {
      return entry.second.frame.expired();
    });
    if (verified_frames_.size() >= kMaxVerifiedFrames) {
      verified_frames_.clear();
    }
  }
  verified_frames_.insert_or_assign(
      key, VerifiedFrame{frame, GetGlyphTransform(*frame, origin_transform),
                         properties});
}

GlyphAtlas::GlyphAtlas(Type type, size_t initial_generation)
    : type_(type), generation_(initial_generation) {}

GlyphAtlas::~GlyphAtlas() = default;

bool GlyphAtlas::IsValid() const {
  return !!texture_;
}

GlyphAtlas::Type GlyphAtlas::GetType() const {
  return type_;
}

const std::shared_ptr<Texture>& GlyphAtlas::GetTexture() const {
  return texture_;
}

void GlyphAtlas::SetTexture(std::shared_ptr<Texture> texture) {
  texture_ = std::move(texture);
}

size_t GlyphAtlas::GetAtlasGeneration() const {
  return generation_;
}

void GlyphAtlas::SetAtlasGeneration(size_t generation) {
  generation_ = generation;
}

void GlyphAtlas::AddTypefaceGlyphPositionAndBounds(const FontGlyphPair& pair,
                                                   Rect position,
                                                   Rect bounds) {
  FontAtlasMap::iterator it = font_atlas_map_.find(pair.scaled_font);
  FML_DCHECK(it != font_atlas_map_.end());
  it->second.positions_[pair.glyph] =
      FrameBounds{position, bounds, /*is_placeholder=*/false};
}

std::optional<FrameBounds> GlyphAtlas::FindFontGlyphBounds(
    const FontGlyphPair& pair) const {
  const auto& found = font_atlas_map_.find(pair.scaled_font);
  if (found == font_atlas_map_.end()) {
    return std::nullopt;
  }
  return found->second.FindGlyphBounds(pair.glyph);
}

FontGlyphAtlas* GlyphAtlas::GetOrCreateFontGlyphAtlas(
    const ScaledFont& scaled_font) {
  auto [iter, inserted] =
      font_atlas_map_.try_emplace(scaled_font, FontGlyphAtlas());
  return &iter->second;
}

const FontGlyphAtlas* GlyphAtlas::GetFontGlyphAtlas(
    const ScaledFont& scaled_font) const {
  const auto& found = font_atlas_map_.find(scaled_font);
  if (found == font_atlas_map_.end()) {
    return nullptr;
  }
  return &found->second;
}

size_t GlyphAtlas::GetGlyphCount() const {
  return std::accumulate(font_atlas_map_.begin(), font_atlas_map_.end(), 0,
                         [](const int a, const auto& b) {
                           return a + b.second.positions_.size();
                         });
}

size_t GlyphAtlas::IterateGlyphs(
    const std::function<bool(const ScaledFont& scaled_font,
                             const SubpixelGlyph& glyph,
                             const Rect& rect)>& iterator) const {
  if (!iterator) {
    return 0u;
  }

  size_t count = 0u;
  for (const auto& font_value : font_atlas_map_) {
    for (const auto& glyph_value : font_value.second.positions_) {
      count++;
      if (!iterator(font_value.first, glyph_value.first,
                    glyph_value.second.atlas_bounds)) {
        return count;
      }
    }
  }
  return count;
}

std::optional<FrameBounds> FontGlyphAtlas::FindGlyphBounds(
    const SubpixelGlyph& glyph) const {
  const auto& found = positions_.find(glyph);
  if (found == positions_.end()) {
    return std::nullopt;
  }
  return found->second;
}

void FontGlyphAtlas::AppendGlyph(const SubpixelGlyph& glyph,
                                 const FrameBounds& frame_bounds) {
  positions_[glyph] = frame_bounds;
}

}  // namespace impeller
