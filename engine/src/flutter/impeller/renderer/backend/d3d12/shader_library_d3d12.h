// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_LIBRARY_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_LIBRARY_D3D12_H_

#include <memory>
#include <vector>

#include "flutter/fml/mapping.h"
#include "impeller/base/comparable.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/shader_key.h"
#include "impeller/renderer/shader_library.h"

namespace impeller {

/// Holds HLSL text for every shader in the archives handed to the context,
/// plus whatever runtime effects and Flutter GPU register later.
class ShaderLibraryD3D12 final : public ShaderLibrary {
 public:
  explicit ShaderLibraryD3D12(
      const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries_data);

  ~ShaderLibraryD3D12() override;

  // |ShaderLibrary|
  bool IsValid() const override;

  // |ShaderLibrary|
  std::shared_ptr<const ShaderFunction> GetFunction(std::string_view name,
                                                    ShaderStage stage) override;

  // |ShaderLibrary|
  void RegisterFunction(std::string name,
                        ShaderStage stage,
                        std::shared_ptr<fml::Mapping> code,
                        RegistrationCallback callback) override;

  // |ShaderLibrary|
  void UnregisterFunction(std::string name, ShaderStage stage) override;

 private:
  const UniqueID library_id_;
  mutable RWMutex functions_mutex_;
  ShaderFunctionMap functions_ IPLR_GUARDED_BY(functions_mutex_);
  bool is_valid_ = false;

  bool RegisterFunction(const std::string& name,
                        ShaderStage stage,
                        const std::shared_ptr<fml::Mapping>& code);

  ShaderLibraryD3D12(const ShaderLibraryD3D12&) = delete;
  ShaderLibraryD3D12& operator=(const ShaderLibraryD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_LIBRARY_D3D12_H_
