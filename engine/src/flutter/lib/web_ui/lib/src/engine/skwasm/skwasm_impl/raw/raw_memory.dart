// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@DefaultAsset('skwasm')
library skwasm_impl;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ui/ui.dart' as ui;

final class Stack extends Opaque {}

typedef StackPointer = Pointer<Stack>;

/// Generic linear memory allocation
@Native<StackPointer Function(Size)>(symbol: '_emscripten_stack_alloc', isLeaf: true)
external StackPointer stackAlloc(int length);

@Native<StackPointer Function()>(symbol: 'emscripten_stack_get_current', isLeaf: true)
external StackPointer stackSave();

@Native<Void Function(StackPointer)>(symbol: '_emscripten_stack_restore', isLeaf: true)
external void stackRestore(StackPointer pointer);

@Native<Size Function()>(symbol: 'emscripten_stack_get_free', isLeaf: true)
external int stackGetFree();

@Native<Pointer<Void> Function(Size)>(symbol: 'emscripten_builtin_malloc', isLeaf: true)
external Pointer<Void> heapAlloc(int length);

@Native<Void Function(Pointer<Void>)>(symbol: 'emscripten_builtin_free', isLeaf: true)
external void heapFree(Pointer<Void> ptr);

class StackScope {
  List<Pointer<Void>>? _heapPointers;

  Pointer<Void> _allocate(int length) {
    // Use heap allocation for buffers that would consume too much stack space.
    final int heapThreshold = math.min(4096, stackGetFree() ~/ 2);
    if (length > heapThreshold) {
      final Pointer<Void> ptr = heapAlloc(length);
      _heapPointers ??= <Pointer<Void>>[];
      _heapPointers!.add(ptr);
      return ptr;
    }
    return stackAlloc(length).cast<Void>();
  }

  void _freeHeap() {
    if (_heapPointers != null) {
      // Iterable.forEach is not usable here because tear-offs are disallowed
      // for external functions like heapFree.
      // ignore: prefer_foreach
      for (final Pointer<Void> ptr in _heapPointers!) {
        heapFree(ptr);
      }
      _heapPointers = null;
    }
  }

  Pointer<Int8> convertStringToNative(String string) {
    final Uint8List encoded = utf8.encode(string);
    final Pointer<Int8> pointer = allocInt8Array(encoded.length + 1);
    for (var i = 0; i < encoded.length; i++) {
      pointer[i] = encoded[i];
    }
    pointer[encoded.length] = 0;
    return pointer;
  }

  Pointer<Float> convertMatrix4toSkMatrix(List<double> matrix4) {
    final Pointer<Float> pointer = allocFloatArray(9);
    final int matrixLength = matrix4.length;

    double getVal(int index) {
      return (index < matrixLength) ? matrix4[index] : 0.0;
    }

    pointer[0] = getVal(0);
    pointer[1] = getVal(4);
    pointer[2] = getVal(12);

    pointer[3] = getVal(1);
    pointer[4] = getVal(5);
    pointer[5] = getVal(13);

    pointer[6] = getVal(3);
    pointer[7] = getVal(7);
    pointer[8] = getVal(15);

    return pointer;
  }

  Pointer<Float> convertMatrix44toNative(Float64List matrix4) {
    assert(matrix4.length == 16);
    final Pointer<Float> pointer = allocFloatArray(16);
    for (var i = 0; i < 16; i++) {
      pointer[i] = matrix4[i];
    }
    return pointer;
  }

  Float64List convertMatrix44FromNative(Pointer<Float> buffer) {
    final matrix = Float64List(16);
    for (var i = 0; i < 16; i++) {
      matrix[i] = buffer[i];
    }
    return matrix;
  }

  Pointer<Float> convertRectToNative(ui.Rect rect) {
    final Pointer<Float> pointer = allocFloatArray(4);
    pointer[0] = rect.left;
    pointer[1] = rect.top;
    pointer[2] = rect.right;
    pointer[3] = rect.bottom;
    return pointer;
  }

  ui.Rect convertRectFromNative(Pointer<Float> buffer) {
    return ui.Rect.fromLTRB(buffer[0], buffer[1], buffer[2], buffer[3]);
  }

  /// Converts [rect] to a native integer rect by rounding outward (`floor` for
  /// left/top, `ceil` for right/bottom).
  Pointer<Int32> convertIRectToNative(ui.Rect rect) {
    final Pointer<Int32> pointer = allocInt32Array(4);
    pointer[0] = rect.left.floor();
    pointer[1] = rect.top.floor();
    pointer[2] = rect.right.ceil();
    pointer[3] = rect.bottom.ceil();
    return pointer;
  }

