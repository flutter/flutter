// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

final Finalizer _shaderFinalizer = NativeMemoryFinalizer((Object shader) {
  (shader as BackendShader).dispose();
});

abstract class EngineShader implements ui.Shader {
  @override
  void dispose() {
    if (!_debugDisposed) {
      _debugDisposed = true;
      _releaseBackendShader(cachedBackendShader);
    }
  }

  @override
  bool get debugDisposed => _debugDisposed;
  bool _debugDisposed = false;

  BackendShader getBackendShader(ui.FilterQuality contextualQuality) => backendShader;
  BackendShader get backendShader;

  /// Returns the cached backend shader without creating it, or null if it
  /// hasn't been created yet.
  BackendShader? get cachedBackendShader;

  BackendShader _cacheAndAttach(BackendShader shader) {
    _shaderFinalizer.attach(this, shader, detach: shader);
    return shader;
  }

  void _releaseBackendShader(BackendShader? shader) {
    if (shader != null) {
      _shaderFinalizer.detach(shader);
      shader.dispose();
    }
  }
}

abstract class EngineGradient extends EngineShader implements ui.Gradient {
  EngineGradient._();

  factory EngineGradient.linear(
    ui.Offset from,
    ui.Offset to,
    List<ui.Color> colors, [
    List<double>? colorStops,
    ui.TileMode tileMode,
    Float32List? matrix4,
  ]) = EngineLinearGradient;

  factory EngineGradient.radial(
    ui.Offset center,
    double radius,
    List<ui.Color> colors, [
    List<double>? colorStops,
    ui.TileMode tileMode,
    Float32List? matrix4,
    ui.Offset? focal,
    double focalRadius,
  ]) = EngineRadialGradient;

  factory EngineGradient.sweep(
    ui.Offset center,
    List<ui.Color> colors, [
    List<double>? colorStops,
    ui.TileMode tileMode,
    double startAngle,
    double endAngle,
    Float32List? matrix4,
  ]) = EngineSweepGradient;

  @override
  String toString() => 'Gradient()';
}

class EngineLinearGradient extends EngineGradient {
  EngineLinearGradient(
    this.from,
    this.to,
    this.colors, [
    this.colorStops,
    this.tileMode = ui.TileMode.clamp,
    this.matrix4,
  ]) : assert(_offsetIsValid(from)),
       assert(_offsetIsValid(to)),
       assert(matrix4 == null || _matrix4IsValid(matrix4)),
       super._();

  final ui.Offset from;
  final ui.Offset to;
  final List<ui.Color> colors;
  final List<double>? colorStops;
  final ui.TileMode tileMode;
  final Float32List? matrix4;

  BackendShader? _backendShader;

  @override
  BackendShader? get cachedBackendShader => _backendShader;

  @override
  BackendShader get backendShader {
    if (_backendShader == null) {
      final endPoints = Float32List(4)
        ..[0] = from.dx
        ..[1] = from.dy
        ..[2] = to.dx
        ..[3] = to.dy;
      final Uint32List colorsList = _encodeColors(colors);
      final Float32List? stopsList = colorStops != null ? Float32List.fromList(colorStops!) : null;

      _backendShader = _cacheAndAttach(
        renderer.createGradientLinear(endPoints, colorsList, stopsList, tileMode, matrix4),
      );
    }
    return _backendShader!;
  }
}

class EngineRadialGradient extends EngineGradient {
  EngineRadialGradient(
    this.center,
    this.radius,
    this.colors, [
    this.colorStops,
    this.tileMode = ui.TileMode.clamp,
    this.matrix4,
    this.focal,
    this.focalRadius = 0.0,
  ]) : assert(_offsetIsValid(center)),
       assert(matrix4 == null || _matrix4IsValid(matrix4)),
       assert(
         focal == null ||
             (focal == center && focalRadius == 0.0) ||
             center != ui.Offset.zero ||
             focal != ui.Offset.zero,
       ),
       super._();

  final ui.Offset center;
  final double radius;
  final List<ui.Color> colors;
  final List<double>? colorStops;
  final ui.TileMode tileMode;
  final Float32List? matrix4;
  final ui.Offset? focal;
  final double focalRadius;

  BackendShader? _backendShader;

  @override
  BackendShader? get cachedBackendShader => _backendShader;

