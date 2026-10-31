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
#include "flutter/fml/unique_fd.h"
#include "impeller/base/thread.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"

namespace impeller {

class ShaderFunctionD3D12;

/// Compiles HLSL text to DXBC through d3dcompiler_47.dll, loaded on demand so
/// the engine still loads where the DLL is missing. Results are cached in
/// memory by source, entry point, macros and compile flags, and on disk under
/// the context's cache directory when it has one, so a warm start reads
/// bytecode instead of compiling.
class ShaderCompilerD3D12 {
 public:
  struct Macro {
    std::string name;
    std::string value;
  };

  /// Compiled bytecode is kept in memory for the life of the compiler and,
  /// when `cache_directory` is valid, on disk across runs.
  static std::shared_ptr<ShaderCompilerD3D12> Create(
      fml::UniqueFD cache_directory = {});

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
  using CreateBlobProc = HRESULT(WINAPI*)(SIZE_T, ID3DBlob**);

  fml::RefPtr<fml::NativeLibrary> library_;
  pD3DCompile compile_ = nullptr;
  CreateBlobProc create_blob_ = nullptr;
  fml::UniqueFD cache_directory_;
  Mutex cache_mutex_;
  std::unordered_map<std::string, ComPtr<ID3DBlob>> cache_
      IPLR_GUARDED_BY(cache_mutex_);

  explicit ShaderCompilerD3D12(fml::UniqueFD cache_directory);

  ComPtr<ID3DBlob> LoadFromDisk(const std::string& key) const;

  void SaveToDisk(const std::string& key, ID3DBlob* bytecode) const;

  ShaderCompilerD3D12(const ShaderCompilerD3D12&) = delete;
  ShaderCompilerD3D12& operator=(const ShaderCompilerD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_COMPILER_D3D12_H_
