// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_D3D12_H_

// The Windows SDK headers the backend needs, pulled in once with the macros
// that keep <windows.h> from polluting the translation unit.

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif

#include <windows.h>

#include <d3d12.h>
#include <d3dcompiler.h>
#include <dxgi1_6.h>
#include <wrl/client.h>

#include <string>

#include "flutter/fml/logging.h"

namespace impeller {

using Microsoft::WRL::ComPtr;

/// A readable rendering of an HRESULT for validation logs.
std::string HResultToString(HRESULT result);

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_D3D12_H_
