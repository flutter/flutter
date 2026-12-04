// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show PlatformDispatcher, Rect, Size, TextRange;

import 'package:flutter/foundation.dart';

import 'text_editing_delta.dart';
import 'text_input.dart';

/// Synchronous FFI-backed [TextInputPlatform] implementation for macOS.
///
/// Keeps all text, selection, composing, delta, and geometry state in Dart and
/// delegates native macOS `FlutterTextInputPlugin` communication to
/// [_MacOSTextInputBridge].
class MacOSTextInputPlatform extends TextInputPlatform implements _MacOSTextInputBridgeDelegate {
  /// Creates a [MacOSTextInputPlatform] for the current macOS engine.
  MacOSTextInputPlatform() : _bridge = _MacOSTextInputBridge();

  /// Creates a [MacOSTextInputPlatform] without binding to native FFI symbols,
  /// allowing the synchronous Dart editing logic to be unit-tested.
  @visibleForTesting
  MacOSTextInputPlatform.forTesting() : _bridge = null;

  final _MacOSTextInputBridge? _bridge;

  TextInputPlatformDelegate? _delegate;
  TextInputClient? _client;
  TextInputConfiguration? _configuration;
  bool _wasComposing = false;
  Matrix4? _editableTransform;
  Rect? _caretRect;

  @override
  void initialize(TextInputPlatformDelegate delegate) {
    _delegate = delegate;
    _bridge?.initialize(this);
  }

  @override
  void dispose() {
    _bridge?.dispose();
    _delegate = null;
    _client = null;
    _configuration = null;
    _wasComposing = false;
    _editableTransform = null;
    _caretRect = null;
  }

  // Outgoing TextInputControl methods.

  @override
  void attach(TextInputClient client, TextInputConfiguration configuration) {
    _client = client;
    _configuration = configuration;
    _wasComposing = _isComposing(client.currentTextEditingValue);
    _editableTransform = null;
    _caretRect = null;
    _bridge?.attach(
      viewId: configuration.viewId ?? 0,
      enableAutocomplete: _enableAutocomplete(configuration),
      contentType: _contentType(configuration),
    );
  }

  @override
  void detach(TextInputClient client) {
    if (_client == client) {
      _client = null;
      _configuration = null;
      _wasComposing = false;
      _editableTransform = null;
      _caretRect = null;
    }
    _bridge?.detach();
  }

  @override
  void show() {
    _bridge?.show();
  }

  @override
  void hide() {
    _bridge?.hide();
  }

  @override
  void updateConfig(TextInputConfiguration configuration) {
    _configuration = configuration;
    _bridge?.updateConfig(
      enableAutocomplete: _enableAutocomplete(configuration),
      contentType: _contentType(configuration),
    );
  }

  @override
  void setEditingState(TextEditingValue value) {
    final bool isNowComposing = _isComposing(value);
    final bool clearMarkedText = _wasComposing && !isNowComposing;
    _wasComposing = isNowComposing;
    if (clearMarkedText) {
      _bridge?.discardMarkedText();
    }
  }

  @override
  void setEditableSizeAndTransform(Size editableBoxSize, Matrix4 transform) {
    _editableTransform = transform.clone();
  }

  @override
  void setCaretRect(Rect rect) {
    _caretRect = rect;
  }

  // _MacOSTextInputBridgeDelegate implementation (synchronous Dart-source-of-truth
  // queries & mutations, also exposed for unit tests).

  /// Returns the current text from the attached [TextInputClient], or null if
  /// no client is attached.
  @visibleForTesting
  String? get currentText => _client?.currentTextEditingValue?.text;

  /// Returns the current selection range (UTF-16 code units) from the attached
  /// [TextInputClient], or null if invalid/detached.
  @override
  @visibleForTesting
  TextRange? get currentSelectedRange {
    final TextEditingValue? value = _client?.currentTextEditingValue;
    if (value == null || !value.selection.isValid) {
      return null;
    }
    return TextRange(start: value.selection.start, end: value.selection.end);
  }

