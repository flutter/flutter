// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Instanced vertex shader for `uber_sdf_instanced.frag`.
//
// Each instance is one UberSDF shape. Binding 0 supplies a unit quad (shared
// by all instances); binding 1 supplies one `UberSDFInstanceData` record per
// instance (see `uber_sdf_batch.h`). The shape parameters that the
// non-instanced variants read from the `FragInfo` uniform block are forwarded
// to the fragment shader as varyings. They are identical at every vertex of an
// instance, so interpolation leaves them unchanged.

#include <impeller/types.glsl>

// Per-vertex (binding 0): unit quad corner in [0, 1]^2.
in vec2 unit_position;

// Per-instance (binding 1).
/// Columns of the shape's model-view-projection matrix, including the clip
/// depth (see `Entity::GetShaderTransform`).
in vec4 instance_mvp_0;
in vec4 instance_mvp_1;
in vec4 instance_mvp_2;
in vec4 instance_mvp_3;
/// Local-space LTRB bounds of the quad, already padded for stroke and AA.
in vec4 instance_bounds;
/// Unpremultiplied RGBA color with the paint opacity folded into alpha (see
/// `FragInfo.color`). The fragment shader premultiplies it.
in vec4 instance_color;
/// See `FragInfo.radii`.
in vec4 instance_radii;
/// xy: `FragInfo.size`, zw: `FragInfo.pixel_size`.
in vec4 instance_size_pixel;
/// xy: `FragInfo.superellipse_degree`, zw: `FragInfo.circle_center_top`.
in vec4 instance_superellipse;
/// xy: `FragInfo.circle_center_right`, zw: shape center in local space.
in vec4 instance_center_right;
/// x: type, y: stroked, z: stroke_width, w: stroke_join.
in vec4 instance_flags;

// Must match the inputs declared under `UBER_SDF_INSTANCED` in
// `uber_sdf_common.glsl`, in the same order and with the same precision. The
// per-instance parameters are constant across each quad, so they are `flat`.
highp out vec2 v_position;
flat mediump out vec4 v_color;
flat highp out vec4 v_radii;
flat highp out vec4 v_size_pixel;
flat highp out vec4 v_superellipse;
flat highp out vec2 v_circle_center_right;
flat highp out vec4 v_flags;

void main() {
  vec2 local = mix(instance_bounds.xy, instance_bounds.zw, unit_position);
  mat4 mvp =
      mat4(instance_mvp_0, instance_mvp_1, instance_mvp_2, instance_mvp_3);
  gl_Position = mvp * vec4(local, 0.0, 1.0);
  v_position = local - instance_center_right.zw;
  v_color = instance_color;
  v_radii = instance_radii;
  v_size_pixel = instance_size_pixel;
  v_superellipse = instance_superellipse;
  v_circle_center_right = instance_center_right.xy;
  v_flags = instance_flags;
}