  @override
  BackendShader get backendShader {
    if (_backendShader == null) {
      final Uint32List colorsList = _encodeColors(colors);
      final Float32List? stopsList = colorStops != null ? Float32List.fromList(colorStops!) : null;

      if (focal == null || (focal == center && focalRadius == 0.0)) {
        _backendShader = _cacheAndAttach(
          renderer.createGradientRadial(
            center.dx,
            center.dy,
            radius,
            colorsList,
            stopsList,
            tileMode,
            matrix4,
          ),
        );
      } else {
        assert(
          center != ui.Offset.zero || focal != ui.Offset.zero,
        ); // will result in exception(s) in Skia side
        _backendShader = _cacheAndAttach(
          renderer.createGradientConical(
            focal!.dx,
            focal!.dy,
            focalRadius,
            center.dx,
            center.dy,
            radius,
            colorsList,
            stopsList,
            tileMode,
            matrix4,
          ),
        );
      }
    }
    return _backendShader!;
  }
}

class EngineSweepGradient extends EngineGradient {
  EngineSweepGradient(
    this.center,
    this.colors, [
    this.colorStops,
    this.tileMode = ui.TileMode.clamp,
    this.startAngle = 0.0,
    this.endAngle = math.pi * 2,
    this.matrix4,
  ]) : assert(_offsetIsValid(center)),
       assert(startAngle < endAngle),
       assert(matrix4 == null || _matrix4IsValid(matrix4)),
       super._();

  final ui.Offset center;
  final List<ui.Color> colors;
  final List<double>? colorStops;
  final ui.TileMode tileMode;
  final double startAngle;
  final double endAngle;
  final Float32List? matrix4;

  BackendShader? _backendShader;

  @override
  BackendShader? get cachedBackendShader => _backendShader;

  @override
  BackendShader get backendShader {
    if (_backendShader == null) {
      final Uint32List colorsList = _encodeColors(colors);
      final Float32List? stopsList = colorStops != null ? Float32List.fromList(colorStops!) : null;

      _backendShader = _cacheAndAttach(
        renderer.createGradientSweep(
          center.dx,
          center.dy,
          colorsList,
          stopsList,
          tileMode,
          startAngle,
          endAngle,
          matrix4,
        ),
      );
    }
    return _backendShader!;
  }
}

Uint32List _encodeColors(List<ui.Color> colors) {
  final result = Uint32List(colors.length);
  for (var i = 0; i < colors.length; i++) {
    result[i] = colors[i].value;
  }
  return result;
}

bool _offsetIsValid(ui.Offset offset) {
  assert(!offset.dx.isNaN && !offset.dy.isNaN, 'Offset argument contained a NaN value.');
  return true;
}

bool _matrix4IsValid(Float32List matrix4) {
  assert(matrix4.length == 16, 'Matrix4 must have 16 entries.');
  assert(matrix4.every((double value) => value.isFinite), 'Matrix4 entries must be finite.');
  return true;
}

class EngineImageShader extends EngineShader implements ui.ImageShader {
  EngineImageShader(ui.Image image, this.tmx, this.tmy, this.matrix4, {this.filterQuality})
    : assert(!image.debugDisposed),
      image = image.clone() {
    if (matrix4 != null && matrix4!.length != 16) {
      throw ArgumentError('"matrix4" must have 16 entries.');
    }
  }

  final ui.Image image;
  final ui.TileMode tmx;
  final ui.TileMode tmy;
  final Float64List? matrix4;
  final ui.FilterQuality? filterQuality;

  ui.FilterQuality? _cachedFilterQuality;
  BackendShader? _backendShader;

  @override
  BackendShader? get cachedBackendShader => _backendShader;

  /// Returns the underlying native shader delegate.
  ///
  /// The [contextualQuality] is provided by the [ui.Paint] object that this shader
  /// is being used with. It is necessary because [ui.ImageShader] can be constructed
  /// with a null `filterQuality`, in which case it dynamically inherits the quality
  /// of the paint. If the quality changes, the backend shader must be recreated.
  @override
  BackendShader getBackendShader(ui.FilterQuality contextualQuality) {
    final ui.FilterQuality qualityToUse = filterQuality ?? contextualQuality;
    if (_backendShader == null || _cachedFilterQuality != qualityToUse) {
      _releaseBackendShader(_backendShader);
      _cachedFilterQuality = qualityToUse;
      _backendShader = _cacheAndAttach(
        renderer.createImageShader(image as EngineImage, tmx, tmy, matrix4, qualityToUse),
      );
    }
    return _backendShader!;
  }