  /// Returns the current composing (marked) range (UTF-16 code units) from the
  /// attached [TextInputClient], or null if not composing.
  @override
  @visibleForTesting
  TextRange? get currentMarkedRange {
    final TextEditingValue? value = _client?.currentTextEditingValue;
    if (value == null || !_isComposing(value)) {
      return null;
    }
    return value.composing;
  }

  /// Returns the clamped substring and actual range for
  /// `[location, location + length)` in UTF-16 code units, or null if out of
  /// bounds or detached.
  @override
  @visibleForTesting
  ({String text, TextRange actualRange})? getSubstring(int location, int length) {
    final String? text = currentText;
    if (text == null || location < 0 || location >= text.length) {
      return null;
    }
    final int clampedLength = math.max(0, math.min(length, text.length - location));
    final int end = location + clampedLength;
    return (text: text.substring(location, end), actualRange: TextRange(start: location, end: end));
  }

  /// Computes the bounding rect in Flutter view coordinates for the given
  /// character range using the current editable transform and caret rect.
  @override
  @visibleForTesting
  Rect? getFirstRectForCharacterRange(int location, int length) {
    final Rect? caretRect = _caretRect;
    final Matrix4? transform = _editableTransform;
    if (caretRect == null || transform == null) {
      return null;
    }
    return _transformRect(transform, caretRect);
  }

  /// Synchronously handles `NSTextInputClient.insertText:replacementRange:`
  /// against the attached [TextInputClient]'s current [TextEditingValue].
  @override
  @visibleForTesting
  void handleInsertText(String text, {int replacementLocation = -1, int replacementLength = 0}) {
    final TextInputClient? client = _client;
    final TextInputPlatformDelegate? delegate = _delegate;
    if (client == null || delegate == null) {
      return;
    }
    final TextEditingValue current = client.currentTextEditingValue ?? TextEditingValue.empty;
    final TextRange replacedRange = _resolveReplacementRange(
      current,
      replacementLocation: replacementLocation,
      replacementLength: replacementLength,
    );
    final String newText = current.text.replaceRange(replacedRange.start, replacedRange.end, text);
    final newSelection = TextSelection.collapsed(offset: replacedRange.start + text.length);
    _wasComposing = false;

    if (_configuration?.enableDeltaModel ?? false) {
      final TextEditingDelta delta = _buildDelta(
        oldText: current.text,
        replacedRange: replacedRange,
        replacementText: text,
        selection: newSelection,
        composing: TextRange.empty,
      );
      delegate.updateEditingValueWithDeltas(<TextEditingDelta>[delta]);
    } else {
      delegate.updateEditingValue(
        current.copyWith(text: newText, selection: newSelection, composing: TextRange.empty),
      );
    }
  }

  /// Synchronously handles
  /// `NSTextInputClient.setMarkedText:selectedRange:replacementRange:` against
  /// the attached [TextInputClient]'s current [TextEditingValue].
  @override
  @visibleForTesting
  void handleSetMarkedText(
    String text, {
    required int selectedLocation,
    required int selectedLength,
    int replacementLocation = -1,
    int replacementLength = 0,
  }) {
    final TextInputClient? client = _client;
    final TextInputPlatformDelegate? delegate = _delegate;
    if (client == null || delegate == null) {
      return;
    }
    final TextEditingValue current = client.currentTextEditingValue ?? TextEditingValue.empty;
    final TextRange replacedRange = _resolveReplacementRange(
      current,
      replacementLocation: replacementLocation,
      replacementLength: replacementLength,
    );
    final String newText = current.text.replaceRange(replacedRange.start, replacedRange.end, text);
    final TextRange newComposing = text.isEmpty
        ? TextRange.empty
        : TextRange(start: replacedRange.start, end: replacedRange.start + text.length);

    final int clampedSelectedBase = selectedLocation < 0
        ? text.length
        : selectedLocation.clamp(0, text.length);
    final int clampedSelectedExtent = selectedLocation < 0
        ? text.length
        : (selectedLocation + selectedLength).clamp(0, text.length);
    final newSelection = TextSelection(
      baseOffset: replacedRange.start + clampedSelectedBase,
      extentOffset: replacedRange.start + clampedSelectedExtent,
    );
    _wasComposing = !newComposing.isCollapsed && newComposing.isValid;

    if (_configuration?.enableDeltaModel ?? false) {
      final TextEditingDelta delta = _buildDelta(
        oldText: current.text,
        replacedRange: replacedRange,
        replacementText: text,
        selection: newSelection,
        composing: newComposing,
      );
      delegate.updateEditingValueWithDeltas(<TextEditingDelta>[delta]);
    } else {
      delegate.updateEditingValue(
        current.copyWith(text: newText, selection: newSelection, composing: newComposing),
      );
    }
  }

