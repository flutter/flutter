// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

// A shared interface for shaders for which you can acquire a native handle.
abstract class SkwasmShader implements BackendShader {
  ShaderHandle get handle;
}

class SkwasmGradient extends BackendGradient implements SkwasmShader {
  SkwasmGradient.linear(
    Float32List endPoints,
    Uint32List colors,
    Float32List? colorStops,
    ui.TileMode tileMode,
    Float32List? matrix4,
  ) {
    withStackScope((StackScope scope) {
      final Pointer<Float> nativeEndPoints = scope.convertFloat32ListToNative(endPoints);
      final RawColorArray nativeColors = scope.convertUint32ListToNative(colors);
      final Pointer<Float> stops = colorStops != null
          ? scope.convertFloat32ListToNative(colorStops)
          : nullptr;
      final Pointer<Float> matrix = matrix4 != null
          ? scope.convertMatrix4toSkMatrix(matrix4)
          : nullptr;
      _handle = shaderCreateLinearGradient(
        nativeEndPoints,
        nativeColors,
        stops,
        colors.length,
        tileMode.index,
        matrix,
      );
    });
  }

  SkwasmGradient.radial(
    double centerX,
    double centerY,
    double radius,
    Uint32List colors,
    Float32List? colorStops,
    ui.TileMode tileMode,
    Float32List? matrix4,
  ) {
    withStackScope((StackScope scope) {
      final RawColorArray rawColors = scope.convertUint32ListToNative(colors);
      final Pointer<Float> rawStops = colorStops != null
          ? scope.convertFloat32ListToNative(colorStops)
          : nullptr;
      final Pointer<Float> matrix = matrix4 != null
          ? scope.convertMatrix4toSkMatrix(matrix4)
          : nullptr;
      _handle = shaderCreateRadialGradient(
        centerX,
        centerY,
        radius,
        rawColors,
        rawStops,
        colors.length,
        tileMode.index,
        matrix,
      );
    });
  }

  SkwasmGradient.conical(
    double startX,
    double startY,
    double startRadius,
    double endX,
    double endY,
    double endRadius,
    Uint32List colors,
    Float32List? colorStops,
    ui.TileMode tileMode,
    Float32List? matrix4,
  ) {
    withStackScope((StackScope scope) {
      final Pointer<Float> endPoints = scope.allocFloatArray(4);
      endPoints[0] = startX;
      endPoints[1] = startY;
      endPoints[2] = endX;
      endPoints[3] = endY;

      final RawColorArray rawColors = scope.convertUint32ListToNative(colors);
      final Pointer<Float> rawStops = colorStops != null
          ? scope.convertFloat32ListToNative(colorStops)
          : nullptr;
      final Pointer<Float> matrix = matrix4 != null
          ? scope.convertMatrix4toSkMatrix(matrix4)
          : nullptr;
      _handle = shaderCreateConicalGradient(
        endPoints,
        startRadius,
        endRadius,
        rawColors,
        rawStops,
        colors.length,
        tileMode.index,
        matrix,
      );
    });
  }

  SkwasmGradient.sweep(
    double centerX,
    double centerY,
    Uint32List colors,
    Float32List? colorStops,
    ui.TileMode tileMode,
    double startAngle,
    double endAngle,
    Float32List? matrix4,
  ) {
    withStackScope((StackScope scope) {
      final RawColorArray rawColors = scope.convertUint32ListToNative(colors);
      final Pointer<Float> rawStops = colorStops != null
          ? scope.convertFloat32ListToNative(colorStops)
          : nullptr;
      final Pointer<Float> matrix = matrix4 != null
          ? scope.convertMatrix4toSkMatrix(matrix4)
          : nullptr;
      _handle = shaderCreateSweepGradient(
        centerX,
        centerY,
        rawColors,
        rawStops,
        colors.length,
        tileMode.index,
        ui.toDegrees(startAngle),
        ui.toDegrees(endAngle),
        matrix,
      );
    });
  }

  ShaderHandle? _handle;

  @override
  ShaderHandle get handle => _handle!;

  @override
  void dispose() {
    if (_handle != null) {
      shaderDispose(_handle!);
      _handle = null;
    }
  }

  @override
  bool get debugDisposed => _handle == null;
}

