// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Preloaded into the X server the build runs for a browser's tests
// (browser_launcher.bzl's display_launcher). The server starts its keymap
// compiler, xkbcomp, from the directory compiled into it, /usr/bin, and
// stops when there is none ("Failed to activate virtual core keyboard"), as
// on a machine without X's utilities: a remote worker. It keeps that
// directory in a variable it exports, XkbBinDirectory; this sets the
// variable from XVFB_XKB_BIN_DIRECTORY before the server's main runs, so
// that the compiler is the build's too.

#include <stdlib.h>

// Weak: the server's children inherit LD_PRELOAD (the shell it runs xkbcomp
// through, and xkbcomp), and they have no such variable.
extern const char* XkbBinDirectory __attribute__((weak));

__attribute__((constructor)) static void SetXkbBinDirectory(void) {
  const char* directory = getenv("XVFB_XKB_BIN_DIRECTORY");
  if (&XkbBinDirectory != NULL && directory != NULL && directory[0] != '\0') {
    XkbBinDirectory = directory;
  }
}
