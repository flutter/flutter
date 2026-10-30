// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"

#include <cctype>
#include <cstdlib>
#include <string_view>

#include "impeller/base/validation.h"

namespace impeller {

static bool IsIdentifierChar(char c) {
  return std::isalnum(static_cast<unsigned char>(c)) || c == '_';
}

static bool IsIdentifierStart(char c) {
  return std::isalpha(static_cast<unsigned char>(c)) || c == '_';
}

static std::string_view TrimLeft(std::string_view text) {
  size_t i = 0;
  while (i < text.size() && std::isspace(static_cast<unsigned char>(text[i]))) {
    i++;
  }
  return text.substr(i);
}

/// Reads an unsigned integer at the start of `text`, advancing it.
static bool ReadNumber(std::string_view& text, uint32_t& value) {
  text = TrimLeft(text);
  size_t i = 0;
  while (i < text.size() && std::isdigit(static_cast<unsigned char>(text[i]))) {
    i++;
  }
  if (i == 0) {
    return false;
  }
  value = static_cast<uint32_t>(
      std::strtoul(std::string(text.substr(0, i)).c_str(), nullptr, 10));
  text = text.substr(i);
  return true;
}

/// The type keyword of the declaration that ends at `end`, which points at the
/// `:` before `register`. Declarations look like `Type<...> name :
/// register(...)` or `cbuffer Name : register(...)`.
static std::string_view DeclarationType(std::string_view hlsl, size_t end) {
  // Back up to the start of the line.
  size_t line_start = hlsl.rfind('\n', end);
  line_start = line_start == std::string_view::npos ? 0 : line_start + 1;
  std::string_view line = TrimLeft(hlsl.substr(line_start, end - line_start));
  size_t i = 0;
  while (i < line.size() && IsIdentifierChar(line[i])) {
    i++;
  }
  return line.substr(0, i);
}

std::vector<ShaderResourceD3D12> ParseShaderResourcesD3D12(
    const std::string& source) {
  std::vector<ShaderResourceD3D12> resources;
  const std::string_view hlsl(source);
  static constexpr std::string_view kRegister = "register(";
  size_t position = 0;
  while ((position = hlsl.find(kRegister, position)) !=
         std::string_view::npos) {
    const size_t keyword = position;
    position += kRegister.size();

    // The declaration precedes `: register(`.
    size_t colon = keyword;
    while (colon > 0 && hlsl[colon - 1] != ':') {
      if (hlsl[colon - 1] == '\n') {
        colon = 0;
        break;
      }
      colon--;
    }
    if (colon == 0) {
      continue;
    }
    const std::string_view type = DeclarationType(hlsl, colon - 1);
    if (type.empty()) {
      continue;
    }

    std::string_view rest = TrimLeft(hlsl.substr(position));
    if (rest.empty()) {
      break;
    }
    const char reg_class = rest[0];
    rest = rest.substr(1);
    ShaderResourceD3D12 resource;
    if (!ReadNumber(rest, resource.shader_register)) {
      continue;
    }
    rest = TrimLeft(rest);
    if (!rest.empty() && rest[0] == ',') {
      rest = TrimLeft(rest.substr(1));
      static constexpr std::string_view kSpace = "space";
      if (rest.substr(0, kSpace.size()) == kSpace) {
        rest = rest.substr(kSpace.size());
        ReadNumber(rest, resource.register_space);
      }
    }

    const bool is_buffer = type.find("Buffer") != std::string_view::npos;
    switch (reg_class) {
      case 'b':
        resource.kind = ShaderResourceD3D12::Kind::kConstantBuffer;
        break;
      case 't':
        resource.kind = is_buffer ? ShaderResourceD3D12::Kind::kBufferSRV
                                  : ShaderResourceD3D12::Kind::kTextureSRV;
        break;
      case 'u':
        resource.kind = is_buffer ? ShaderResourceD3D12::Kind::kBufferUAV
                                  : ShaderResourceD3D12::Kind::kTextureUAV;
        break;
      case 's':
        resource.kind = ShaderResourceD3D12::Kind::kSampler;
        break;
      default:
        continue;
    }
    resources.push_back(resource);
  }
  return resources;
}

std::string ParseEntryPointD3D12(const std::string& source) {
  // SPIRV-Cross writes every function definition at column zero as
  // `ReturnType name(args)` and the entry point last. Attributes such as
  // `[numthreads(...)]` sit on the line before. Keep the last such line.
  const std::string_view hlsl(source);
  std::string entry;
  size_t line_start = 0;
  while (line_start < hlsl.size()) {
    size_t line_end = hlsl.find('\n', line_start);
    if (line_end == std::string_view::npos) {
      line_end = hlsl.size();
    }
    const std::string_view line =
        hlsl.substr(line_start, line_end - line_start);
    line_start = line_end + 1;
    if (line.empty() || !IsIdentifierStart(line[0])) {
      continue;
    }
    const size_t paren = line.find('(');
    if (paren == std::string_view::npos || line.back() == ';') {
      continue;
    }
    // Walk back from the parenthesis over the name and require a return type
    // before it, which rules out statements like `return foo(` inside bodies
    // (those are indented anyway) and declarations like `cbuffer X`.
    size_t name_end = paren;
    while (name_end > 0 &&
           std::isspace(static_cast<unsigned char>(line[name_end - 1]))) {
      name_end--;
    }
    size_t name_start = name_end;
    while (name_start > 0 && IsIdentifierChar(line[name_start - 1])) {
      name_start--;
    }
    if (name_start == name_end || name_start == 0) {
      continue;
    }
    const std::string_view before = line.substr(0, name_start);
    if (TrimLeft(before).empty()) {
      continue;
    }
    entry = std::string(line.substr(name_start, name_end - name_start));
  }
  return entry;
}

static std::array<uint32_t, 3> ParseThreadGroupSize(const std::string& source) {
  static constexpr std::string_view kNumThreads = "[numthreads(";
  const std::string_view hlsl(source);
  const size_t position = hlsl.find(kNumThreads);
  if (position == std::string_view::npos) {
    return {0u, 0u, 0u};
  }
  std::string_view rest = hlsl.substr(position + kNumThreads.size());
  std::array<uint32_t, 3> size = {0u, 0u, 0u};
  for (size_t i = 0; i < 3; i++) {
    if (!ReadNumber(rest, size[i])) {
      return {0u, 0u, 0u};
    }
    rest = TrimLeft(rest);
    if (!rest.empty() && rest[0] == ',') {
      rest = rest.substr(1);
    }
  }
  return size;
}

ShaderFunctionD3D12::ShaderFunctionD3D12(
    UniqueID parent_library_id,
    std::string name,
    ShaderStage stage,
    std::shared_ptr<const fml::Mapping> source)
    : ShaderFunction(parent_library_id, std::move(name), stage) {
  if (!source || source->GetSize() == 0u) {
    return;
  }
  source_.assign(reinterpret_cast<const char*>(source->GetMapping()),
                 source->GetSize());
  entry_point_ = ParseEntryPointD3D12(source_);
  if (entry_point_.empty()) {
    VALIDATION_LOG << "Could not find the entry point of shader " << GetName();
    source_.clear();
    return;
  }
  resources_ = ParseShaderResourcesD3D12(source_);
  if (stage == ShaderStage::kCompute) {
    thread_group_size_ = ParseThreadGroupSize(source_);
  }
}

ShaderFunctionD3D12::~ShaderFunctionD3D12() = default;

bool ShaderFunctionD3D12::IsValid() const {
  return !source_.empty();
}

const std::string& ShaderFunctionD3D12::GetSource() const {
  return source_;
}

const std::string& ShaderFunctionD3D12::GetEntryPoint() const {
  return entry_point_;
}

const std::vector<ShaderResourceD3D12>& ShaderFunctionD3D12::GetResources()
    const {
  return resources_;
}

const std::array<uint32_t, 3>& ShaderFunctionD3D12::GetThreadGroupSize() const {
  return thread_group_size_;
}

}  // namespace impeller
