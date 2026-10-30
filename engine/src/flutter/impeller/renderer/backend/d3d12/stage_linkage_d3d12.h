// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_STAGE_LINKAGE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_STAGE_LINKAGE_D3D12_H_

#include <string>

namespace impeller {

/// Rewrites the fragment shader's `SPIRV_Cross_Input` struct so its members
/// mirror the vertex shader's `SPIRV_Cross_Output` struct, member for member.
///
/// Direct3D links stages by register and the compiler assigns registers in
/// struct order, so a fragment shader that declares fewer varyings than the
/// vertex shader writes (glslang drops the unread ones) ends up with its
/// remaining inputs in the wrong registers and pipeline creation fails.
/// Members are matched by semantic, keeping the fragment shader's own name and
/// type where it declares one and adding the vertex shader's member otherwise.
///
/// Returns the fragment source unchanged when either struct is missing.
std::string AlignFragmentInputsD3D12(const std::string& vertex_hlsl,
                                     const std::string& fragment_hlsl);

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_STAGE_LINKAGE_D3D12_H_
