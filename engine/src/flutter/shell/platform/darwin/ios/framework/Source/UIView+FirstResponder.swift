// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

extension UIView {
  /// Whether this view or any of its descendants is the first responder.
  var hasFirstResponderInViewHierarchySubtree: Bool {
    isFirstResponder || subviews.contains(where: \.hasFirstResponderInViewHierarchySubtree)
  }
}
