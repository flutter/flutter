// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

@MainActor
@Suite struct UIViewFirstResponderTests {

  /// Verifies the result when the view itself becomes the first responder.
  @Test func viewItselfBecomesFirstResponder() throws {
    // For a view to become the first responder, it must be a descendant of a `UIWindow`.
    let window = UIWindow()
    let textField = UITextField()
    window.addSubview(textField)

    textField.becomeFirstResponder()
    try #require(textField.isFirstResponder)
    #expect(textField.flt_hasFirstResponderInViewHierarchySubtree)
    textField.resignFirstResponder()
    try #require(!textField.isFirstResponder)
    #expect(!textField.flt_hasFirstResponderInViewHierarchySubtree)
  }

  /// Verifies the result when a descendant of the view becomes the first responder.
  @Test func descendantViewBecomesFirstResponder() throws {
    // For a view to become the first responder, it must be a descendant of a `UIWindow`.
    let window = UIWindow()
    let view = UIView()
    let childView = UIView()
    let textField = UITextField()
    window.addSubview(view)
    view.addSubview(childView)
    childView.addSubview(textField)

    textField.becomeFirstResponder()
    try #require(textField.isFirstResponder)
    #expect(view.flt_hasFirstResponderInViewHierarchySubtree)
    textField.resignFirstResponder()
    try #require(!textField.isFirstResponder)
    #expect(!view.flt_hasFirstResponderInViewHierarchySubtree)
  }

  /// Verifies that a first responder outside the view's subtree doesn't count.
  @Test func firstResponderOutsideTheSubtreeIsIgnored() throws {
    // For a view to become the first responder, it must be a descendant of a `UIWindow`.
    let window = UIWindow()
    let sibling = UIView()
    let textField = UITextField()
    let textFieldChild = UIView()
    window.addSubview(sibling)
    window.addSubview(textField)
    textField.addSubview(textFieldChild)

    textField.becomeFirstResponder()
    defer { textField.resignFirstResponder() }
    try #require(textField.isFirstResponder)

    #expect(!sibling.flt_hasFirstResponderInViewHierarchySubtree)
    #expect(!textFieldChild.flt_hasFirstResponderInViewHierarchySubtree)
  }
}
