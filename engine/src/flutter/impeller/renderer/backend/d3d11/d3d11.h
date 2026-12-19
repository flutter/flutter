// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_D3D11_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif  // NOMINMAX

#include <d3d11.h>
#include <d3d11_1.h>
#include <dxgi.h>
#include <wrl/client.h>

#include <string_view>

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      Attaches a debug name to a D3D11 object so that it shows up in
///             the D3D debug layer messages and in graphics debuggers.
///
inline void SetD3D11DebugName(ID3D11DeviceChild* object,
                              std::string_view name) {
  if (object == nullptr || name.empty()) {
    return;
  }
  // Clear any previous name first. Replacing private data with data of a
  // different size makes the debug layer complain.
  object->SetPrivateData(WKPDID_D3DDebugObjectName, 0, nullptr);
  object->SetPrivateData(WKPDID_D3DDebugObjectName,
                         static_cast<UINT>(name.size()), name.data());
}

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_D3D11_H_
