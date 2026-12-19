// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/shader_library_d3d11.h"

#include <sstream>

#include "flutter/fml/closure.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/shader_function_d3d11.h"
#include "impeller/shader_archive/shader_archive.h"

namespace impeller {

static ShaderStage ToShaderStage(ArchiveShaderType type) {
  switch (type) {
    case ArchiveShaderType::kVertex:
      return ShaderStage::kVertex;
    case ArchiveShaderType::kFragment:
      return ShaderStage::kFragment;
    case ArchiveShaderType::kCompute:
      return ShaderStage::kCompute;
  }
  FML_UNREACHABLE();
}

// Shader archives use the same naming scheme as the OpenGL ES backend.
static std::string D3D11ShaderNameToShaderKeyName(const std::string& name,
                                                  ShaderStage stage) {
  std::stringstream stream;
  stream << name;
  switch (stage) {
    case ShaderStage::kUnknown:
      stream << "_unknown_";
      break;
    case ShaderStage::kVertex:
      stream << "_vertex_";
      break;
    case ShaderStage::kFragment:
      stream << "_fragment_";
      break;
    case ShaderStage::kCompute:
      stream << "_compute_";
      break;
  }
  stream << "main";
  return stream.str();
}

ShaderLibraryD3D11::ShaderLibraryD3D11(
    const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries) {
  ShaderFunctionMap functions;
  auto iterator = [&functions, library_id = library_id_](
                      ArchiveShaderType type,                       //
                      const std::string& name,                      //
                      const std::shared_ptr<fml::Mapping>& mapping  //
                      ) -> bool {
    const auto stage = ToShaderStage(type);
    const auto key_name = D3D11ShaderNameToShaderKeyName(name, stage);
    functions[ShaderKey{key_name, stage}] =
        std::shared_ptr<ShaderFunctionD3D11>{new ShaderFunctionD3D11(
            library_id,  //
            stage,       //
            key_name,    //
            mapping      //
            )};
    return true;
  };
  for (auto library : shader_libraries) {
    if (!library) {
      continue;
    }
    auto blob_library = ShaderArchive::Create(std::move(library));
    if (!blob_library.ok()) {
      VALIDATION_LOG << "Could not construct blob library for shaders: "
                     << blob_library.status().ToString();
      return;
    }
    blob_library->IterateAllShaders(iterator);
  }

  {
    WriterLock lock(functions_mutex_);
    functions_ = std::move(functions);
  }
  is_valid_ = true;
}

// |ShaderLibrary|
ShaderLibraryD3D11::~ShaderLibraryD3D11() = default;

// |ShaderLibrary|
bool ShaderLibraryD3D11::IsValid() const {
  return is_valid_;
}

// |ShaderLibrary|
std::shared_ptr<const ShaderFunction> ShaderLibraryD3D11::GetFunction(
    std::string_view name,
    ShaderStage stage) {
  ReaderLock lock(functions_mutex_);
  const auto key = ShaderKey{name, stage};
  if (auto found = functions_.find(key); found != functions_.end()) {
    return found->second;
  }
  return nullptr;
}

// |ShaderLibrary|
void ShaderLibraryD3D11::RegisterFunction(std::string name,
                                          ShaderStage stage,
                                          std::shared_ptr<fml::Mapping> code,
                                          RegistrationCallback callback) {
  if (!callback) {
    callback = [](auto) {};
  }
  fml::ScopedCleanupClosure auto_fail([callback]() { callback(false); });
  if (name.empty() || stage == ShaderStage::kUnknown || code == nullptr ||
      code->GetMapping() == nullptr) {
    VALIDATION_LOG << "Invalid runtime stage registration.";
    return;
  }
  const auto key = ShaderKey{name, stage};
  WriterLock lock(functions_mutex_);
  if (functions_.count(key) != 0) {
    VALIDATION_LOG << "Runtime stage named " << name
                   << " has already been registered.";
    return;
  }
  functions_[key] = std::shared_ptr<ShaderFunctionD3D11>(
      new ShaderFunctionD3D11(library_id_,                                  //
                              stage,                                        //
                              D3D11ShaderNameToShaderKeyName(name, stage),  //
                              code                                          //
                              ));
  auto_fail.Release();
  callback(true);
}

// |ShaderLibrary|
void ShaderLibraryD3D11::UnregisterFunction(std::string name,
                                            ShaderStage stage) {
  WriterLock lock(functions_mutex_);

  const auto key = ShaderKey{name, stage};

  auto found = functions_.find(key);
  if (found == functions_.end()) {
    VALIDATION_LOG << "Library function named " << name
                   << " was not found, so it couldn't be unregistered.";
    return;
  }

  functions_.erase(found);
}

}  // namespace impeller
