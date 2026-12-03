// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/text_quad_cache.h"

#include <iterator>
#include <utility>

#include "impeller/typographer/glyph_atlas.h"
#include "impeller/typographer/text_frame.h"

namespace impeller {
namespace {

Matrix NormalizeFrameTransform(const TextFrame& frame, Matrix transform) {
  bool uses_x = false;
  bool uses_y = false;
  for (const auto& run : frame.GetRuns()) {
    if (!run.GetGlyphPositions().empty()) {
      const auto axis = run.GetFont().GetAxisAlignment();
      uses_x |= axis == AxisAlignment::kX || axis == AxisAlignment::kAll;
      uses_y |= axis == AxisAlignment::kY || axis == AxisAlignment::kAll;
    }
  }
  // Keep active translations exact, even at integer pixel offsets.
  transform.m[12] = uses_x ? transform.m[12] : 0;
  transform.m[13] = uses_y ? transform.m[13] : 0;
  return transform;
}

template <class T>
bool SameOwner(const std::weak_ptr<T>& a, const std::weak_ptr<T>& b) {
  return !a.owner_before(b) && !b.owner_before(a);
}

}  // namespace

bool TextQuadCache::Key::Matches(const Key& other) const {
  return SameOwner(frame, other.frame) && SameOwner(atlas, other.atlas) &&
         revision == other.revision && transform == other.transform &&
         basis == other.basis && glyph_count == other.glyph_count &&
         GlyphProperties::Equal{}(properties, other.properties);
}

TextQuadCache::Iterator TextQuadCache::Erase(Iterator entry) {
  total_bytes_ -= entry->ByteSize();
  if (entry->used_this_frame) {
    --used_entries_;
    used_bytes_ -= entry->ByteSize();
  }
  index_.erase(entry->frame_address);
  return lru_.erase(entry);
}

void TextQuadCache::MarkFrameEnd() {
  ++frame_index_;
  for (auto it = lru_.begin(); it != lru_.end();) {
    it->unused_frame_count =
        it->used_this_frame ? 0 : it->unused_frame_count + 1;
    if (it->key.frame.expired() || it->key.atlas.expired() ||
        it->unused_frame_count > keep_alive_frames_) {
      it = Erase(it);
    } else {
      it->used_this_frame = false;
      ++it;
    }
  }
  while (index_.size() > max_entries_ && lru_.back().unused_frame_count > 0) {
    Erase(std::prev(lru_.end()));
  }
  used_entries_ = 0;
  used_bytes_ = 0;
}

TextQuadCache::LookupResult TextQuadCache::Lookup(
    const std::shared_ptr<TextFrame>& frame,
    const std::shared_ptr<GlyphAtlas>& atlas,
    const Matrix& frame_transform,
    const Matrix& basis,
    const GlyphProperties& properties,
    size_t glyph_count) {
  if (!frame || !atlas || glyph_count == 0 ||
      glyph_count > kMaxGlyphsPerFrame) {
    return {};
  }
  Key key{frame,
          atlas,
          atlas->GetRevision(),
          NormalizeFrameTransform(*frame, frame_transform),
          basis,
          properties,
          glyph_count};
  auto found = index_.find(frame.get());
  if (found != index_.end()) {
    auto it = found->second;
    if (it->key.Matches(key)) {
      if (!it->used_this_frame) {
        if (used_entries_ >= max_entries_) {
          return {};
        }
        it->used_this_frame = true;
        ++used_entries_;
        used_bytes_ += it->ByteSize();
      }
      lru_.splice(lru_.begin(), lru_, it);
      if (it->quads) {
        return {.quads = {it->quads.get(), glyph_count}};
      }
      return {.should_prepare = it->last_seen_frame != frame_index_ &&
                                glyph_count * sizeof(PreparedGlyphQuad) <=
                                    byte_budget_ - used_bytes_};
    }
    Erase(it);
  }
  if (used_entries_ < max_entries_) {
    lru_.push_front({frame.get(), std::move(key), frame_index_, nullptr});
    index_.try_emplace(frame.get(), lru_.begin());
    ++used_entries_;
  }
  return {};
}

void TextQuadCache::Store(const std::shared_ptr<TextFrame>& frame,
                          const std::shared_ptr<GlyphAtlas>& atlas,
                          const Matrix& frame_transform,
                          const Matrix& basis,
                          const GlyphProperties& properties,
                          std::unique_ptr<PreparedGlyphQuad[]> quads,
                          size_t quad_count) {
  const auto found = index_.find(frame.get());
  if (!atlas || !quads || found == index_.end() || quad_count == 0 ||
      quad_count > kMaxGlyphsPerFrame) {
    return;
  }
  Entry& entry = *found->second;
  const size_t bytes = quad_count * sizeof(PreparedGlyphQuad);
  if (entry.quads || !entry.used_this_frame ||
      entry.last_seen_frame == frame_index_ ||
      bytes > byte_budget_ - used_bytes_ ||
      !entry.key.Matches({frame, atlas, atlas->GetRevision(),
                          NormalizeFrameTransform(*frame, frame_transform),
                          basis, properties, quad_count})) {
    return;
  }
  // Lookups move used entries to the front, so the tail holds idle entries.
  while (total_bytes_ + bytes > byte_budget_ && !lru_.back().used_this_frame) {
    Erase(std::prev(lru_.end()));
  }
  if (total_bytes_ + bytes > byte_budget_) {
    return;
  }
  entry.quads = std::move(quads);
  entry.last_seen_frame = frame_index_;
  total_bytes_ += bytes;
  used_bytes_ += bytes;
}

}  // namespace impeller