  ui.Rect convertIRectFromNative(Pointer<Int32> buffer) {
    return ui.Rect.fromLTRB(
      buffer[0].toDouble(),
      buffer[1].toDouble(),
      buffer[2].toDouble(),
      buffer[3].toDouble(),
    );
  }

  Pointer<Float> convertRRectToNative(ui.RRect rect) {
    final Pointer<Float> pointer = allocFloatArray(12);
    pointer[0] = rect.left;
    pointer[1] = rect.top;
    pointer[2] = rect.right;
    pointer[3] = rect.bottom;

    pointer[4] = rect.tlRadiusX;
    pointer[5] = rect.tlRadiusY;
    pointer[6] = rect.trRadiusX;
    pointer[7] = rect.trRadiusY;

    pointer[8] = rect.brRadiusX;
    pointer[9] = rect.brRadiusY;
    pointer[10] = rect.blRadiusX;
    pointer[11] = rect.blRadiusY;

    return pointer;
  }

  Pointer<Float> convertDoublesToNative(List<double> values) {
    final Pointer<Float> pointer = allocFloatArray(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  Pointer<Uint16> convertIntsToUint16Native(List<int> values) {
    final Pointer<Uint16> pointer = allocUint16Array(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  Pointer<Uint32> convertIntsToUint32Native(List<int> values) {
    final Pointer<Uint32> pointer = allocUint32Array(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  Pointer<Float> convertFloat32ListToNative(Float32List values) {
    final Pointer<Float> pointer = allocFloatArray(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  /// Copies [values] into a native `Int32` array scoped to this [StackScope].
  Pointer<Int32> convertInt32ListToNative(Int32List values) {
    final Pointer<Int32> pointer = allocInt32Array(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  Pointer<Uint32> convertUint32ListToNative(Uint32List values) {
    final Pointer<Uint32> pointer = allocUint32Array(values.length);
    for (var i = 0; i < values.length; i++) {
      pointer[i] = values[i];
    }
    return pointer;
  }

  Pointer<Float> convertPointArrayToNative(List<ui.Offset> points) {
    final Pointer<Float> pointer = allocFloatArray(points.length * 2);
    for (var i = 0; i < points.length; i++) {
      pointer[i * 2] = points[i].dx;
      pointer[i * 2 + 1] = points[i].dy;
    }
    return pointer;
  }

  Pointer<Bool> allocBoolArray(int count) {
    final int length = count * sizeOf<Bool>();
    return _allocate(length).cast<Bool>();
  }

  Pointer<Int8> allocInt8Array(int count) {
    final int length = count * sizeOf<Int8>();
    return _allocate(length).cast<Int8>();
  }

  Pointer<Uint16> allocUint16Array(int count) {
    final int length = count * sizeOf<Uint16>();
    return _allocate(length).cast<Uint16>();
  }

  Pointer<Int32> allocInt32Array(int count) {
    final int length = count * sizeOf<Int32>();
    return _allocate(length).cast<Int32>();
  }

  Pointer<Uint32> allocUint32Array(int count) {
    final int length = count * sizeOf<Uint32>();
    return _allocate(length).cast<Uint32>();
  }

  Pointer<Float> allocFloatArray(int count) {
    final int length = count * sizeOf<Float>();
    return _allocate(length).cast<Float>();
  }

  Pointer<Pointer<Void>> allocPointerArray(int count) {
    final int length = count * sizeOf<Pointer<Void>>();
    return _allocate(length).cast<Pointer<Void>>();
  }
}

T withStackScope<T>(T Function(StackScope scope) f) {
  final StackPointer stack = stackSave();
  final scope = StackScope();
  late final T result;
  try {
    result = f(scope);
  } finally {
    scope._freeHeap();
  }
  assert(
    result is! Future,
    'withStackScope() closure returned a Future. '
    'The closure passed to withStackScope must be synchronous and must not '
    'use async/await, because the stack is restored immediately after the '
    'closure returns.',
  );
  stackRestore(stack);
  return result;
}

/// Copies bytes out of wasm memory.
extension Uint8PointerToList on Pointer<Uint8> {
  /// Copies the [length] bytes at this pointer into a new [Uint8List].
  ///
  /// Copy with this method rather than with `List<int>.generate`, which boxes
  /// each integer, or with a loop inline in an async function, where dart2wasm
  /// keeps the loop variable in a context object and allocates a new one for
  /// each iteration.
  Uint8List toUint8List(int length) {
    final list = Uint8List(length);
    for (int i = length - 1; i >= 0; i--) {
      list[i] = this[i];
    }
    return list;
  }
}
