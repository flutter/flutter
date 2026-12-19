// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_LIBRARY_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_LIBRARY_D3D11_H_

#include <memory>
#include <vector>

#include "flutter/fml/mapping.h"
#include "impeller/base/backend_cast.h"
#include "impeller/base/comparable.h"
#include "impeller/base/thread.h"
#include "impeller/renderer/shader_key.h"
#include "impeller/renderer/shader_library.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A shader library whose functions are HLSL source code read from
///             shader archives. The source is compiled lazily, when a pipeline
///             using a function is first created.
///
class ShaderLibraryD3D11 final
    : public ShaderLibrary,
      public BackendCast<ShaderLibraryD3D11, ShaderLibrary> {
 public:
  explicit ShaderLibraryD3D11(
      const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries);

  // |ShaderLibrary|
  ~ShaderLibraryD3D11() override;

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

  ShaderLibraryD3D11(const ShaderLibraryD3D11&) = delete;

  ShaderLibraryD3D11& operator=(const ShaderLibraryD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_LIBRARY_D3D11_H_
