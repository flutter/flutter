// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_FRAMES_H_
#define FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_FRAMES_H_

#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <optional>

#include "flutter/common/graphics/texture.h"
#include "flutter/fml/macros.h"

namespace flutter {

//------------------------------------------------------------------------------
/// The damage of the frames the embedder marks available on its external
/// textures, passed from the platform thread, where frames are marked, to the
/// raster thread, where each |Texture::MarkNewFrameAvailable| takes the
/// oldest frame not taken yet.
///
class EmbedderExternalTextureFrames {
 public:
  EmbedderExternalTextureFrames();

  ~EmbedderExternalTextureFrames();

  /// Starts recording the frames of |texture_id|. Platform thread.
  void Register(int64_t texture_id);

  /// Records a frame of |texture_id| and its damage since the previous frame
  /// (std::nullopt when unknown). Ignored for an unregistered texture.
  /// Platform thread.
  void MarkFrameAvailable(int64_t texture_id,
                          std::optional<Texture::Damage> damage);

  /// Takes the damage of the oldest frame of |texture_id| not taken yet
  /// (std::nullopt when unknown). Raster thread.
  std::optional<Texture::Damage> TakeFrame(int64_t texture_id);

  /// Drops the frames of |texture_id| and stops recording them. Platform
  /// thread.
  void Forget(int64_t texture_id);

  //----------------------------------------------------------------------------
  /// The last frames one texture presented, backing |Texture::GetFrameId| and
  /// |Texture::GetDamageSince|. Raster thread only.
  ///
  class History {
   public:
    History();

    /// The frame the texture presents.
    uint64_t frame_id() const { return frame_id_; }

    /// Moves on to a new frame, with its damage since the previous one
    /// (std::nullopt when unknown).
    void AddFrame(std::optional<Texture::Damage> damage);

    /// The damage since frame |frame_id|; std::nullopt when |frame_id| is too
    /// old, when the damage of a frame since is unknown, or when the frame
    /// size changed.
    std::optional<Texture::Damage> DamageSince(uint64_t frame_id) const;

   private:
    struct Frame {
      uint64_t frame_id;
      // The damage since the previous frame.
      std::optional<Texture::Damage> damage;
    };

    uint64_t frame_id_;
    // The frame before the first of |frames_|.
    uint64_t oldest_frame_id_;
    std::deque<Frame> frames_;
  };

 private:
  // Frames past this many that are not taken yet keep no damage.
  static constexpr size_t kMaxPendingFrames = 16;

  struct Pending {
    std::deque<std::optional<Texture::Damage>> frames;
    // Frames dropped from the front of |frames|.
    size_t dropped = 0;
  };

  // Guards |pending_|, shared by the platform and raster threads.
  std::mutex mutex_;
  std::map<int64_t, Pending> pending_;

  FML_DISALLOW_COPY_AND_ASSIGN(EmbedderExternalTextureFrames);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_EMBEDDER_EMBEDDER_EXTERNAL_TEXTURE_FRAMES_H_
