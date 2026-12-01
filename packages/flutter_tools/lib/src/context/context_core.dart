// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Mixin for classes that hold a narrower context interface [C] and want
/// unqualified access to the getters exposed by [C] (e.g. `logger` instead
/// of `context.logger`).
mixin HasContext<C> {
  C get context;
}
