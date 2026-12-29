// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:ui/ui.dart' as ui;

/// The base interface for native backend implementations of [ui.Shader].
abstract class BackendShader {
  /// Detaches and eagerly cleans up any native resources.
  void dispose();

  bool get isGradient => false;

  /// Whether [dispose] has been called on this shader.
  bool get debugDisposed;
}

/// The native backend representation of a [ui.Gradient].
abstract class BackendGradient extends BackendShader {
  @override
  bool get isGradient => true;
}

/// The native backend representation of a [ui.ImageShader].
abstract class BackendImageShader extends BackendShader {}

/// The native backend representation of a compiled [ui.FragmentProgram].
///
/// Uniform values are staged by the frontend; the backend only turns a
/// snapshot of them into an immutable [BackendShader].
abstract class BackendFragmentProgram {
  /// Creates an immutable shader from a snapshot of [floats] and [samplers].
  ///
  /// [floats] holds the float uniforms followed by the width and height of
  /// each sampler. The returned shader does not alias [floats], so later
  /// changes to [floats] do not affect it.
  BackendShader createShader(Float32List floats, List<BackendImageShader> samplers);

  /// Eagerly releases the native runtime effect.
  void dispose();
}
