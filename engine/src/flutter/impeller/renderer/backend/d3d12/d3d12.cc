// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/d3d12.h"

#include <sstream>

namespace impeller {

std::string HResultToString(HRESULT result) {
  std::stringstream stream;
  stream << "0x" << std::hex << static_cast<unsigned long>(result);
  char* buffer = nullptr;
  const DWORD length = ::FormatMessageA(
      FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
          FORMAT_MESSAGE_IGNORE_INSERTS,
      nullptr, static_cast<DWORD>(result),
      MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
      reinterpret_cast<LPSTR>(&buffer), 0, nullptr);
  if (length > 0 && buffer) {
    std::string message(buffer, length);
    while (!message.empty() &&
           (message.back() == '\n' || message.back() == '\r' ||
            message.back() == ' ')) {
      message.pop_back();
    }
    stream << " (" << message << ")";
  }
  if (buffer) {
    ::LocalFree(buffer);
  }
  return stream.str();
}

}  // namespace impeller