  @override
  BackendShader get backendShader => getBackendShader(ui.FilterQuality.none);

  @override
  void dispose() {
    final bool isFirstDispose = !_debugDisposed;
    super.dispose();
    if (isFirstDispose) {
      image.dispose();
    }
  }
}

/// Disposes a [BackendFragmentProgram] once its owning [EngineFragmentProgram]
/// is garbage collected.
final Finalizer _fragmentProgramFinalizer = NativeMemoryFinalizer((Object program) {
  (program as BackendFragmentProgram).dispose();
});

/// The web engine implementation of [ui.FragmentProgram].
///
/// Parses the shader bundle and owns the backend runtime effect. Each
/// [EngineFragmentShader] created from this program holds a strong reference
/// to it, so the runtime effect outlives every shader that uses it.
class EngineFragmentProgram implements ui.FragmentProgram {
  EngineFragmentProgram._(this.name, this.backendProgram, this._shaderData) {
    _fragmentProgramFinalizer.attach(this, backendProgram, detach: backendProgram);
  }

  /// Parses a JSON shader bundle and compiles its SkSL source.
  ///
  /// Throws a [FormatException] if [bytes] is not a valid shader bundle, and an
  /// [Exception] if the SkSL source fails to compile.
  factory EngineFragmentProgram.fromBytes(String name, Uint8List bytes) {
    final shaderData = ShaderData.fromBytes(bytes);
    final BackendFragmentProgram backendProgram = renderer.createFragmentProgramFromSource(
      shaderData.source,
    );
    return EngineFragmentProgram._(name, backendProgram, shaderData);
  }

  /// The asset key or name this program was created from.
  final String name;

  /// The compiled backend runtime effect that builds shaders for this program.
  final BackendFragmentProgram backendProgram;
  final ShaderData _shaderData;
  bool _disposed = false;

  /// The uniforms declared by the shader, in declaration order.
  List<UniformData> get uniforms => _shaderData.uniforms;

  /// The number of float uniform values, counting every vector component,
  /// matrix entry, and array element.
  int get floatCount => _shaderData.floatCount;

  /// The number of image sampler uniforms.
  int get textureCount => _shaderData.textureCount;

  /// Eagerly releases the backend runtime effect instead of waiting for
  /// garbage collection.
  @visibleForTesting
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _fragmentProgramFinalizer.detach(backendProgram);
    backendProgram.dispose();
  }

  @override
  ui.FragmentShader fragmentShader() {
    assert(!_disposed, 'Tried to create a FragmentShader from a disposed FragmentProgram: $name');
    return EngineFragmentShader(this);
  }
}

/// A [ui.FragmentShader] whose uniform values are staged in the frontend and
/// snapshotted into an immutable [BackendShader] when it is drawn.
class EngineFragmentShader extends EngineShader implements ui.FragmentShader {
  /// Creates a shader for [_program] with all uniforms set to zero.
  EngineFragmentShader(this._program)
    : _floats = Float32List(_program.floatCount + _program.textureCount * 2),
      _samplerSlots = List<BackendImageShader?>.filled(_program.textureCount, null);

  // Holding the program keeps its backend runtime effect alive for as long as
  // this shader can still build backend shaders.
  final EngineFragmentProgram _program;

  /// The float uniforms, followed by the width and height of each sampler.
  final Float32List _floats;

  /// The backend image shader bound to each sampler, by sampler index.
  final List<BackendImageShader?> _samplerSlots;

  /// The backend shader built from the current uniforms and samplers, or null
  /// if it has not been built since they last changed.
  BackendShader? _backendShader;

  // _samplerImages preserves the caller's original ui.Image handles for
  // samplerImages identity, while _retainedSamplerImages holds the
  // shader-owned clones that keep CountedRef and ImageSource alive.
  final Map<int, ui.Image> _samplerImages = <int, ui.Image>{};
  final Map<int, EngineImage> _retainedSamplerImages = <int, EngineImage>{};

  /// The images currently assigned to samplers in this shader.
  Iterable<ui.Image> get samplerImages => _samplerImages.values;

