// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/stage_linkage_d3d12.h"

#include <string_view>
#include <vector>

namespace impeller {

namespace {

struct StructBody {
  size_t begin = std::string::npos;
  size_t end = std::string::npos;

  bool IsValid() const { return begin != std::string::npos; }
};

/// Locates the member lines between `struct <name>` and the closing `};`.
StructBody FindStruct(const std::string& hlsl, std::string_view name) {
  StructBody body;
  const std::string header = "struct " + std::string(name);
  size_t at = hlsl.find(header);
  if (at == std::string::npos) {
    return body;
  }
  at = hlsl.find('{', at);
  if (at == std::string::npos) {
    return body;
  }
  // Skip the brace and the line break after it.
  at++;
  if (at < hlsl.size() && hlsl[at] == '\r') {
    at++;
  }
  if (at < hlsl.size() && hlsl[at] == '\n') {
    at++;
  }
  const size_t close = hlsl.find("};", at);
  if (close == std::string::npos) {
    return body;
  }
  body.begin = at;
  body.end = close;
  return body;
}

std::vector<std::string> SplitLines(std::string_view text) {
  std::vector<std::string> lines;
  size_t cursor = 0;
  while (cursor < text.size()) {
    size_t newline = text.find('\n', cursor);
    if (newline == std::string_view::npos) {
      newline = text.size() - 1;
    }
    lines.emplace_back(text.substr(cursor, newline - cursor + 1));
    cursor = newline + 1;
  }
  return lines;
}

/// The semantic of a member line, the text between `:` and `;`.
std::string_view SemanticOf(std::string_view line) {
  const size_t colon = line.rfind(':');
  if (colon == std::string_view::npos) {
    return {};
  }
  size_t start = colon + 1;
  while (start < line.size() && line[start] == ' ') {
    start++;
  }
  size_t end = line.find(';', start);
  if (end == std::string_view::npos) {
    end = line.size();
  }
  return line.substr(start, end - start);
}

}  // namespace

std::string AlignFragmentInputsD3D12(const std::string& vertex_hlsl,
                                     const std::string& fragment_hlsl) {
  const StructBody vertex_out = FindStruct(vertex_hlsl, "SPIRV_Cross_Output");
  const StructBody fragment_in = FindStruct(fragment_hlsl, "SPIRV_Cross_Input");
  if (!vertex_out.IsValid() || !fragment_in.IsValid()) {
    return fragment_hlsl;
  }

  const auto vertex_lines = SplitLines(
      std::string_view(vertex_hlsl)
          .substr(vertex_out.begin, vertex_out.end - vertex_out.begin));
  auto fragment_lines = SplitLines(
      std::string_view(fragment_hlsl)
          .substr(fragment_in.begin, fragment_in.end - fragment_in.begin));

  std::string aligned;
  std::vector<bool> consumed(fragment_lines.size(), false);
  for (const auto& vertex_line : vertex_lines) {
    const std::string_view semantic = SemanticOf(vertex_line);
    if (semantic.empty()) {
      continue;
    }
    bool matched = false;
    for (size_t i = 0; i < fragment_lines.size(); i++) {
      if (!consumed[i] && SemanticOf(fragment_lines[i]) == semantic) {
        aligned += fragment_lines[i];
        consumed[i] = true;
        matched = true;
        break;
      }
    }
    if (!matched) {
      aligned += vertex_line;
    }
  }
  // Anything the fragment shader declares that the vertex shader never writes
  // stays at the end, where it cannot shift a matched register.
  for (size_t i = 0; i < fragment_lines.size(); i++) {
    if (!consumed[i]) {
      aligned += fragment_lines[i];
    }
  }

  std::string result = fragment_hlsl;
  result.replace(fragment_in.begin, fragment_in.end - fragment_in.begin,
                 aligned);
  return result;
}

}  // namespace impeller
