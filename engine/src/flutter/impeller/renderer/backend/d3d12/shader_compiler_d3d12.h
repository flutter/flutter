// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_COMPILER_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_COMPILER_D3D12_H_

#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

#include "flutter/fml/native_library.h"
#include "impeller/base/thread.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

class ShaderFunctionD3D12;

/// Compiles HLSL text to DXBC through d3dcompiler_47.dll, loaded on demand so
/// the engine still loads where the DLL is missing. Results are cached in
/// memory by source, entry point and macros.
///
/// TODO(d3d12): persist the cache under the context's cache directory so a
/// warm start skips compilation altogether.
class ShaderCompilerD3D12 {
 public:
  struct Macro {
    std::string name;
    std::string value;
  };

  static std::shared_ptr<ShaderCompilerD3D12> Create();

  ~ShaderCompilerD3D12();

  bool IsValid() const;

  /// Returns the bytecode, or null with `error` filled in.
  ComPtr<ID3DBlob> Compile(const ShaderFunctionD3D12& function,
                           const std::vector<Macro>& macros,
                           std::string* error);

  ComPtr<ID3DBlob> Compile(const std::string& source,
                           const std::string& source_name,
                           const std::string& entry_point,
                           ShaderStage stage,
                           const std::vector<Macro>& macros,
                           std::string* error);

 private:
  fml::RefPtr<fml::NativeLibrary> library_;
  pD3DCompile compile_ = nullptr;
  Mutex cache_mutex_;
  std::unordered_map<std::string, ComPtr<ID3DBlob>> cache_
      IPLR_GUARDED_BY(cache_mutex_);

  ShaderCompilerD3D12();

  ShaderCompilerD3D12(const ShaderCompilerD3D12&) = delete;
  ShaderCompilerD3D12& operator=(const ShaderCompilerD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_COMPILER_D3D12_H_