  /// The backend image shaders currently bound to samplers, keyed by sampler
  /// index.
  @visibleForTesting
  Map<int, BackendImageShader> get debugImageSamplers {
    final result = <int, BackendImageShader>{};
    for (var i = 0; i < _samplerSlots.length; i++) {
      final BackendImageShader? sampler = _samplerSlots[i];
      if (sampler != null) {
        result[i] = sampler;
      }
    }
    return result;
  }

  /// The staged float uniform values, followed by each sampler's width and
  /// height.
  @visibleForTesting
  Float32List get debugFloats => _floats;

  @override
  BackendShader? get cachedBackendShader => _backendShader;

  /// Returns a backend shader built from the current uniforms and samplers.
  ///
  /// The backend shader is reused until a uniform or sampler changes. Backend
  /// shaders are immutable, so pictures that recorded an earlier backend
  /// shader keep drawing with the uniforms it was built from.
  @override
  BackendShader get backendShader {
    assert(!debugDisposed, 'Tried to use a disposed Shader: $this');
    assert(
      !_program._disposed,
      'Tried to use a FragmentShader whose FragmentProgram was disposed: ${_program.name}',
    );
    final BackendShader? cached = _backendShader;
    if (cached != null) {
      return cached;
    }
    final List<BackendImageShader> samplers;
    if (_samplerSlots.isEmpty) {
      samplers = const <BackendImageShader>[];
    } else {
      samplers = <BackendImageShader>[];
      for (var i = 0; i < _samplerSlots.length; i++) {
        final BackendImageShader? sampler = _samplerSlots[i];
        if (sampler == null) {
          throw Exception(
            'Invalid uniform data for shader ${_program.name}: '
            'image sampler $i has not been set.',
          );
        }
        samplers.add(sampler);
      }
    }
    final BackendShader shader = _cacheAndAttach(
      _program.backendProgram.createShader(_floats, samplers),
    );
    _backendShader = shader;
    return shader;
  }

  void _invalidateBackendShader() {
    _releaseBackendShader(_backendShader);
    _backendShader = null;
  }

  void _setFloat(int index, double value) {
    assert(!debugDisposed, 'Tried to access uniforms on a disposed Shader: $this');
    // Bound by floatCount, not _floats.length, so that uniform writes cannot
    // overwrite the sampler sizes stored after the uniforms.
    IndexError.check(index, _program.floatCount, indexable: _floats);
    _floats[index] = value;
    _invalidateBackendShader();
  }

  @override
  void setFloat(int index, double value) => _setFloat(index, value);

  @override
  void setImageSampler(
    int index,
    ui.Image image, {
    ui.FilterQuality filterQuality = ui.FilterQuality.none,
  }) {
    assert(!debugDisposed, 'Tried to access uniforms on a disposed Shader: $this');
    IndexError.check(index, _program.textureCount, indexable: _samplerSlots);
    final EngineImage clonedImage = (image as EngineImage).clone();
    final BackendImageShader sampler;
    try {
      sampler = renderer.createImageShader(
        clonedImage,
        ui.TileMode.clamp,
        ui.TileMode.clamp,
        null,
        filterQuality,
      );
    } catch (_) {
      clonedImage.dispose();
      rethrow;
    }
    _releaseBackendShader(_samplerSlots[index]);
    _retainedSamplerImages[index]?.dispose();
    _samplerSlots[index] = sampler;
    _samplerImages[index] = image;
    _retainedSamplerImages[index] = clonedImage;
    _shaderFinalizer.attach(this, sampler, detach: sampler);

    final int sizeIndex = _program.floatCount + 2 * index;
    _floats[sizeIndex] = image.width.toDouble();
    _floats[sizeIndex + 1] = image.height.toDouble();
    _invalidateBackendShader();
  }

  @override
  void dispose() {
    final bool isFirstDispose = !_debugDisposed;
    // super.dispose() disposes and detaches the cached backend shader.
    super.dispose();
    if (isFirstDispose) {
      _backendShader = null;
      for (var i = 0; i < _samplerSlots.length; i++) {
        _releaseBackendShader(_samplerSlots[i]);
        _samplerSlots[i] = null;
      }
      for (final EngineImage retainedImage in _retainedSamplerImages.values) {
        retainedImage.dispose();
      }
      _retainedSamplerImages.clear();
      _samplerImages.clear();
    }
  }

