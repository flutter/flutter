// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Shared body of the UberSDF shaders, included by `uber_sdf.frag`,
// `uber_sdf_ssbo.frag` and `uber_sdf_instanced.frag`. Each entrypoint supplies
// only `getGradientColor()`; the instanced variant also defines
// `UBER_SDF_INSTANCED` to read the shape parameters from varyings.

// highp by default: distances and gradient parameters are small differences of
// large local coordinates, which mediump (fp16 on many mobile GPUs) can't
// represent. Colors, enums, antialiasing math and the oval solver's first
// Newton steps are marked mediump to save uniform registers.
precision highp float;

#include <impeller/color.glsl>
#include <impeller/constants.glsl>
#include <impeller/texture.glsl>
#include <impeller/types.glsl>

#include "rse_sdf.glsl"
#include "sdf_functions.glsl"
#include "sdf_utils.glsl"

/// The width in device pixels over which to apply antialiasing.
///
/// Must match `UberSDFParameters::kAntialiasPixels`, which pads the drawn
/// geometry to make room for it.
const float aa_pixels = 1.0;

#ifndef UBER_SDF_INSTANCED
uniform FragInfo {
  // FragInfo fields are sorted by size (vec4 -> vec2 -> float) to optimize
  // uniform register usage.

  // ===========================================================================
  // vec4 fields
  // ===========================================================================

  /// The RGBA color of the shape (or paint opacity in color.a for gradients).
  mediump vec4 color;
  /// Corner radii for rounded rects (top-left, top-right, bottom-left,
  /// bottom-right).
  ///
  /// For rounded superellipses:
  ///   xy: The circular cap radii (top octant in x, right octant in y).
  ///   zw: The cosines of the angular spans of the corner circular arc
  ///       transitions (top octant in z, right octant in w). These share the
  ///       radii's slot to save uniform registers.
  vec4 radii;

  // ===========================================================================
  // vec2 fields
  // ===========================================================================

  // --- General Shape Geometry ---
  /// The half-dimensions of the shape (half-width, half-height).
  vec2 size;
  /// The size of a device pixel in local coordinates.
  mediump vec2 pixel_size;

  // --- Gradient Parameters ---
  /// The linear gradient's delta vector (end - start) in local coordinates.
  /// Unused (0) for radial gradients.
  vec2 gradient_delta;

  // --- Superellipse Parameters ---
  /// The exponent degree (n_x, n_y) of the superellipse curvature.
  mediump vec2 superellipse_degree;
  /// The center of the corner transition circle for the top octant of a
  /// rounded superellipse.
  vec2 circle_center_top;
  /// The center of the corner transition circle for the right octant of a
  /// rounded superellipse.
  vec2 circle_center_right;

  // ===========================================================================
  // float fields
  // ===========================================================================

  // --- General Configuration ---
  /// The shape type:
  ///   0: Circle
  ///   1: Rect
  ///   2: Oval
  ///   3: RoundRect
  ///   4: Rounded Superellipse (must have uniform circular corner radii)
  mediump float type;
  /// The type of color source:
  ///   0: Solid color
  ///   1: Linear gradient
  ///   2: Radial gradient
  mediump float color_source_type;

  // --- Stroke Parameters ---
  /// Whether the shape is stroked (1.0) or filled (0.0).
  mediump float stroked;
  /// The width of the stroke.
  float stroke_width;
  /// The join style for the stroke:
  ///   0: Miter
  ///   1: Bevel
  ///   2: Round
  mediump float stroke_join;

  // --- Gradient Parameters ---
  /// The tile mode for gradient sampling:
  ///   0: Clamp
  ///   1: Repeat
  ///   2: Mirror
  ///   3: Decal
  mediump float tile_mode;
  /// Inverse gradient length:
  ///   - Linear gradient: 1.0 / dot(delta, delta)
  ///   - Radial gradient: 1.0 / radius
  float inv_gradient_length;

  // --- Variant-Specific Gradient Parameters ---
  // Exactly one of these is used by any given entrypoint; the other is unset.

  /// Half the size of a single gradient texel in normalized texture
  /// coordinates along the gradient ramp (x axis).
  ///
  /// Only used by the gradient ramp texture variant.
  mediump float half_texel;
  /// The number of gradient stops in the color data storage buffer.
  ///
  /// Only used by the storage buffer variant.
  mediump float colors_length;
}
frag_info;
#else
// The instanced variant (`uber_sdf_instanced.frag`) has no uniforms. It fills
// a private copy of the same fields from per-instance varyings at the start of
// main() (see `loadInstanceFragInfo()`), so the shared body below is unchanged.
struct UberSDFInstanceFragInfo {
  mediump vec4 color;
  vec4 radii;
  vec2 size;
  mediump vec2 pixel_size;
  vec2 gradient_delta;
  mediump vec2 superellipse_degree;
  vec2 circle_center_top;
  vec2 circle_center_right;
  mediump float type;
  mediump float color_source_type;
  mediump float stroked;
  float stroke_width;
  mediump float stroke_join;
  mediump float tile_mode;
  float inv_gradient_length;
  mediump float half_texel;
  mediump float colors_length;
};
UberSDFInstanceFragInfo frag_info;
#endif  // UBER_SDF_INSTANCED

