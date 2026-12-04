// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'text_input.dart';

/// Creates the default [TextInputPlatform] for web.
TextInputPlatform createDefaultTextInputPlatform() => MethodChannelTextInputPlatform();
