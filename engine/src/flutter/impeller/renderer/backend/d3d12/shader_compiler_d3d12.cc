// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"

#include <cstring>
#include <sstream>
#include <vector>

#include "flutter/fml/file.h"
#include "flutter/fml/mapping.h"

#include "flutter/fml/hash_combine.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"

namespace impeller {

std::shared_ptr<ShaderCompilerD3D12> ShaderCompilerD3D12::Create(
    fml::UniqueFD cache_directory) {
  auto compiler = std::shared_ptr<ShaderCompilerD3D12>(
      new ShaderCompilerD3D12(std::move(cache_directory)));
  if (!compiler->IsValid()) {
    return nullptr;
  }
  return compiler;
}

ShaderCompilerD3D12::ShaderCompilerD3D12(fml::UniqueFD cache_directory)
    : cache_directory_(std::move(cache_directory)) {
  // Bytecode blobs keep their vtables in the compiler DLL and outlive this
  // object (pipelines hold them), so the module is never unloaded.
  HMODULE module = ::LoadLibraryW(L"d3dcompiler_47.dll");
  if (!module) {
    VALIDATION_LOG << "Could not load d3dcompiler_47.dll.";
    return;
  }
  library_ = fml::NativeLibrary::CreateWithHandle(
      module, /*close_handle_when_done=*/false);
  if (!library_) {
    VALIDATION_LOG << "Could not wrap d3dcompiler_47.dll.";
    return;
  }
  auto proc = library_->ResolveFunction<pD3DCompile>("D3DCompile");
  if (!proc.has_value()) {
    VALIDATION_LOG << "d3dcompiler_47.dll has no D3DCompile.";
    return;
  }
  compile_ = proc.value();
  // Cached bytecode is handed back in blobs so pipelines never see the
  // difference. Without this entry point the disk cache is read only.
  if (auto create_blob =
          library_->ResolveFunction<CreateBlobProc>("D3DCreateBlob");
      create_blob.has_value()) {
    create_blob_ = create_blob.value();
  }
}

namespace {

/// A cache file holds the key it was written for, so a hash collision reads
/// as a miss rather than as the wrong shader.
std::string CacheFileName(const std::string& key) {
  std::stringstream stream;
  stream << "shader_" << std::hex << std::hash<std::string>{}(key) << ".dxbc";
  return stream.str();
}

}  // namespace

ComPtr<ID3DBlob> ShaderCompilerD3D12::LoadFromDisk(
    const std::string& key) const {
  if (!cache_directory_.is_valid() || !create_blob_) {
    return nullptr;
  }
  auto mapping =
      fml::FileMapping::CreateReadOnly(cache_directory_, CacheFileName(key));
  if (!mapping || mapping->GetSize() < sizeof(uint32_t)) {
    return nullptr;
  }
  const uint8_t* data = mapping->GetMapping();
  uint32_t key_length = 0u;
  std::memcpy(&key_length, data, sizeof(key_length));
  const size_t header = sizeof(key_length) + key_length;
  if (key_length != key.size() || mapping->GetSize() <= header ||
      std::memcmp(data + sizeof(key_length), key.data(), key_length) != 0) {
    return nullptr;
  }
  const size_t bytecode_size = mapping->GetSize() - header;
  ComPtr<ID3DBlob> blob;
  if (FAILED(create_blob_(bytecode_size, &blob))) {
    return nullptr;
  }
  std::memcpy(blob->GetBufferPointer(), data + header, bytecode_size);
  return blob;
}

void ShaderCompilerD3D12::SaveToDisk(const std::string& key,
                                     ID3DBlob* bytecode) const {
  if (!cache_directory_.is_valid() || !bytecode) {
    return;
  }
  const uint32_t key_length = static_cast<uint32_t>(key.size());
  std::vector<uint8_t> file;
  file.reserve(sizeof(key_length) + key.size() + bytecode->GetBufferSize());
  file.insert(
      file.end(), reinterpret_cast<const uint8_t*>(&key_length),
      reinterpret_cast<const uint8_t*>(&key_length) + sizeof(key_length));
  file.insert(file.end(), key.begin(), key.end());
  const auto* code = static_cast<const uint8_t*>(bytecode->GetBufferPointer());
  file.insert(file.end(), code, code + bytecode->GetBufferSize());
  fml::NonOwnedMapping mapping(file.data(), file.size());
  const std::string name = CacheFileName(key);
  // Two pipelines compiling the same shader at once both reach here; the
  // second write loses the rename and the file it wanted is already there.
  if (!fml::WriteAtomically(cache_directory_, name.c_str(), mapping) &&
      !fml::FileExists(cache_directory_, name.c_str())) {
    VALIDATION_LOG << "Could not write a shader to the cache directory.";
  }
}

ShaderCompilerD3D12::~ShaderCompilerD3D12() = default;

bool ShaderCompilerD3D12::IsValid() const {
  return compile_ != nullptr;
}

static const char* ProfileForStage(ShaderStage stage) {
  switch (stage) {
    case ShaderStage::kVertex:
      return "vs_5_1";
    case ShaderStage::kFragment:
      return "ps_5_1";
    case ShaderStage::kCompute:
      return "cs_5_1";
    case ShaderStage::kUnknown:
      return nullptr;
  }
  return nullptr;
}

ComPtr<ID3DBlob> ShaderCompilerD3D12::Compile(
    const ShaderFunctionD3D12& function,
    const std::vector<Macro>& macros,
    std::string* error) {
  return Compile(function.GetSource(), function.GetName(),
                 function.GetEntryPoint(), function.GetStage(), macros, error);
}

ComPtr<ID3DBlob> ShaderCompilerD3D12::Compile(const std::string& source,
                                              const std::string& source_name,
                                              const std::string& entry_point,
                                              ShaderStage stage,
                                              const std::vector<Macro>& macros,
                                              std::string* error) {
  if (!compile_) {
    if (error) {
      *error = "The shader compiler is unavailable.";
    }
    return nullptr;
  }
  const char* profile = ProfileForStage(stage);
  if (!profile) {
    if (error) {
      *error = "Unknown shader stage.";
    }
    return nullptr;
  }

  UINT flags = D3DCOMPILE_OPTIMIZATION_LEVEL3;
#ifdef IMPELLER_DEBUG
  flags |= D3DCOMPILE_DEBUG;
#endif  // IMPELLER_DEBUG

  std::stringstream key_stream;
  key_stream << profile << '|' << entry_point << '|' << flags << '|';
  for (const auto& macro : macros) {
    key_stream << macro.name << '=' << macro.value << ';';
  }
  key_stream << '|' << fml::HashCombine(source) << '|' << source.size();
  const std::string key = key_stream.str();

  {
    Lock lock(cache_mutex_);
    auto found = cache_.find(key);
    if (found != cache_.end()) {
      return found->second;
    }
  }
  if (ComPtr<ID3DBlob> cached = LoadFromDisk(key)) {
    Lock lock(cache_mutex_);
    cache_[key] = cached;
    return cached;
  }

  TRACE_EVENT1("impeller", "D3DCompile", "shader", source_name.c_str());

  std::vector<D3D_SHADER_MACRO> d3d_macros;
  d3d_macros.reserve(macros.size() + 1u);
  for (const auto& macro : macros) {
    d3d_macros.push_back({macro.name.c_str(), macro.value.c_str()});
  }
  d3d_macros.push_back({nullptr, nullptr});

  ComPtr<ID3DBlob> bytecode;
  ComPtr<ID3DBlob> errors;
  const HRESULT result = compile_(
      source.data(), source.size(), source_name.c_str(), d3d_macros.data(),
      nullptr, entry_point.c_str(), profile, flags, 0, &bytecode, &errors);
  if (FAILED(result)) {
    if (error) {
      std::stringstream stream;
      stream << "Could not compile " << source_name << " (" << profile
             << "): " << HResultToString(result);
      if (errors) {
        stream << "\n"
               << std::string(
                      static_cast<const char*>(errors->GetBufferPointer()),
                      errors->GetBufferSize());
      }
      *error = stream.str();
    }
    return nullptr;
  }

  SaveToDisk(key, bytecode.Get());
  Lock lock(cache_mutex_);
  cache_[key] = bytecode;
  return bytecode;
}

}  // namespace impeller