out mediump vec4 frag_color;

// The fragment position in local coordinates, relative to the shape's center
// (see `uber_sdf.vert`).
highp in vec2 v_position;

#ifdef UBER_SDF_INSTANCED
// Must match the outputs of `uber_sdf_instanced.vert`.
flat mediump in vec4 v_color;
flat highp in vec4 v_radii;
flat highp in vec4 v_size_pixel;
flat highp in vec4 v_superellipse;
flat highp in vec2 v_circle_center_right;
flat highp in vec4 v_flags;

// Gradients are never instanced.
const vec2 v_gradient_position = vec2(0.0);

void loadInstanceFragInfo() {
  frag_info.color = v_color;
  frag_info.radii = v_radii;
  frag_info.size = v_size_pixel.xy;
  frag_info.pixel_size = v_size_pixel.zw;
  frag_info.gradient_delta = vec2(0.0);
  frag_info.superellipse_degree = v_superellipse.xy;
  frag_info.circle_center_top = v_superellipse.zw;
  frag_info.circle_center_right = v_circle_center_right;
  frag_info.type = v_flags.x;
  frag_info.color_source_type = 0.0;
  frag_info.stroked = v_flags.y;
  frag_info.stroke_width = v_flags.z;
  frag_info.stroke_join = v_flags.w;
  frag_info.tile_mode = 0.0;
  frag_info.inv_gradient_length = 0.0;
  frag_info.half_texel = 0.0;
  frag_info.colors_length = 0.0;
}
#else
// The fragment position in local coordinates, relative to the gradient's
// origin (see `uber_sdf.vert`).
highp in vec2 v_gradient_position;
#endif  // UBER_SDF_INSTANCED

// Looks up the gradient color at gradient position `t`.
//
// `t` is untiled, so implementations apply frag_info.tile_mode themselves.
// Returns an unpremultiplied color, ignoring frag_info.color.a, which the
// calling getColor() applies below.
vec4 getGradientColor(float t);

// Gets the color to use at v_position based on frag_info properties.
mediump vec4 getColor() {
  mediump vec4 color;
  if (frag_info.color_source_type < 0.5) {
    // Solid color
    color = frag_info.color;
  } else {
    // Same expressions as IPComputeLinearGradientT and
    // IPComputeRadialGradientT, with the subtraction of the gradient's origin
    // already done in the vertex shader.
    vec2 gradient_position = v_gradient_position;
    float t;
    if (frag_info.color_source_type < 1.5) {
      // Linear gradient
      t = dot(gradient_position, frag_info.gradient_delta) *
          frag_info.inv_gradient_length;
    } else {
      // Radial gradient
      t = length(gradient_position) * frag_info.inv_gradient_length;
    }
    mediump vec4 gradient_color = getGradientColor(t);
    color = vec4(gradient_color.rgb, gradient_color.a * frag_info.color.a);
  }
  return color;
}

float distanceFromCircle(vec2 p, float radius) {
  return length(p) - radius;
}