  @override
  ui.UniformFloatSlot getUniformFloat(String name, [int? index]) {
    index ??= 0;
    final UniformData info = _program._shaderData.getUniformFloatInfo(name);
    IndexError.check(index, info.floatCount, message: 'Index `$index` out of bounds for `$name`.');
    return _EngineUniformFloatSlot._(this, index, name, info.floatOffset + index);
  }

  @override
  ui.UniformVec2Slot getUniformVec2(String name) =>
      _EngineUniformVec2Slot._(_getUniformFloatSlots(name, 2));

  @override
  ui.UniformVec3Slot getUniformVec3(String name) =>
      _EngineUniformVec3Slot._(_getUniformFloatSlots(name, 3));

  @override
  ui.UniformVec4Slot getUniformVec4(String name) =>
      _EngineUniformVec4Slot._(_getUniformFloatSlots(name, 4));

  @override
  ui.UniformMat2Slot getUniformMat2(String name) =>
      _EngineUniformMat2Slot._(_getUniformFloatSlots(name, 4));

  @override
  ui.UniformMat3Slot getUniformMat3(String name) =>
      _EngineUniformMat3Slot._(_getUniformFloatSlots(name, 9));

  @override
  ui.UniformMat4Slot getUniformMat4(String name) =>
      _EngineUniformMat4Slot._(_getUniformFloatSlots(name, 16));

  @override
  ui.ImageSamplerSlot getImageSampler(String name) =>
      _EngineImageSamplerSlot._(this, name, _program._shaderData.getImageSamplerIndex(name));

  @override
  ui.UniformArray<ui.UniformFloatSlot> getUniformFloatArray(String name) =>
      _getUniformArray<ui.UniformFloatSlot>(name, 1, (slots) => slots[0]);

  @override
  ui.UniformArray<ui.UniformVec2Slot> getUniformVec2Array(String name) =>
      _getUniformArray<ui.UniformVec2Slot>(name, 2, _EngineUniformVec2Slot._);

  @override
  ui.UniformArray<ui.UniformVec3Slot> getUniformVec3Array(String name) =>
      _getUniformArray<ui.UniformVec3Slot>(name, 3, _EngineUniformVec3Slot._);

  @override
  ui.UniformArray<ui.UniformVec4Slot> getUniformVec4Array(String name) =>
      _getUniformArray<ui.UniformVec4Slot>(name, 4, _EngineUniformVec4Slot._);

  @override
  ui.UniformArray<ui.UniformMat2Slot> getUniformMat2Array(String name) =>
      _getUniformArray<ui.UniformMat2Slot>(name, 4, _EngineUniformMat2Slot._);

  @override
  ui.UniformArray<ui.UniformMat3Slot> getUniformMat3Array(String name) =>
      _getUniformArray<ui.UniformMat3Slot>(name, 9, _EngineUniformMat3Slot._);

  @override
  ui.UniformArray<ui.UniformMat4Slot> getUniformMat4Array(String name) =>
      _getUniformArray<ui.UniformMat4Slot>(name, 16, _EngineUniformMat4Slot._);

  List<_EngineUniformFloatSlot> _getUniformFloatSlots(String name, int size) {
    final UniformData info = _program._shaderData.getUniformFloatInfo(name);
    if (info.floatCount != size) {
      throw ArgumentError('Uniform `$name` has size ${info.floatCount}, not size $size.');
    }
    return List<_EngineUniformFloatSlot>.generate(
      size,
      (int i) => _EngineUniformFloatSlot._(this, i, name, info.floatOffset + i),
    );
  }

  ui.UniformArray<T> _getUniformArray<T extends ui.UniformType>(
    String name,
    int elementSize,
    T Function(List<_EngineUniformFloatSlot> slots) elementFactory,
  ) {
    final UniformData info = _program._shaderData.getUniformFloatInfo(name);
    if (info.floatCount % elementSize != 0) {
      throw ArgumentError(
        'Uniform size (${info.floatCount}) for "$name" is not a multiple of $elementSize.',
      );
    }
    final int elementCount = info.floatCount ~/ elementSize;
    final elements = List<T>.generate(elementCount, (int i) {
      final slots = List<_EngineUniformFloatSlot>.generate(elementSize, (int j) {
        final int index = i * elementSize + j;
        return _EngineUniformFloatSlot._(this, index, name, info.floatOffset + index);
      });
      return elementFactory(slots);
    });
    return _EngineUniformArray<T>._(elements);
  }
}

