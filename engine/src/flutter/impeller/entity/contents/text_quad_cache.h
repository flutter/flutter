// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_ENTITY_CONTENTS_TEXT_QUAD_CACHE_H_
#define FLUTTER_IMPELLER_ENTITY_CONTENTS_TEXT_QUAD_CACHE_H_

#include <cstdint>
#include <list>
#include <memory>
#include <span>

#include "impeller/geometry/matrix.h"
#include "impeller/typographer/font_glyph_pair.h"
#include "third_party/abseil-cpp/absl/container/flat_hash_map.h"

namespace impeller {

class GlyphAtlas;
class TextFrame;

struct PreparedGlyphQuad {
  Point unrounded_origin;
  Point subpixel_adjustment;
  Point size;
  Point uv_origin;
  Point uv_max;
};
static_assert(sizeof(PreparedGlyphQuad) == 10 * sizeof(Scalar));

// Retains CPU quad geometry for text drawn with the same key in multiple
// display frames. Draw translation and snapping are applied when writing
// vertices.
class TextQuadCache {
 public:
  static constexpr size_t kDefaultByteBudget = 512u * 1024u;
  static constexpr size_t kMaxGlyphsPerFrame = 256;
  static constexpr size_t kMaxEntries = 256;
  static constexpr size_t kKeepAliveFrameCount = 60;

  explicit TextQuadCache(size_t byte_budget = kDefaultByteBudget,
                         size_t max_entries = kMaxEntries,
                         size_t keep_alive_frames = kKeepAliveFrameCount)
      : byte_budget_(byte_budget),
        max_entries_(max_entries),
        keep_alive_frames_(keep_alive_frames) {}

  struct LookupResult {
    std::span<const PreparedGlyphQuad> quads;
    bool should_prepare = false;
  };

  void MarkFrameEnd();
  LookupResult Lookup(const std::shared_ptr<TextFrame>& frame,
                      const std::shared_ptr<GlyphAtlas>& atlas,
                      const Matrix& frame_transform,
                      const Matrix& basis,
                      const GlyphProperties& properties,
                      size_t glyph_count);
  void Store(const std::shared_ptr<TextFrame>& frame,
             const std::shared_ptr<GlyphAtlas>& atlas,
             const Matrix& frame_transform,
             const Matrix& basis,
             const GlyphProperties& properties,
             std::unique_ptr<PreparedGlyphQuad[]> quads,
             size_t quad_count);

 private:
  struct Key {
    std::weak_ptr<TextFrame> frame;
    std::weak_ptr<GlyphAtlas> atlas;
    uint64_t revision;
    Matrix transform;
    Matrix basis;
    GlyphProperties properties;
    size_t glyph_count;

    bool Matches(const Key& other) const;
  };

  struct Entry {
    const TextFrame* frame_address;
    Key key;
    size_t last_seen_frame;
    std::unique_ptr<PreparedGlyphQuad[]> quads;
    size_t unused_frame_count = 0;
    bool used_this_frame = true;

    size_t ByteSize() const {
      return quads ? key.glyph_count * sizeof(PreparedGlyphQuad) : 0;
    }
  };

  using Iterator = std::list<Entry>::iterator;
  Iterator Erase(Iterator entry);

  size_t byte_budget_ = kDefaultByteBudget;
  size_t max_entries_ = kMaxEntries;
  size_t keep_alive_frames_ = kKeepAliveFrameCount;
  std::list<Entry> lru_;
  absl::flat_hash_map<const TextFrame*, Iterator> index_;
  size_t frame_index_ = 0;
  size_t total_bytes_ = 0;
  size_t used_entries_ = 0;
  size_t used_bytes_ = 0;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_ENTITY_CONTENTS_TEXT_QUAD_CACHE_H_