  /// Synchronously handles `NSTextInputClient.unmarkText`.
  @override
  @visibleForTesting
  void handleUnmarkText() {
    final TextInputClient? client = _client;
    final TextInputPlatformDelegate? delegate = _delegate;
    if (client == null || delegate == null) {
      return;
    }
    final TextEditingValue? current = client.currentTextEditingValue;
    if (current == null) {
      return;
    }
    _wasComposing = false;
    if (_configuration?.enableDeltaModel ?? false) {
      delegate.updateEditingValueWithDeltas(<TextEditingDelta>[
        TextEditingDeltaNonTextUpdate(
          oldText: current.text,
          selection: current.selection,
          composing: TextRange.empty,
        ),
      ]);
    } else {
      delegate.updateEditingValue(current.copyWith(composing: TextRange.empty));
    }
  }

  /// Synchronously handles `NSTextInputClient.doCommandBySelector:`.
  @override
  @visibleForTesting
  void handlePerformSelector(String selectorName) {
    if (_client == null) {
      return;
    }
    if (selectorName == 'insertNewline:') {
      _handleInsertNewline();
      return;
    }
    _delegate?.performSelector(selectorName);
  }

  void _handleInsertNewline() {
    final TextInputClient? client = _client;
    final TextInputPlatformDelegate? delegate = _delegate;
    final TextInputConfiguration? config = _configuration;
    if (client == null || delegate == null || config == null) {
      return;
    }
    if (_isComposing(client.currentTextEditingValue)) {
      handleUnmarkText();
    }
    if (config.inputType == TextInputType.multiline &&
        config.inputAction == TextInputAction.newline) {
      handleInsertText('\n');
    }
    delegate.performAction(config.inputAction);
  }

  // Helpers.

  static bool _isComposing(TextEditingValue? value) {
    return value != null && value.composing.isValid && !value.composing.isCollapsed;
  }

