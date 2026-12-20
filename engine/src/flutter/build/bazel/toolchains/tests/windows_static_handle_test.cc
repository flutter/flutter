// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// A directory handle that an object with static storage still owns when the
// program ends.
//
// On Windows fml keeps a table of its directory handles, itself a static
// object (fml/unique_fd.cc), and the release of every handle looks into it.
// The owner below is defined in the program's own file, which every link puts
// ahead of fml's: of the static objects that are constructed in the order of
// the link it is the first, so its handle is released after the last of them
// has been destroyed. If the table is among those, the release reads memory
// that was freed, and the program -- which has returned from main by then --
// ends with an access violation instead of main's result.
//
// So the test is the program's exit code, and all it does is open a
// directory. The engine's suites that make a Shell end the same way: the
// shader cache's static objects own directory handles to the end.

#include "flutter/fml/file.h"
#include "flutter/fml/unique_fd.h"

namespace {

// Static on purpose, against the style's rule for such objects: its
// destructor at the program's end is what is tested.
fml::UniqueFD g_directory;

}  // namespace

int main() {
  g_directory = fml::OpenDirectory(".", false, fml::FilePermission::kRead);
  return g_directory.is_valid() ? 0 : 1;
}
