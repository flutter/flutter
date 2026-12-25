// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef RUNTIME_EFFECT_GLSL_
#define RUNTIME_EFFECT_GLSL_

#if defined(IMPELLER_GRAPHICS_BACKEND)

// GLSL ES 1.00 does not support interpolation qualifiers. This must match the
// qualifier used in impeller/entity/shaders/runtime_effect.vert.
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_TARGET_OPENGLES3)
#define FLUTTER_RUNTIME_EFFECT_FLAT
#else
#define FLUTTER_RUNTIME_EFFECT_FLAT flat
#endif

// Note: The GLES backend uses name matching for attribute locations, the other
// backends use the explicit locations. The names, locations, and qualifiers
// must match the outputs in:
// impeller/entity/shaders/runtime_effect.vert
layout(location = 0) in vec2 _fragCoord;
// xy: The origin of the full, unclipped content in the coordinate space of the
// snapshot texture (the same space as _fragCoord).
// zw: The size of the full, unclipped content.
layout(location = 1) FLUTTER_RUNTIME_EFFECT_FLAT in vec4 _contentRect;

/// Returns the coordinate of the current fragment.
///
/// When used with `ImageFilter.shader`, this is relative to the origin of the
/// filter's input texture. When the filtered content is clipped, the input
/// texture may only contain the visible portion of the content.
///
/// See also:
///
///  * `FlutterContentCoord()`, which is relative to the full, unclipped
///    content and remains stable when the content is partially clipped.
vec2 FlutterFragCoord() {
  return _fragCoord;
}

/// Returns the coordinate of the current fragment relative to the origin of
/// the full, unclipped content being filtered by `ImageFilter.shader`.
///
/// Unlike `FlutterFragCoord()`, this remains stable for a given pixel of the
/// content when the content is partially clipped (for example, when it is
/// scrolled partially offscreen).
///
/// When the content is not clipped, or when used outside of
/// `ImageFilter.shader`, this is equal to `FlutterFragCoord()`.
vec2 FlutterContentCoord() {
  return _fragCoord - _contentRect.xy;
}

/// Returns the size of the full, unclipped content being filtered by
/// `ImageFilter.shader`.
///
/// When the content is not clipped, this is equal to the size of the filter's
/// input texture. When used outside of `ImageFilter.shader`, this is
/// `vec2(0.0)`.
vec2 FlutterContentSize() {
  return _contentRect.zw;
}

#elif defined(SKIA_GRAPHICS_BACKEND)

vec2 FlutterFragCoord() {
  return gl_FragCoord.xy;
}

// `ImageFilter.shader` is only supported by Impeller, so there is never a
// clipped filter input to account for.
vec2 FlutterContentCoord() {
  return FlutterFragCoord();
}

vec2 FlutterContentSize() {
  return vec2(0.0);
}

#else
#error "Runtime effect builtins are not supported for this graphics backend."
#endif

#endif