  // TODO(knopp): Move MatrixUtils from painting to foundation and use
  // MatrixUtils.transformRect here instead of duplicating the 4-corner
  // perspective transform.
  static Rect? _transformRect(Matrix4 transform, Rect rect) {
    final Float64List m = transform.storage;
    double minX = double.infinity;
    double minY = double.infinity;
    double maxX = double.negativeInfinity;
    double maxY = double.negativeInfinity;

    for (final (double px, double py) in <(double, double)>[
      (rect.left, rect.top),
      (rect.left, rect.bottom),
      (rect.right, rect.top),
      (rect.right, rect.bottom),
    ]) {
      double x = m[0] * px + m[4] * py + m[12];
      double y = m[1] * px + m[5] * py + m[13];
      final double w = m[3] * px + m[7] * py + m[15];
      if (w == 0.0) {
        return null;
      } else if (w != 1.0) {
        x /= w;
        y /= w;
      }
      if (x < minX) {
        minX = x;
      }
      if (y < minY) {
        minY = y;
      }
      if (x > maxX) {
        maxX = x;
      }
      if (y > maxY) {
        maxY = y;
      }
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  static TextRange _resolveReplacementRange(
    TextEditingValue current, {
    required int replacementLocation,
    required int replacementLength,
  }) {
    final int textLength = current.text.length;
    if (replacementLocation >= 0) {
      final int start = replacementLocation.clamp(0, textLength);
      final int end = (replacementLocation + replacementLength).clamp(0, textLength);
      return start <= end ? TextRange(start: start, end: end) : TextRange(start: end, end: start);
    }
    if (_isComposing(current)) {
      return TextRange(
        start: current.composing.start.clamp(0, textLength),
        end: current.composing.end.clamp(0, textLength),
      );
    }
    if (current.selection.isValid) {
      return TextRange(
        start: current.selection.start.clamp(0, textLength),
        end: current.selection.end.clamp(0, textLength),
      );
    }
    return TextRange.collapsed(textLength);
  }

  static TextEditingDelta _buildDelta({
    required String oldText,
    required TextRange replacedRange,
    required String replacementText,
    required TextSelection selection,
    required TextRange composing,
  }) {
    if (replacedRange.isCollapsed && replacementText.isNotEmpty) {
      return TextEditingDeltaInsertion(
        oldText: oldText,
        textInserted: replacementText,
        insertionOffset: replacedRange.start,
        selection: selection,
        composing: composing,
      );
    }
    if (!replacedRange.isCollapsed && replacementText.isEmpty) {
      return TextEditingDeltaDeletion(
        oldText: oldText,
        deletedRange: replacedRange,
        selection: selection,
        composing: composing,
      );
    }
    if (!replacedRange.isCollapsed && replacementText.isNotEmpty) {
      return TextEditingDeltaReplacement(
        oldText: oldText,
        replacementText: replacementText,
        replacedRange: replacedRange,
        selection: selection,
        composing: composing,
      );
    }
    return TextEditingDeltaNonTextUpdate(
      oldText: oldText,
      selection: selection,
      composing: composing,
    );
  }

  static String? _firstAutofillHint(AutofillConfiguration autofill) {
    if (!autofill.enabled || autofill.autofillHints.isEmpty) {
      return null;
    }
    return autofill.autofillHints.first;
  }

  static bool _enableAutocomplete(TextInputConfiguration config) {
    if (config.obscureText || !config.autofillConfiguration.enabled) {
      return false;
    }
    final String? hint = _firstAutofillHint(config.autofillConfiguration);
    if (hint == 'password' || hint == 'username') {
      return false;
    }
    return true;
  }

  static _MacOSTextInputContentType _contentType(TextInputConfiguration config) {
    final String? hint = _firstAutofillHint(config.autofillConfiguration);
    switch (hint) {
      case 'username':
        return _MacOSTextInputContentType.username;
      case 'password':
        return _MacOSTextInputContentType.password;
      case 'oneTimeCode':
        return _MacOSTextInputContentType.oneTimeCode;
    }
    return config.obscureText
        ? _MacOSTextInputContentType.password
        : _MacOSTextInputContentType.none;
  }
}

/// Content type values matching `FlutterTextInputContentType` in
/// `FlutterTextInputPlugin.h`.
enum _MacOSTextInputContentType { none, username, password, oneTimeCode }

/// Delegate implemented by [MacOSTextInputPlatform] to handle synchronous
/// queries and edits arriving from [_MacOSTextInputBridge].
abstract interface class _MacOSTextInputBridgeDelegate {
  TextRange? get currentSelectedRange;
  TextRange? get currentMarkedRange;
  ({String text, TextRange actualRange})? getSubstring(int location, int length);
  Rect? getFirstRectForCharacterRange(int location, int length);
  void handleInsertText(String text, {int replacementLocation = -1, int replacementLength = 0});
  void handleSetMarkedText(
    String text, {
    required int selectedLocation,
    required int selectedLength,
    int replacementLocation = -1,
    int replacementLength = 0,
  });
  void handleUnmarkText();
  void handlePerformSelector(String selectorName);
}

/// FFI bridge between [MacOSTextInputPlatform] and the macOS engine's
/// `FlutterTextInputPlugin`.
class _MacOSTextInputBridge {
  _MacOSTextInputBridge() {
    if (!Platform.isMacOS) {
      throw UnsupportedError('MacOSTextInputPlatform is only supported on macOS.');
    }
    assert(
      PlatformDispatcher.instance.engineId != null,
      'MacOSTextInputPlatform requires a non-null PlatformDispatcher.engineId.',
    );
  }

  _MacOSTextInputBridgeDelegate? _delegate;

  // Synchronous isolate-local native callables registered with FlutterTextInputPlugin.
  NativeCallable<_GetSubstringNative>? _getSubstringCallable;
  NativeCallable<_GetRangeNative>? _getSelectedRangeCallable;
  NativeCallable<_GetRangeNative>? _getMarkedRangeCallable;
  NativeCallable<_GetFirstRectNative>? _getFirstRectCallable;
  NativeCallable<_InsertTextNative>? _insertTextCallable;
  NativeCallable<_SetMarkedTextNative>? _setMarkedTextCallable;
  NativeCallable<_UnmarkTextNative>? _unmarkTextCallable;
  NativeCallable<_PerformSelectorNative>? _performSelectorCallable;

  int get _engineId => PlatformDispatcher.instance.engineId!;

  void initialize(_MacOSTextInputBridgeDelegate delegate) {
    _delegate = delegate;

    _getSubstringCallable = NativeCallable<_GetSubstringNative>.isolateLocal(_onGetSubstring);
    _getSelectedRangeCallable = NativeCallable<_GetRangeNative>.isolateLocal(_onGetSelectedRange);
    _getMarkedRangeCallable = NativeCallable<_GetRangeNative>.isolateLocal(_onGetMarkedRange);
    _getFirstRectCallable = NativeCallable<_GetFirstRectNative>.isolateLocal(
      _onGetFirstRect,
      exceptionalReturn: false,
    );
    _insertTextCallable = NativeCallable<_InsertTextNative>.isolateLocal(_onInsertText);
    _setMarkedTextCallable = NativeCallable<_SetMarkedTextNative>.isolateLocal(_onSetMarkedText);
    _unmarkTextCallable = NativeCallable<_UnmarkTextNative>.isolateLocal(_onUnmarkText);
    _performSelectorCallable = NativeCallable<_PerformSelectorNative>.isolateLocal(
      _onPerformSelector,
    );

    final Pointer<_FlutterTextInputCallbacks> callbacks = _allocator<_FlutterTextInputCallbacks>();
    callbacks.ref
      ..getSubstring = _getSubstringCallable!.nativeFunction
      ..getSelectedRange = _getSelectedRangeCallable!.nativeFunction
      ..getMarkedRange = _getMarkedRangeCallable!.nativeFunction
      ..getFirstRect = _getFirstRectCallable!.nativeFunction
      ..insertText = _insertTextCallable!.nativeFunction
      ..setMarkedText = _setMarkedTextCallable!.nativeFunction
      ..unmarkText = _unmarkTextCallable!.nativeFunction
      ..performSelector = _performSelectorCallable!.nativeFunction;

    _nativeInitialize(_engineId, callbacks);
    _allocator.free(callbacks);
  }

  void dispose() {
    _nativeDispose(_engineId);
    _getSubstringCallable?.close();
    _getSelectedRangeCallable?.close();
    _getMarkedRangeCallable?.close();
    _getFirstRectCallable?.close();
    _insertTextCallable?.close();
    _setMarkedTextCallable?.close();
    _unmarkTextCallable?.close();
    _performSelectorCallable?.close();
    _getSubstringCallable = null;
    _getSelectedRangeCallable = null;
    _getMarkedRangeCallable = null;
    _getFirstRectCallable = null;
    _insertTextCallable = null;
    _setMarkedTextCallable = null;
    _unmarkTextCallable = null;
    _performSelectorCallable = null;
    _delegate = null;
  }

  void attach({
    required int viewId,
    required bool enableAutocomplete,
    required _MacOSTextInputContentType contentType,
  }) {
    _nativeAttach(_engineId, viewId, enableAutocomplete, contentType.index);
  }

  void detach() {
    _nativeDetach(_engineId);
  }

  void show() {
    _nativeShow(_engineId);
  }

  void hide() {
    _nativeHide(_engineId);
  }

  void updateConfig({
    required bool enableAutocomplete,
    required _MacOSTextInputContentType contentType,
  }) {
    _nativeUpdateConfig(_engineId, enableAutocomplete, contentType.index);
  }

  void discardMarkedText() {
    _nativeDiscardMarkedText(_engineId);
  }

  // Native FFI callback trampolines.

  Pointer<Uint16> _onGetSubstring(
    int location,
    int length,
    Pointer<_FlutterTextInputRange> outActualRange,
  ) {
    final ({String text, TextRange actualRange})? result = _delegate?.getSubstring(
      location,
      length,
    );
    if (result == null) {
      outActualRange.ref
        ..location = -1
        ..length = 0;
      return nullptr;
    }
    outActualRange.ref
      ..location = result.actualRange.start
      ..length = result.actualRange.end - result.actualRange.start;
    return result.text.toNativeUtf16();
  }

  void _onGetSelectedRange(Pointer<_FlutterTextInputRange> outRange) {
    final TextRange? range = _delegate?.currentSelectedRange;
    if (range == null) {
      outRange.ref
        ..location = -1
        ..length = 0;
    } else {
      outRange.ref
        ..location = range.start
        ..length = range.end - range.start;
    }
  }

  void _onGetMarkedRange(Pointer<_FlutterTextInputRange> outRange) {
    final TextRange? range = _delegate?.currentMarkedRange;
    if (range == null) {
      outRange.ref
        ..location = -1
        ..length = 0;
    } else {
      outRange.ref
        ..location = range.start
        ..length = range.end - range.start;
    }
  }

  bool _onGetFirstRect(int location, int length, Pointer<_FlutterTextInputRect> outRect) {
    final Rect? rect = _delegate?.getFirstRectForCharacterRange(location, length);
    if (rect == null) {
      return false;
    }
    outRect.ref
      ..x = rect.left
      ..y = rect.top
      ..width = rect.width
      ..height = rect.height;
    return true;
  }

  void _onInsertText(
    Pointer<Uint16> textPtr,
    int textLength,
    int replacementLocation,
    int replacementLength,
  ) {
    final String text = _fromNativeUtf16(textPtr, textLength);
    _delegate?.handleInsertText(
      text,
      replacementLocation: replacementLocation,
      replacementLength: replacementLength,
    );
  }

  void _onSetMarkedText(
    Pointer<Uint16> textPtr,
    int textLength,
    int selectedLocation,
    int selectedLength,
    int replacementLocation,
    int replacementLength,
  ) {
    final String text = _fromNativeUtf16(textPtr, textLength);
    _delegate?.handleSetMarkedText(
      text,
      selectedLocation: selectedLocation,
      selectedLength: selectedLength,
      replacementLocation: replacementLocation,
      replacementLength: replacementLength,
    );
  }

  void _onUnmarkText() {
    _delegate?.handleUnmarkText();
  }

  void _onPerformSelector(Pointer<Uint16> selectorPtr, int length) {
    if (selectorPtr == nullptr || length <= 0) {
      return;
    }
    _delegate?.handlePerformSelector(_fromNativeUtf16(selectorPtr, length));
  }
}

// Native FFI struct & symbol declarations matching FlutterTextInputPlugin.h.

final class _FlutterTextInputRange extends Struct {
  @Int64()
  external int location;

  @Int64()
  external int length;
}

final class _FlutterTextInputRect extends Struct {
  @Double()
  external double x;

  @Double()
  external double y;

  @Double()
  external double width;

  @Double()
  external double height;
}

typedef _GetSubstringNative = Pointer<Uint16> Function(
  Int64,
  Int64,
  Pointer<_FlutterTextInputRange>,
);
typedef _GetRangeNative = Void Function(Pointer<_FlutterTextInputRange>);
typedef _GetFirstRectNative = Bool Function(Int64, Int64, Pointer<_FlutterTextInputRect>);
typedef _InsertTextNative = Void Function(Pointer<Uint16>, Int64, Int64, Int64);
typedef _SetMarkedTextNative = Void Function(Pointer<Uint16>, Int64, Int64, Int64, Int64, Int64);
typedef _UnmarkTextNative = Void Function();
typedef _PerformSelectorNative = Void Function(Pointer<Uint16>, Int64);

final class _FlutterTextInputCallbacks extends Struct {
  external Pointer<NativeFunction<_GetSubstringNative>> getSubstring;
  external Pointer<NativeFunction<_GetRangeNative>> getSelectedRange;
  external Pointer<NativeFunction<_GetRangeNative>> getMarkedRange;
  external Pointer<NativeFunction<_GetFirstRectNative>> getFirstRect;
  external Pointer<NativeFunction<_InsertTextNative>> insertText;
  external Pointer<NativeFunction<_SetMarkedTextNative>> setMarkedText;
  external Pointer<NativeFunction<_UnmarkTextNative>> unmarkText;
  external Pointer<NativeFunction<_PerformSelectorNative>> performSelector;
}

@Native<Void Function(Int64, Pointer<_FlutterTextInputCallbacks>)>(
  symbol: 'InternalFlutter_TextInput_Initialize',
)
external void _nativeInitialize(int engineId, Pointer<_FlutterTextInputCallbacks> callbacks);

@Native<Void Function(Int64)>(symbol: 'InternalFlutter_TextInput_Dispose')
external void _nativeDispose(int engineId);

@Native<Void Function(Int64, Int64, Bool, Int32)>(symbol: 'InternalFlutter_TextInput_Attach')
external void _nativeAttach(int engineId, int viewId, bool enableAutocomplete, int contentType);

@Native<Void Function(Int64)>(symbol: 'InternalFlutter_TextInput_Detach')
external void _nativeDetach(int engineId);

@Native<Void Function(Int64)>(symbol: 'InternalFlutter_TextInput_Show')
external void _nativeShow(int engineId);

@Native<Void Function(Int64)>(symbol: 'InternalFlutter_TextInput_Hide')
external void _nativeHide(int engineId);

@Native<Void Function(Int64, Bool, Int32)>(symbol: 'InternalFlutter_TextInput_UpdateConfig')
external void _nativeUpdateConfig(int engineId, bool enableAutocomplete, int contentType);

@Native<Void Function(Int64)>(symbol: 'InternalFlutter_TextInput_DiscardMarkedText')
external void _nativeDiscardMarkedText(int engineId);

// FFI allocator & UTF-16 helpers (matching _window_macos.dart).

typedef _PosixCallocNative = Pointer<Void> Function(IntPtr num, IntPtr size);

@Native<_PosixCallocNative>(symbol: 'calloc')
external Pointer<Void> _posixCalloc(int num, int size);

@Native<Void Function(Pointer<NativeType>)>(symbol: 'free')
external void _posixFree(Pointer<NativeType> ptr);

const _CallocAllocator _allocator = _CallocAllocator._();

final class _CallocAllocator implements Allocator {
  const _CallocAllocator._();

  @override
  Pointer<T> allocate<T extends NativeType>(int byteCount, {int? alignment}) {
    final Pointer<T> result = _posixCalloc(byteCount, 1).cast();
    if (result.address == 0) {
      throw ArgumentError('Could not allocate $byteCount bytes.');
    }
    return result;
  }

  @override
  void free(Pointer<NativeType> pointer) {
    _posixFree(pointer);
  }
}

String _fromNativeUtf16(Pointer<Uint16> codeUnits, int length) {
  if (codeUnits == nullptr || length <= 0) {
    return '';
  }
  return String.fromCharCodes(codeUnits.asTypedList(length));
}

extension _StringUtf16Pointer on String {
  Pointer<Uint16> toNativeUtf16({Allocator allocator = _allocator}) {
    final List<int> units = codeUnits;
    if (units.isEmpty) {
      return nullptr;
    }
    final Pointer<Uint16> result = allocator<Uint16>(units.length);
    result.asTypedList(units.length).setAll(0, units);
    return result;
  }
}
