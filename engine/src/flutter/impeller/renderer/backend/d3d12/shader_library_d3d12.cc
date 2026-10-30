// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/shader_library_d3d12.h"

#include <sstream>

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"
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

/// Archive names are the shader's stem. Reflection headers refer to the
/// function by the stage qualified name every backend shares.
static std::string ArchiveNameToShaderKeyName(const std::string& name,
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

ShaderLibraryD3D12::ShaderLibraryD3D12(
    const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries_data) {
  TRACE_EVENT0("impeller", "CreateShaderLibrary");
  bool success = true;
  auto iterator = [&](auto type,         //
                      const auto& name,  //
                      const auto& code   //
                      ) -> bool {
    const auto stage = ToShaderStage(type);
    if (!RegisterFunction(ArchiveNameToShaderKeyName(name, stage), stage,
                          code)) {
      success = false;
      return false;
    }
    return true;
  };
  for (const auto& library_data : shader_libraries_data) {
    auto archive = ShaderArchive::Create(library_data);
    if (!archive.ok()) {
      VALIDATION_LOG << "Could not read shader archive: "
                     << archive.status().ToString();
      return;
    }
    archive->IterateAllShaders(iterator);
  }
  if (!success) {
    VALIDATION_LOG << "Could not register all shaders in the archives.";
    return;
  }
  is_valid_ = true;
}

ShaderLibraryD3D12::~ShaderLibraryD3D12() = default;

bool ShaderLibraryD3D12::IsValid() const {
  return is_valid_;
}

std::shared_ptr<const ShaderFunction> ShaderLibraryD3D12::GetFunction(
    std::string_view name,
    ShaderStage stage) {
  ReaderLock lock(functions_mutex_);
  const auto key = ShaderKey{name, stage};
  auto found = functions_.find(key);
  if (found != functions_.end()) {
    return found->second;
  }
  return nullptr;
}

void ShaderLibraryD3D12::RegisterFunction(std::string name,
                                          ShaderStage stage,
                                          std::shared_ptr<fml::Mapping> code,
                                          RegistrationCallback callback) {
  const auto result = RegisterFunction(name, stage, code);
  if (callback) {
    callback(result);
  }
}

static bool LooksLikeHLSL(const fml::Mapping& mapping) {
  if (mapping.GetSize() < 4u) {
    return false;
  }
  // SPIR-V starts with a magic word and DXBC with "DXBC". Anything else is
  // taken as text.
  const uint8_t* bytes = mapping.GetMapping();
  const uint32_t kSPIRVMagic = 0x07230203;
  uint32_t head = 0u;
  ::memcpy(&head, bytes, sizeof(head));
  if (head == kSPIRVMagic) {
    return false;
  }
  if (bytes[0] == 'D' && bytes[1] == 'X' && bytes[2] == 'B' &&
      bytes[3] == 'C') {
    return false;
  }
  return true;
}

bool ShaderLibraryD3D12::RegisterFunction(
    const std::string& name,
    ShaderStage stage,
    const std::shared_ptr<fml::Mapping>& code) {
  if (!code) {
    return false;
  }
  if (!LooksLikeHLSL(*code)) {
    VALIDATION_LOG << "Shader " << name << " is not HLSL text.";
    return false;
  }
  auto function = std::shared_ptr<ShaderFunctionD3D12>(
      new ShaderFunctionD3D12(library_id_, name, stage, code));
  if (!function->IsValid()) {
    VALIDATION_LOG << "Could not parse shader " << name << ".";
    return false;
  }
  WriterLock lock(functions_mutex_);
  functions_[ShaderKey{name, stage}] = std::move(function);
  return true;
}

void ShaderLibraryD3D12::UnregisterFunction(std::string name,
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