float distanceFromRect(vec2 p, vec2 b) {
  vec2 d = abs(p) - b;
  return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float distanceFromOval(vec2 position, vec2 semi_axes) {
  position = abs(position);

  // Find the angle `w` of the closest point on the ellipse with Newton's
  // method. The iteration is scale invariant, so the first steps run in
  // mediump on coordinates normalized by the larger semi-axis, where their
  // intermediate products can't overflow.
  float scale = 1.0 / max(semi_axes.x, semi_axes.y);
  vec2 p_normalized = position * scale;
  vec2 ab_normalized = semi_axes * scale;
  mediump vec2 p = p_normalized;
  mediump vec2 ab = ab_normalized;
  mediump vec2 q = ab * (p - ab);
  mediump float w = (q.x < q.y) ? 1.570796327 : 0.0;
  for (int i = 0; i < 4; i++) {
    mediump vec2 cs = vec2(cos(w), sin(w));
    mediump vec2 u = ab * vec2(cs.x, cs.y);
    mediump vec2 v = ab * vec2(-cs.y, cs.x);
    w = w + dot(p - u, v) / (dot(p - u, u) + dot(v, v));
  }

  // A final Newton step in highp refines the angle to full precision.
  float hw = w;
  vec2 hcs = vec2(cos(hw), sin(hw));
  vec2 hu = ab_normalized * hcs;
  vec2 hv = ab_normalized * vec2(-hcs.y, hcs.x);
  hw = hw +
       dot(p_normalized - hu, hv) / (dot(p_normalized - hu, hu) + dot(hv, hv));

  float d = length(position - semi_axes * vec2(cos(hw), sin(hw)));
  vec2 scaled_position = position * semi_axes.yx;
  float axes_product = semi_axes.x * semi_axes.y;
  return (dot(scaled_position, scaled_position) > axes_product * axes_product)
             ? d
             : -d;
}

float distanceFromRoundedRect(in vec2 p, in vec2 b, in vec4 r) {
  r.xy = (p.x > 0.0) ? r.xy : r.zw;
  r.x = (p.y > 0.0) ? r.x : r.y;
  vec2 q = abs(p) - b + r.x;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r.x;
}

float distanceFromChamferRect(vec2 p, vec2 half_size, float chamfer_size) {
  p = abs(p);
  float d1 = max(p.x - half_size.x, p.y - half_size.y);
  float d2 =
      (p.x + p.y - half_size.x - half_size.y + chamfer_size) * kHalfSqrtTwo;
  return max(d1, d2);
}

float distanceFromRoundedSuperellipse(vec2 p,
                                      vec2 degree,
                                      vec2 size,
                                      vec2 radii,
                                      vec2 cos_angle_span,
                                      vec2 circle_center_top,
                                      vec2 circle_center_right) {
  // Do work in the first quadrant to simply things.
  p = abs(p);

  // Transition line offset dividing top and right octants.
  float c = size.x - size.y;

  // Declare all RSE params for a single octant.
  float se_degree, cos_span, radius, axis_length;
  vec2 circle_center;

  // 'p' in the coordinate system of the octant.
  vec2 p_oct;

  // We split the quadrant along the diagonal of the transition (p.y + c ==
  // p.x). This allows us to grab the correct set of parameters for the
  // "top" and "right" halves of the corner.
  if (p.y + c > p.x) {
    p_oct = p + vec2(0.0, c);
    se_degree = degree.x;
    cos_span = cos_angle_span.x;
    radius = radii.x;
    circle_center = circle_center_top;
    axis_length = size.x;
  } else {
    // For the 'right' octant, we flip the point and shift it according to
    // the CPU's OctantContains/Flip logic.
    p_oct = p.yx - vec2(0.0, c);
    se_degree = degree.y;
    cos_span = cos_angle_span.y;
    radius = radii.y;
    circle_center = circle_center_right;
    axis_length = size.y;
  }

  return distanceFromRSEOctantCos(p_oct, circle_center, radius, cos_span,
                                  axis_length, se_degree);
}

// Calculates pixel size for rectangles using frag_info.pixel_size.
float rectPixelSize(vec2 p) {
  // Get pixel size in the direction perpendicular to the closest edge of the
  // rectangle: frag_info.pixel_size.x when closer to a vertical edge, and
  // frag_info.pixel_size.y when closer to a horizontal edge.
  vec2 distance = abs(abs(p) - frag_info.size);
  return (distance.x < distance.y) ? frag_info.pixel_size.x
                                   : frag_info.pixel_size.y;
}

// Special case pixel size calculation for rounded rectangles, similar to
// `rectPixelSize` for regular rectangles.
float roundRectPixelSize(vec2 p) {
  // The change in local coordinates per horizontal device pixel (device_dx)
  // and vertical device pixel (device_dy).
  vec2 device_dx = dFdx(v_position);
  vec2 device_dy = dFdy(v_position);
  // The size of a device pixel in terms of local coordinates.
  vec2 device_pixel_size = vec2(length(vec2(device_dx.x, device_dy.x)),
                                length(vec2(device_dx.y, device_dy.y)));

  // Select the corner radius for the quadrant of p.
  vec4 r = frag_info.radii;
  r.xy = (p.x > 0.0) ? r.xy : r.zw;
  float radius = (p.y > 0.0) ? r.x : r.y;

  // Vector from corner circle center to abs(p).
  vec2 corner_center = frag_info.size - radius;
  vec2 q = abs(p) - corner_center;

  float pixel_size;
  // If in the rounded corner arc, blend X and Y pixel sizes along the normal.
  if (q.x > 0.0 && q.y > 0.0) {
    pixel_size = length(normalize(q) * device_pixel_size);
  } else {
    // Otherwise, we are closer to a straight edge. Get pixel size in the
    // direction perpendicular to the closer edge.
    pixel_size = (q.x > q.y) ? device_pixel_size.x : device_pixel_size.y;
  }
  return pixel_size;
}

float pixelSize(float sdf) {
  vec2 gradient = vec2(dFdx(sdf), dFdy(sdf));
  return length(gradient);
}

// Evaluates the SDF for the shape selected by frag_info.type.
// Returns vec2(sdf, pixel_size).
vec2 filledSDF(vec2 p) {
  float sdf;
  float pixel_size;
  // frag_info.type holds a small integer. Round before converting so that a
  // value stored or converted slightly below it can't truncate to the wrong
  // shape.
  int type = int(round(frag_info.type));
  if (type == 0) {  // Circle
    sdf = distanceFromCircle(p, frag_info.size.x);
    pixel_size = pixelSize(sdf);
  } else if (type == 1) {  // Rect
    sdf = distanceFromRect(p, frag_info.size);
    // Rect has its own separate logic for calculating pixel size.
    pixel_size = rectPixelSize(p);
  } else if (type == 2) {  // Oval
    sdf = distanceFromOval(p, frag_info.size);
    pixel_size = pixelSize(sdf);
  } else if (type == 3) {  // Rounded Rect
    sdf = distanceFromRoundedRect(p, frag_info.size, frag_info.radii);
    // RoundRect has its own separate logic for calculating pixel size.
    pixel_size = roundRectPixelSize(p);
  } else {  // Symmetric Rounded Superellipse
    sdf = distanceFromRoundedSuperellipse(
        p, frag_info.superellipse_degree, frag_info.size, frag_info.radii.xy,
        frag_info.radii.zw, frag_info.circle_center_top,
        frag_info.circle_center_right);
    pixel_size = pixelSize(sdf);
  }
  return vec2(sdf, pixel_size);
}

// Evaluates the stroked SDF for the shape selected by frag_info.type.
// Returns vec2(sdf, pixel_size).
vec2 strokedSDF(vec2 p) {
  vec2 base_sdf_and_pixel_size = filledSDF(p);
  float base_sdf = base_sdf_and_pixel_size.x;
  float pixel_size = base_sdf_and_pixel_size.y;

  float half_stroke = max(frag_info.stroke_width, pixel_size) * 0.5;

  float sdf;
  // frag_info.type and frag_info.stroke_join hold small integers (see
  // filledSDF() for why they are rounded).
  int type = int(round(frag_info.type));
  int join = int(round(frag_info.stroke_join));
  if (type == 1 && join == 0) {
    // Rect with Miter join
    float outer = distanceFromRect(p, frag_info.size + half_stroke);
    float inner = base_sdf + half_stroke;
    sdf = max(outer, -inner);
  } else if (type == 1 && join == 1) {
    // Rect with Bevel join
    float outer =
        distanceFromChamferRect(p, frag_info.size + half_stroke, half_stroke);
    float inner = base_sdf + half_stroke;
    sdf = max(outer, -inner);
  } else {
    // All other shapes
    sdf = SDFStroke(base_sdf, pixel_size, frag_info.stroke_width).x;
  }
  return vec2(sdf, pixel_size);
}

// Converts linear coverage alpha to perceptual alpha.
mediump float gammaCorrectedAlpha(mediump float alpha,
                                  mediump vec3 foreground_rgb) {
  // Gamma corrected alpha used for dark colors.
  // Fast approximation for `1.0 - pow(1.0 - alpha, 1.0 / 2.2)`.
  mediump float alpha_dark = 1.0 - sqrt(1.0 - alpha);

  // Gamma corrected alpha used for light colors.
  // Fast approximation for `pow(alpha, 1.0 / 2.2)`.
  mediump float alpha_light = sqrt(alpha);

  // Interpolate between the dark and light gamma corrected alphas based on the
  // foreground luma.
  mediump float luma = dot(foreground_rgb, vec3(0.2126, 0.7152, 0.0722));
  return mix(alpha_dark, alpha_light, luma);
}

void main() {
#ifdef UBER_SDF_INSTANCED
  loadInstanceFragInfo();
#endif  // UBER_SDF_INSTANCED
  mediump vec4 color = getColor();

  vec2 p = v_position;

  vec2 sdf_and_pixel_size =
      (frag_info.stroked < 0.5) ? filledSDF(p) : strokedSDF(p);
  mediump float sdf = sdf_and_pixel_size.x;
  mediump float pixel_size = sdf_and_pixel_size.y;

  mediump float alpha = SDFAlpha(sdf, pixel_size, aa_pixels);
  // Clamp alpha in case floating point precision errors cause it to be outside
  // [0.0, 1.0].
  alpha = clamp(alpha, 0.0, 1.0);
  if (alpha < 1.0) {
    alpha = gammaCorrectedAlpha(alpha, color.rgb);
  }

  frag_color = vec4(color.rgb, color.a * alpha);
  frag_color = IPPremultiply(frag_color);
}
