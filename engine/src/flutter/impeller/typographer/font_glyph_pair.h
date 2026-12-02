// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TYPOGRAPHER_FONT_GLYPH_PAIR_H_
#define FLUTTER_IMPELLER_TYPOGRAPHER_FONT_GLYPH_PAIR_H_

#include <cstdint>
#include <optional>
#include <variant>

#include "impeller/geometry/color.h"
#include "impeller/geometry/rational.h"
#include "impeller/geometry/scalar.h"
#include "impeller/geometry/stroke_parameters.h"
#include "impeller/typographer/font.h"
#include "impeller/typographer/glyph.h"

namespace impeller {

struct GlyphProperties {
  enum class Tone : uint8_t {
    kDark,
    kLight,
  };

  using ToneOrColor = std::variant<Tone, Color>;
  static constexpr ToneOrColor kDarkTone{Tone::kDark};
  static constexpr ToneOrColor kLightTone{Tone::kLight};

  // The tone or color of the glyph. Defaults to Tone::kDark.
  //
  // For alpha-channel-only glyphs, this stores a Tone (kDark or kLight). Use
  // `ComputeTone` to determine the tone from a color.
  //
  // For glyphs with a built-in color, this stores the specific Color.
  ToneOrColor tone_or_color;
  std::optional<StrokeParameters> stroke;

  // Computes a Tone from a color. Use to set `tone_or_color` for an alpha-only
  // Glyph.
  //
  // kLight is only used for macOS, where Apple's CoreText renders dark and
  // light text differently, requiring different glyphs for each. On other
  // platforms, this always returns kDark.
  static Tone ComputeTone(const Color& c) {
#if FML_OS_MACOSX && !FML_OS_IOS
    // Uses BT.709 luma coefficients
    // (https://en.wikipedia.org/wiki/Rec._709#Luma_coefficients) to determine
    // whether a color is light or dark.
    Scalar luma = c.red * 0.2126f + c.green * 0.7152f + c.blue * 0.0722f;
    return (luma > 0.5f) ? Tone::kLight : Tone::kDark;
#else
    return Tone::kDark;
#endif
  }

  struct Equal {
    inline bool operator()(const impeller::GlyphProperties& lhs,
                           const impeller::GlyphProperties& rhs) const {
      if (lhs.tone_or_color.index() != rhs.tone_or_color.index() ||
          lhs.stroke != rhs.stroke) {
        return false;
      }
      if (const auto* tone = std::get_if<Tone>(&lhs.tone_or_color)) {
        return *tone == std::get<Tone>(rhs.tone_or_color);
      }
      // Match the ARGB8 color used to rasterize the glyph.
      return std::get<Color>(lhs.tone_or_color).ToARGB() ==
             std::get<Color>(rhs.tone_or_color).ToARGB();
    }
  };
};

//------------------------------------------------------------------------------
/// @brief      A font and a scale.  Used as a key that represents a typeface
///             within a glyph atlas.
///
struct ScaledFont {
  Font font;
  Rational scale;

  template <typename H>
  friend H AbslHashValue(H h, const ScaledFont& sf) {
    return H::combine(std::move(h), sf.font.GetHash(), sf.scale.GetHash());
  }

