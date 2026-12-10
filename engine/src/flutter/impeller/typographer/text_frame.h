// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TYPOGRAPHER_TEXT_FRAME_H_
#define FLUTTER_IMPELLER_TYPOGRAPHER_TEXT_FRAME_H_

#include <cstdint>
#include <optional>

#include "flutter/display_list/geometry/dl_path.h"
#include "impeller/geometry/rational.h"
#include "impeller/typographer/glyph.h"
#include "impeller/typographer/glyph_atlas.h"
#include "impeller/typographer/text_run.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

namespace impeller {

using PathCreator = std::function<absl::StatusOr<flutter::DlPath>()>;

//------------------------------------------------------------------------------
/// @brief      Represents a collection of shaped text runs.
///
///             This object is typically the entrypoint in the Impeller type
///             rendering subsystem.
class TextFrame {
 public:
  TextFrame();

  TextFrame(std::vector<TextRun>& runs,
            Rect bounds,
            bool has_color,
            const PathCreator& path_creator = {},
            bool snap_glyphs_to_pixels = true);

  ~TextFrame();

  static SubpixelPosition ComputeSubpixelPosition(
      const TextRun::GlyphPosition& glyph_position,
      AxisAlignment alignment,
      const Matrix& transform);

  static Rational RoundScaledFontSize(Scalar scale);
  static Rational RoundScaledFontSize(Rational scale);

  //----------------------------------------------------------------------------
  /// @brief      The conservative bounding box for this text frame.
  ///
  /// @return     The bounds rectangle. If there are no glyphs in this text
  ///             frame an empty Rectangle is returned instead.
  ///
  Rect GetBounds() const;

  //----------------------------------------------------------------------------
  /// @brief      The number of runs in this text frame.
  ///
  /// @return     The run count.
  ///
  size_t GetRunCount() const;

  //----------------------------------------------------------------------------
  /// @brief      Returns a reference to all the text runs in this frame.
  ///
  /// @return     The runs in this frame.
  ///
  const std::vector<TextRun>& GetRuns() const;

  //----------------------------------------------------------------------------
  /// @brief      Returns whether any glyph in any run in this TextFrame
  ///             is colored and so would be cached with color already
  ///             baked in to the colored glyph.
  ///
  ///             Non-bitmap/COLR fonts only store an alpha bitmap, but
  ///             COLR fonts can potentially use the paint color in the glyph
  ///             atlas, so the color the text is being rendered with must
  ///             be considered as part of the cache key.
  bool HasColor() const;

  bool ShouldSnapGlyphsToPixels() const { return snap_glyphs_to_pixels_; }

  //----------------------------------------------------------------------------
  /// @brief      The type of atlas this run should be place in.
  ///
  ///             This return value depends primarily on the HasColor
  ///             property.
  GlyphAtlas::Type GetAtlasType() const;

  absl::StatusOr<flutter::DlPath> GetPath() const;

  /// @brief Toggle the platform-specific contrast and gamma correction in the
  ///        fragment shader.
  ///
  ///        By default, this is true on Linux to compensate for FreeType
  ///        rasterization in linear space, and false elsewhere. Setting a
  ///        value overrides this default behavior.
  void SetEnableGammaCorrection(std::optional<bool> value) {
    enable_gamma_correction_ = value;
  }
  std::optional<bool> GetEnableGammaCorrection() const {
    return enable_gamma_correction_;
  }

 private:
  std::vector<TextRun> runs_;
  Rect bounds_;
  bool has_color_ = false;
  const PathCreator path_creator_;
  const bool snap_glyphs_to_pixels_ = true;
  std::optional<bool> enable_gamma_correction_ = std::nullopt;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_TYPOGRAPHER_TEXT_FRAME_H_