class SkwasmImageShader extends BackendImageShader implements SkwasmShader {
  SkwasmImageShader(
    SkwasmImage image,
    ui.TileMode tmx,
    ui.TileMode tmy,
    Float64List? matrix4,
    ui.FilterQuality filterQuality,
  ) {
    withStackScope((StackScope scope) {
      final RawMatrix33 matrix = matrix4 != null
          ? scope.convertMatrix4toSkMatrix(matrix4)
          : nullptr;
      _handle = shaderCreateFromImage(
        image.handle,
        tmx.index,
        tmy.index,
        filterQuality.index,
        matrix,
      );
    });
  }

  ShaderHandle? _handle;

  @override
  ShaderHandle get handle => _handle!;

  @override
  void dispose() {
    if (_handle != null) {
      shaderDispose(_handle!);
      _handle = null;
    }
  }

  @override
  bool get debugDisposed => _handle == null;
}

/// A compiled Skwasm runtime effect backing a [ui.FragmentProgram].
class SkwasmFragmentProgram implements BackendFragmentProgram {
  SkwasmFragmentProgram._(this._handle);

  /// Compiles [source], throwing an [Exception] like native `dart:ui` if it is
  /// not valid SkSL.
  factory SkwasmFragmentProgram.fromSource(String source) {
    // Throw only after withStackScope returns, because it does not restore the
    // stack if its callback throws.
    final (RuntimeEffectHandle handle, String? errorText) = withStackScope((StackScope scope) {
      final Pointer<SkStringHandle> errorOut = scope.allocPointerArray(1).cast<SkStringHandle>();
      errorOut.value = nullptr;
      final SkStringHandle sourceHandle = skStringFromDartString(source);
      final RuntimeEffectHandle handle;
      try {
        handle = runtimeEffectCreate(sourceHandle, errorOut);
      } finally {
        skStringFree(sourceHandle);
      }
      final SkStringHandle errorHandle = errorOut.value;
      String? errorText;
      if (errorHandle != nullptr) {
        try {
          errorText = skStringToDartString(errorHandle);
        } finally {
          skStringFree(errorHandle);
        }
      }
      return (handle, errorText);
    });
    if (handle == nullptr) {
      throw Exception('Invalid SkSL:\n$source\nSkSL Error:\n${errorText ?? ''}');
    }
    return SkwasmFragmentProgram._(handle);
  }

  RuntimeEffectHandle? _handle;

  @override
  BackendShader createShader(Float32List floats, List<BackendImageShader> samplers) {
    final RuntimeEffectHandle handle = _handle!;
    final int uniformByteSize = runtimeEffectGetUniformSize(handle);
    // Each shader gets its own copy of the uniforms. The native shader retains
    // the copy, so it is safe to release this handle once the shader exists,
    // and later uniform changes cannot affect shaders already drawn.
    final UniformDataHandle uniformData = uniformDataCreate(uniformByteSize);
    try {
      final Pointer<Float> uniformFloats = uniformDataGetPointer(uniformData).cast<Float>();
      // Web Impeller reports a uniform size of 0, so never write past it.
      final int floatCopyCount = math.min(floats.length, uniformByteSize ~/ 4);
      for (var i = 0; i < floatCopyCount; i++) {
        uniformFloats[i] = floats[i];
      }
      final ShaderHandle shaderHandle = samplers.isEmpty
          ? shaderCreateRuntimeEffectShader(handle, uniformData, nullptr, 0)
          : withStackScope((StackScope scope) {
              final Pointer<ShaderHandle> childShaders = scope
                  .allocPointerArray(samplers.length)
                  .cast<ShaderHandle>();
              for (var i = 0; i < samplers.length; i++) {
                childShaders[i] = (samplers[i] as SkwasmShader).handle;
              }
              return shaderCreateRuntimeEffectShader(
                handle,
                uniformData,
                childShaders,
                samplers.length,
              );
            });
      return SkwasmRuntimeEffectShader(shaderHandle);
    } finally {
      uniformDataDispose(uniformData);
    }
  }

  @override
  void dispose() {
    final RuntimeEffectHandle? handle = _handle;
    if (handle != null) {
      runtimeEffectDispose(handle);
      _handle = null;
    }
  }
}

/// An immutable Skwasm shader created from a [SkwasmFragmentProgram].
class SkwasmRuntimeEffectShader implements SkwasmShader {
  SkwasmRuntimeEffectShader(this._handle);

  ShaderHandle? _handle;

  @override
  bool get isGradient => false;

  @override
  ShaderHandle get handle => _handle!;

  @override
  bool get debugDisposed => _handle == null;

  @override
  void dispose() {
    final ShaderHandle? handle = _handle;
    if (handle != null) {
      shaderDispose(handle);
      _handle = null;
    }
  }
}