/// A single float of a uniform of an [EngineFragmentShader].
///
/// Writes go through the shader, so that they are checked against disposal
/// and invalidate the shader's cached backend shader.
class _EngineUniformFloatSlot implements ui.UniformFloatSlot {
  _EngineUniformFloatSlot._(this._shader, this.index, this.name, this.shaderIndex);

  final EngineFragmentShader _shader;

  @override
  final int index;

  @override
  final String name;

  @override
  final int shaderIndex;

  @override
  void set(double val) {
    _shader._setFloat(shaderIndex, val);
  }
}

class _EngineUniformVec2Slot implements ui.UniformVec2Slot {
  _EngineUniformVec2Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(double x, double y) {
    _slots[0].set(x);
    _slots[1].set(y);
  }
}

class _EngineUniformVec3Slot implements ui.UniformVec3Slot {
  _EngineUniformVec3Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(double x, double y, double z) {
    _slots[0].set(x);
    _slots[1].set(y);
    _slots[2].set(z);
  }
}

class _EngineUniformVec4Slot implements ui.UniformVec4Slot {
  _EngineUniformVec4Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(double x, double y, double z, double w) {
    _slots[0].set(x);
    _slots[1].set(y);
    _slots[2].set(z);
    _slots[3].set(w);
  }
}

// The matrix slots write their arguments to consecutive floats in the order
// they are passed, which is the order the matrix is laid out in the shader.
class _EngineUniformMat2Slot implements ui.UniformMat2Slot {
  _EngineUniformMat2Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(double m00, double m01, double m10, double m11) {
    _slots[0].set(m00);
    _slots[1].set(m01);
    _slots[2].set(m10);
    _slots[3].set(m11);
  }
}

class _EngineUniformMat3Slot implements ui.UniformMat3Slot {
  _EngineUniformMat3Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(
    double m00,
    double m01,
    double m02,
    double m10,
    double m11,
    double m12,
    double m20,
    double m21,
    double m22,
  ) {
    _slots[0].set(m00);
    _slots[1].set(m01);
    _slots[2].set(m02);
    _slots[3].set(m10);
    _slots[4].set(m11);
    _slots[5].set(m12);
    _slots[6].set(m20);
    _slots[7].set(m21);
    _slots[8].set(m22);
  }
}

class _EngineUniformMat4Slot implements ui.UniformMat4Slot {
  _EngineUniformMat4Slot._(this._slots);

  final List<_EngineUniformFloatSlot> _slots;

  @override
  void set(
    double m00,
    double m01,
    double m02,
    double m03,
    double m10,
    double m11,
    double m12,
    double m13,
    double m20,
    double m21,
    double m22,
    double m23,
    double m30,
    double m31,
    double m32,
    double m33,
  ) {
    _slots[0].set(m00);
    _slots[1].set(m01);
    _slots[2].set(m02);
    _slots[3].set(m03);
    _slots[4].set(m10);
    _slots[5].set(m11);
    _slots[6].set(m12);
    _slots[7].set(m13);
    _slots[8].set(m20);
    _slots[9].set(m21);
    _slots[10].set(m22);
    _slots[11].set(m23);
    _slots[12].set(m30);
    _slots[13].set(m31);
    _slots[14].set(m32);
    _slots[15].set(m33);
  }
}

class _EngineUniformArray<T extends ui.UniformType> implements ui.UniformArray<T> {
  _EngineUniformArray._(this._elements);

  final List<T> _elements;

  @override
  T operator [](int index) => _elements[index];

  @override
  int get length => _elements.length;
}

/// A binding to an image sampler of an [EngineFragmentShader].
///
/// Calling [set] updates the image bound to the sampler.
///
/// [set] goes through [EngineFragmentShader.setImageSampler], which owns the
/// lifetime of the backend image shaders and keeps the bound image alive for
/// recorded pictures.
class _EngineImageSamplerSlot implements ui.ImageSamplerSlot {
  _EngineImageSamplerSlot._(this._shader, this.name, this.shaderIndex);

  final EngineFragmentShader _shader;

  @override
  final String name;

  @override
  final int shaderIndex;

  @override
  void set(ui.Image val) {
    _shader.setImageSampler(shaderIndex, val);
  }
}