  struct Equal {
    inline bool operator()(const impeller::ScaledFont& lhs,
                           const impeller::ScaledFont& rhs) const {
      return lhs.font.IsEqual(rhs.font) && lhs.scale == rhs.scale;
    }
  };
};

/// All possible positions for a subpixel alignment.
/// The name is in the format kSubpixelXY where X and Y are numerators to 1/4
/// fractions in their respective directions.
enum SubpixelPosition : uint8_t {
  // Subpixel at {0, 0}.
  kSubpixel00 = 0x0,
  // Subpixel at {0.25, 0}.
  kSubpixel10 = 0x1,
  // Subpixel at {0.5, 0}.
  kSubpixel20 = 0x2,
  // Subpixel at {0.75, 0}.
  kSubpixel30 = 0x3,
  // Subpixel at {0, 0.25}.
  kSubpixel01 = kSubpixel10 << 2,
  // Subpixel at {0, 0.5}.
  kSubpixel02 = kSubpixel20 << 2,
  // Subpixel at {0, 0.75}.
  kSubpixel03 = kSubpixel30 << 2,
  kSubpixel11 = kSubpixel10 | kSubpixel01,
  kSubpixel12 = kSubpixel10 | kSubpixel02,
  kSubpixel13 = kSubpixel10 | kSubpixel03,
  kSubpixel21 = kSubpixel20 | kSubpixel01,
  kSubpixel22 = kSubpixel20 | kSubpixel02,
  kSubpixel23 = kSubpixel20 | kSubpixel03,
  kSubpixel31 = kSubpixel30 | kSubpixel01,
  kSubpixel32 = kSubpixel30 | kSubpixel02,
  kSubpixel33 = kSubpixel30 | kSubpixel03,
};

//------------------------------------------------------------------------------
/// @brief      A glyph and its subpixel position.
///
struct SubpixelGlyph {
  Glyph glyph;
  SubpixelPosition subpixel_offset;
  GlyphProperties properties;

  SubpixelGlyph(Glyph p_glyph,
                SubpixelPosition p_subpixel_offset,
                GlyphProperties p_properties)
      : glyph(p_glyph),
        subpixel_offset(p_subpixel_offset),
        properties(p_properties) {}

  template <typename H>
  friend H AbslHashValue(H h, const SubpixelGlyph& sg) {
    static_assert(sizeof(Glyph::index) == 2 && sizeof(Glyph::Type) == 1 &&
                  sizeof(SubpixelPosition) == 1 &&
                  sizeof(GlyphProperties::Tone) == 1);
    const uint64_t glyph_key = uint64_t{sg.glyph.index} |
                               (static_cast<uint64_t>(sg.glyph.type) << 16) |
                               (uint64_t{sg.subpixel_offset} << 24);
    // The final word distinguishes the four branches so no hash extension
    // can be a suffix of another branch's extension.
    const auto packed = [glyph_key](uint64_t tag, uint64_t tone = 0) {
      return glyph_key | (tag << 32) | (tone << 34);
    };

    if (const auto* tone =
            std::get_if<GlyphProperties::Tone>(&sg.properties.tone_or_color)) {
      if (!sg.properties.stroke) {
        return H::combine(std::move(h), packed(0, static_cast<uint64_t>(*tone)));
      }
      const auto& stroke = *sg.properties.stroke;
      return H::combine(std::move(h), stroke.cap, stroke.join,
                        stroke.miter_limit, stroke.width,
                        packed(2, static_cast<uint64_t>(*tone)));
    }
    const uint32_t argb = std::get<Color>(sg.properties.tone_or_color).ToARGB();
    if (!sg.properties.stroke) {
      return H::combine(std::move(h), argb, packed(1));
    }
    const auto& stroke = *sg.properties.stroke;
    return H::combine(std::move(h), argb, stroke.cap, stroke.join,
                      stroke.miter_limit, stroke.width,
                      packed(3));
  }

  struct Equal {
    constexpr bool operator()(const impeller::SubpixelGlyph& lhs,
                              const impeller::SubpixelGlyph& rhs) const {
      // Check simple non-optionals first.
      if (lhs.glyph.index != rhs.glyph.index ||
          lhs.glyph.type != rhs.glyph.type ||
          lhs.subpixel_offset != rhs.subpixel_offset) {
        return false;
      }
      return GlyphProperties::Equal{}(lhs.properties, rhs.properties);
    }
  };
};

//------------------------------------------------------------------------------
/// @brief      A font along with a glyph in that font rendered at a particular
///             scale and subpixel position.
///
struct FontGlyphPair {
  FontGlyphPair(const ScaledFont& sf, const SubpixelGlyph& g)
      : scaled_font(sf), glyph(g) {}
  ScaledFont scaled_font;
  SubpixelGlyph glyph;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_TYPOGRAPHER_FONT_GLYPH_PAIR_H_
