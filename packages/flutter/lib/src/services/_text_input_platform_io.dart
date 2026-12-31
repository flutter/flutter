// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import '_text_input_platform_macos.dart';
import 'text_input.dart';

/// Creates the default [TextInputPlatform] for the current platform.
///
/// Uses [MacOSTextInputPlatform] on macOS when running inside a native engine
/// (i.e. when [PlatformDispatcher.engineId] is non-null), and
/// [MethodChannelTextInputPlatform] otherwise.
TextInputPlatform createDefaultTextInputPlatform() {
  if (Platform.isMacOS && PlatformDispatcher.instance.engineId != null) {
    return MacOSTextInputPlatform();
  }
  return MethodChannelTextInputPlatform();
}
