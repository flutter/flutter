// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:js_interop';

@JS('window.__flutterWidgetPreviewCloseDtd')
external JSFunction? get _jsCloseDtd;

@JS('window.__flutterWidgetPreviewCloseDtd')
external set _jsCloseDtd(JSFunction? callback);

/// Closes any DTD connection left open by a previous isolate in the same
/// browser tab after a DDC hot restart.
void closeStaleDtdConnection() {
  final JSFunction? close = _jsCloseDtd;
  _jsCloseDtd = null;
  close?.callAsFunction();
}

/// Registers [close] to tear down the active DTD connection on the next
/// web hot restart, or clears the hook when `null`.
void registerDtdConnectionCleanup(void Function()? close) {
  _jsCloseDtd = close?.toJS;
}
