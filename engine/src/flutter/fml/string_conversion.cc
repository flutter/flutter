// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/fml/string_conversion.h"

#include <cstdint>
#include <sstream>
#include <string>

namespace fml {

namespace {

constexpr char32_t kReplacementCharacter = 0xFFFD;

bool IsLeadingSurrogate(char32_t unit) {
  return (unit & 0xFFFFFC00) == 0xD800;
}

bool IsTrailingSurrogate(char32_t unit) {
  return (unit & 0xFFFFFC00) == 0xDC00;
}

void AppendUtf8(char32_t code_point, std::string& out) {
  if (code_point < 0x80) {
    out.push_back(static_cast<char>(code_point));
    return;
  }
  if (code_point < 0x800) {
    out.push_back(static_cast<char>(0xC0 | (code_point >> 6)));
  } else {
    if (code_point < 0x10000) {
      out.push_back(static_cast<char>(0xE0 | (code_point >> 12)));
    } else {
      out.push_back(static_cast<char>(0xF0 | (code_point >> 18)));
      out.push_back(static_cast<char>(0x80 | ((code_point >> 12) & 0x3F)));
    }
    out.push_back(static_cast<char>(0x80 | ((code_point >> 6) & 0x3F)));
  }
  out.push_back(static_cast<char>(0x80 | (code_point & 0x3F)));
}

// Decodes the code point at |index| and moves |index| past it. An ill-formed
// sequence yields U+FFFD and is skipped up to the first byte that breaks it.
char32_t DecodeUtf8(std::string_view string, size_t& index) {
  const uint8_t lead = static_cast<uint8_t>(string[index++]);
  if (lead < 0x80) {
    return lead;
  }
  size_t continuation_count;
  char32_t code_point;
  // The second byte is bounded more tightly after some lead bytes, which rules
  // out overlong forms, surrogates, and values above U+10FFFF.
  uint8_t lower = 0x80;
  uint8_t upper = 0xBF;
  if (lead >= 0xC2 && lead <= 0xDF) {
    continuation_count = 1;
    code_point = lead & 0x1F;
  } else if (lead >= 0xE0 && lead <= 0xEF) {
    continuation_count = 2;
    code_point = lead & 0x0F;
    lower = lead == 0xE0 ? 0xA0 : lower;
    upper = lead == 0xED ? 0x9F : upper;
  } else if (lead >= 0xF0 && lead <= 0xF4) {
    continuation_count = 3;
    code_point = lead & 0x07;
    lower = lead == 0xF0 ? 0x90 : lower;
    upper = lead == 0xF4 ? 0x8F : upper;
  } else {
    return kReplacementCharacter;
  }
  for (size_t i = 0; i < continuation_count; i++) {
    if (index == string.size()) {
      return kReplacementCharacter;
    }
    const uint8_t byte = static_cast<uint8_t>(string[index]);
    if (byte < lower || byte > upper) {
      return kReplacementCharacter;
    }
    code_point = (code_point << 6) | (byte & 0x3F);
    lower = 0x80;
    upper = 0xBF;
    index++;
  }
  return code_point;
}

}  // namespace

std::string Join(const std::vector<std::string>& vec, const char* delim) {
  std::stringstream res;
  for (size_t i = 0; i < vec.size(); ++i) {
    res << vec[i];
    if (i < vec.size() - 1) {
      res << delim;
    }
  }
  return res.str();
}

std::string Utf16ToUtf8(const std::u16string_view string) {
  std::string result;
  result.reserve(string.size());
  for (size_t i = 0; i < string.size(); i++) {
    char32_t code_point = string[i];
    if (IsLeadingSurrogate(code_point) && i + 1 < string.size() &&
        IsTrailingSurrogate(string[i + 1])) {
      code_point =
          0x10000 + ((code_point - 0xD800) << 10) + (string[++i] - 0xDC00);
    } else if (IsLeadingSurrogate(code_point) ||
               IsTrailingSurrogate(code_point)) {
      code_point = kReplacementCharacter;
    }
    AppendUtf8(code_point, result);
  }
  return result;
}

std::u16string Utf8ToUtf16(const std::string_view string) {
  std::u16string result;
  result.reserve(string.size());
  for (size_t i = 0; i < string.size();) {
    const char32_t code_point = DecodeUtf8(string, i);
    if (code_point < 0x10000) {
      result.push_back(static_cast<char16_t>(code_point));
    } else {
      const char32_t offset = code_point - 0x10000;
      result.push_back(static_cast<char16_t>(0xD800 + (offset >> 10)));
      result.push_back(static_cast<char16_t>(0xDC00 + (offset & 0x3FF)));
    }
  }
  return result;
}

std::string PathToUtf8(const std::filesystem::path& path) {
  const std::u8string path_u8 = path.u8string();
  return std::string(path_u8.begin(), path_u8.end());
}

}  // namespace fml
