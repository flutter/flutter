// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TYPOGRAPHER_FONT_GLYPH_PAIR_H_
#define FLUTTER_IMPELLER_TYPOGRAPHER_FONT_GLYPH_PAIR_H_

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
  enum class Tone {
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
      return lhs.tone_or_color == rhs.tone_or_color && lhs.stroke == rhs.stroke;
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
    // Evaluated per glyph every frame. Pack always-present fields into one word
    // to avoid a 64-bit mix per field (costly on 32-bit ARM), and only mix
    // uncommon optional fields when set. Combine |key| last so the presence
    // bits keep the hash expansion suffix-free.
    static_assert(sizeof(sg.glyph.index) == 2);
    static_assert(sizeof(sg.subpixel_offset) == 1);
    static_assert(sizeof(GlyphProperties::Tone) <= 4);
    static_assert(std::variant_size_v<GlyphProperties::ToneOrColor> == 2);

    const auto* tone =
        std::get_if<GlyphProperties::Tone>(&sg.properties.tone_or_color);
    const bool has_color = tone == nullptr;
    const bool has_stroke = sg.properties.stroke.has_value();
    uint64_t key = static_cast<uint64_t>(sg.glyph.index) |
                   (static_cast<uint64_t>(sg.subpixel_offset) << 16) |
                   (static_cast<uint64_t>(has_color) << 24) |
                   (static_cast<uint64_t>(has_stroke) << 25);
    if (tone != nullptr) {
      key |= static_cast<uint64_t>(*tone) << 32;
    } else if (const auto* color =
                   std::get_if<Color>(&sg.properties.tone_or_color)) {
      h = H::combine(std::move(h), *color);
    }
    if (has_stroke) {
      const StrokeParameters& stroke = sg.properties.stroke.value();
      h = H::combine(std::move(h), stroke.cap, stroke.join, stroke.miter_limit,
                     stroke.width);
    }
    return H::combine(std::move(h), key);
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
