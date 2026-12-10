// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:typed_data';

class ShaderData {
  ShaderData({
    required this.source,
    required this.uniforms,
    required this.floatCount,
    required this.textureCount,
  });

  factory ShaderData.fromBytes(Uint8List data) {
    final String contents = utf8.decode(data);
    final Object? rawShaderData = json.decode(contents);
    if (rawShaderData is! Map<String, Object?>) {
      throw const FormatException('Invalid Shader Data');
    }
    final Object? root = rawShaderData['sksl'];
    if (root is! Map<String, Object?>) {
      throw const FormatException('Invalid Shader Data');
    }

    final Object? source = root['shader'];
    final Object? rawUniforms = root['uniforms'];
    if (source is! String || rawUniforms is! List<Object?>) {
      throw const FormatException('Invalid Shader Data');
    }

    final uniforms = List<UniformData>.filled(rawUniforms.length, UniformData.empty);

    var textureCount = 0;
    var floatCount = 0;
    var floatOffset = 0;
    for (var i = 0; i < rawUniforms.length; i += 1) {
      final Object? rawUniformData = rawUniforms[i];
      if (rawUniformData is! Map<String, Object?>) {
        throw const FormatException('Invalid Shader Data');
      }
      final Object? name = rawUniformData['name'];
      final Object? location = rawUniformData['location'];
      final Object? rawType = rawUniformData['type'];
      if (name is! String || location is! int || rawType is! int) {
        throw const FormatException('Invalid Shader Data');
      }
      final UniformType? type = uniformTypeFromJson(rawType);
      if (type == null) {
        throw const FormatException('Invalid Shader Data');
      }
      var uniformFloatCount = 0;
      if (type == UniformType.SampledImage) {
        textureCount += 1;
      } else {
        final Object? bitWidth = rawUniformData['bit_width'];

        final Object? arrayElements = rawUniformData['array_elements'];
        final Object? rows = rawUniformData['rows'];
        final Object? columns = rawUniformData['columns'];

        if (bitWidth is! int || rows is! int || arrayElements is! int || columns is! int) {
          throw const FormatException('Invalid Shader Data');
        }

        final int units = rows * columns;

        uniformFloatCount = (bitWidth ~/ 32) * units;

        if (arrayElements > 1) {
          uniformFloatCount *= arrayElements;
        }

        floatCount += uniformFloatCount;
      }
      uniforms[i] = UniformData(
        name: name,
        location: location,
        type: type,
        floatCount: uniformFloatCount,
        floatOffset: floatOffset,
      );
      floatOffset += uniformFloatCount;
    }
    return ShaderData(
      source: source,
      uniforms: uniforms,
      floatCount: floatCount,
      textureCount: textureCount,
    );
  }

  String source;
  List<UniformData> uniforms;
  int floatCount;
  int textureCount;

  /// Returns the metadata of the uniform named [name].
  ///
  /// Throws an [ArgumentError] if there is no uniform named [name].
  UniformData getUniformFloatInfo(String name) {
    for (final UniformData uniform in uniforms) {
      if (uniform.name == name) {
        return uniform;
      }
    }
    throw ArgumentError('No uniform named "$name".');
  }

  /// Returns the index of the image sampler uniform named [name] among the
  /// shader's image sampler uniforms, as passed to
  /// `FragmentShader.setImageSampler`.
  ///
  /// Throws an [ArgumentError] if there is no uniform named [name], or if that
  /// uniform is not an image sampler.
  int getImageSamplerIndex(String name) {
    var index = 0;
    for (final UniformData uniform in uniforms) {
      if (uniform.name == name) {
        if (uniform.type != UniformType.SampledImage) {
          throw ArgumentError('Uniform "$name" is not an image sampler.');
        }
        return index;
      }
      if (uniform.type == UniformType.SampledImage) {
        index += 1;
      }
    }
    throw ArgumentError('No uniform named "$name".');
  }
}

class UniformData {
  const UniformData({
    required this.name,
    required this.location,
    required this.type,
    required this.floatCount,
    required this.floatOffset,
  });

  final String name;
  final UniformType type;
  final int location;
  final int floatCount;
  final int floatOffset;

  static const UniformData empty = UniformData(
    name: '',
    location: -1,
    type: UniformType.Float,
    floatCount: -1,
    floatOffset: -1,
  );
}

enum UniformType {
  Boolean,
  SByte,
  UByte,
  Short,
  UShort,
  Int,
  Uint,
  Int64,
  Uint64,
  Half,
  Float,
  Double,
  SampledImage,
}

UniformType? uniformTypeFromJson(int value) {
  return switch (value) {
    0 => UniformType.Boolean,
    1 => UniformType.SByte,
    2 => UniformType.UByte,
    3 => UniformType.Short,
    4 => UniformType.UShort,
    5 => UniformType.Int,
    6 => UniformType.Uint,
    7 => UniformType.Int64,
    8 => UniformType.Uint64,
    9 => UniformType.Half,
    10 => UniformType.Float,
    11 => UniformType.Double,
    12 => UniformType.SampledImage,
    _ => null,
  };
}
