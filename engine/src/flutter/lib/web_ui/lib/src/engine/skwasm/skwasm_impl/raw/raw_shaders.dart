// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@DefaultAsset('skwasm')
library skwasm_impl;

import 'dart:ffi';

import 'package:ui/src/engine/skwasm/skwasm_impl.dart';

final class RawShader extends Opaque {}

typedef ShaderHandle = Pointer<RawShader>;

final class RawRuntimeEffect extends Opaque {}

typedef RuntimeEffectHandle = Pointer<RawRuntimeEffect>;

final class RawUniformData extends Opaque {}

typedef UniformDataHandle = Pointer<RawUniformData>;

@Native<ShaderHandle Function(RawPointArray, RawColorArray, Pointer<Float>, Int, Int, RawMatrix33)>(
  symbol: 'shader_createLinearGradient',
  isLeaf: true,
)
external ShaderHandle shaderCreateLinearGradient(
  RawPointArray endPoints, // two points
  RawColorArray colors,
  Pointer<Float> stops, // Can be nullptr
  int count, // Number of stops/colors
  int tileMode,
  RawMatrix33 matrix, // Can be nullptr
);

@Native<
  ShaderHandle Function(Float, Float, Float, RawColorArray, Pointer<Float>, Int, Int, RawMatrix33)
>(symbol: 'shader_createRadialGradient', isLeaf: true)
external ShaderHandle shaderCreateRadialGradient(
  double centerX,
  double centerY,
  double radius,
  RawColorArray colors,
  Pointer<Float> stops,
  int count,
  int tileMode,
  RawMatrix33 localMatrix,
);

@Native<
  ShaderHandle Function(
    RawPointArray,
    Float,
    Float,
    RawColorArray,
    Pointer<Float>,
    Int,
    Int,
    RawMatrix33,
  )
>(symbol: 'shader_createConicalGradient', isLeaf: true)
external ShaderHandle shaderCreateConicalGradient(
  RawPointArray endPoints, // Two points,
  double startRadius,
  double endRadius,
  RawColorArray colors,
  Pointer<Float> stops,
  int count,
  int tileMode,
  RawMatrix33 localMatrix,
);

@Native<
  ShaderHandle Function(
    Float,
    Float,
    RawColorArray,
    Pointer<Float>,
    Int,
    Int,
    Float,
    Float,
    RawMatrix33,
  )
>(symbol: 'shader_createSweepGradient', isLeaf: true)
external ShaderHandle shaderCreateSweepGradient(
  double centerX,
  double centerY,
  RawColorArray colors,
  Pointer<Float> stops,
  int count,
  int tileMode,
  double startAngle,
  double endAngle,
  RawMatrix33 localMatrix,
);

@Native<Void Function(ShaderHandle)>(symbol: 'shader_dispose', isLeaf: true)
external void shaderDispose(ShaderHandle handle);

/// Compiles [source] into a runtime effect.
///
/// Returns `nullptr` if [source] does not compile. In that case, if [errorOut]
/// is not `nullptr`, it is set to a newly allocated string holding the compiler
/// error, which the caller must free with `skStringFree`.
@Native<RuntimeEffectHandle Function(SkStringHandle, Pointer<SkStringHandle>)>(
  symbol: 'runtimeEffect_create',
  isLeaf: true,
)
external RuntimeEffectHandle runtimeEffectCreate(
  SkStringHandle source,
  Pointer<SkStringHandle> errorOut,
);

@Native<Void Function(RuntimeEffectHandle)>(symbol: 'runtimeEffect_dispose', isLeaf: true)
external void runtimeEffectDispose(RuntimeEffectHandle handle);

@Native<Size Function(RuntimeEffectHandle)>(symbol: 'runtimeEffect_getUniformSize', isLeaf: true)
external int runtimeEffectGetUniformSize(RuntimeEffectHandle handle);

@Native<ShaderHandle Function(RuntimeEffectHandle, UniformDataHandle, Pointer<ShaderHandle>, Size)>(
  symbol: 'shader_createRuntimeEffectShader',
  isLeaf: true,
)
external ShaderHandle shaderCreateRuntimeEffectShader(
  RuntimeEffectHandle runtimeEffect,
  UniformDataHandle uniforms,
  Pointer<ShaderHandle> childShaders,
  int childCount,
);

@Native<ShaderHandle Function(ImageHandle, Int, Int, Int, RawMatrix33)>(
  symbol: 'shader_createFromImage',
  isLeaf: true,
)
external ShaderHandle shaderCreateFromImage(
  ImageHandle handle,
  int tileModeX,
  int tileModeY,
  int quality,
  RawMatrix33 localMatrix,
);

@Native<UniformDataHandle Function(Int)>(symbol: 'uniformData_create')
external UniformDataHandle uniformDataCreate(int size);

@Native<Void Function(UniformDataHandle)>(symbol: 'uniformData_dispose')
external void uniformDataDispose(UniformDataHandle handle);

@Native<Pointer<Void> Function(UniformDataHandle)>(symbol: 'uniformData_getPointer')
external Pointer<Void> uniformDataGetPointer(UniformDataHandle handle);
