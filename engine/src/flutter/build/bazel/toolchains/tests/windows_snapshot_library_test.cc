// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// A DLL made the way a Windows build makes the VM service's snapshot library
// -- an assembly compiled by itself, its object linked alone with /NOENTRY,
// so with neither an entry point nor the C runtime -- is opened the way the
// engine opens that library (runtime/dart_snapshot.cc: fml::NativeLibrary,
// then a symbol by its name), and the word its assembly holds is read through
// the name the assembly exports.
//
// The test is the program's exit code, and what it says of a failure.

#include <cstdint>
#include <cstring>
#include <filesystem>
#include <iostream>
#include <string>

#include "flutter/fml/native_library.h"

namespace {

// windows_snapshot_data.S has the two.
constexpr char kSymbol[] = "kFlutterWindowsSnapshotTestData";
constexpr uint32_t kWord = 0x464c5554;

}  // namespace

int main(int argc, char** argv) {
  if (argc != 2) {
    std::cerr << "usage: " << argv[0] << " <the DLL>" << std::endl;
    return 2;
  }
  // The file's whole name, with Windows' separators: the system looks for a
  // relative name in other directories before the working directory.
  const std::string path =
      std::filesystem::absolute(argv[1]).make_preferred().string();
  auto library = fml::NativeLibrary::Create(path.c_str());
  if (!library) {
    std::cerr << path << " does not load" << std::endl;
    return 1;
  }
  const uint8_t* data = library->ResolveSymbol(kSymbol);
  if (data == nullptr) {
    std::cerr << path << " exports no " << kSymbol << std::endl;
    return 1;
  }
  uint32_t word = 0;
  std::memcpy(&word, data, sizeof(word));
  if (word != kWord) {
    std::cerr << kSymbol << " begins with " << std::hex << word << ", not "
              << kWord << std::endl;
    return 1;
  }
  return 0;
}
