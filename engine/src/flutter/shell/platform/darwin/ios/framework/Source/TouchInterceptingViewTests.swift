// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit
import WebKit

@testable import InternalFlutterSwift

/// A gesture recognizer that records changes to `isEnabled`.
@objc(FakeTouchEventsGestureRecognizer)
private final class FakeTouchEventsGestureRecognizer: UIGestureRecognizer {
  /// The values `isEnabled` has been set to, in order.
  var isEnabledChanges: [Bool] = []

  override var isEnabled: Bool {
    didSet {
      isEnabledChanges.append(isEnabled)
    }
  }
}

/// Tests workarounds in `TouchInterceptingView` for UIKit and WebKit bugs.
@MainActor
struct TouchInterceptingViewTests {
  private func makeTouchInterceptingView() -> TouchInterceptingView {
    TouchInterceptingView(
      embeddedView: UIView(), touchTargetProvider: { nil },
      gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicyEager)
  }

  /// Verifies that `hitTest(_:with:)` asks for the touch target on every call rather than keeping
  /// the first one, and passes the touch behind the platform view while there's none.
  @Test func hitTestAsksForTheTouchTargetOnEveryCall() {
    var providerCallCount = 0
    let view = TouchInterceptingView(
      embeddedView: UIView(),
      touchTargetProvider: {
        providerCallCount += 1
        return nil
      },
      gestureRecognizersBlockingPolicy:
        FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture)
    view.frame = CGRect(x: 0, y: 0, width: 100, height: 100)

    #expect(view.hitTest(CGPoint(x: 1, y: 1), with: UIEvent()) == nil)
    #expect(view.hitTest(CGPoint(x: 1, y: 1), with: UIEvent()) == nil)
    #expect(providerCallCount == 2)
  }

  /// Verifies that resetting the forwarding recognizer replaces it on the view and in the delaying
  /// recognizer, so that the delaying recognizer never requires the new one to fail.
  @Test func forceResetReplacesTheForwardingRecognizer() throws {
    let view = makeTouchInterceptingView()
    let delayingRecognizer = try #require(
      view.gestureRecognizers?.compactMap { $0 as? DelayingGestureRecognizer }.first)
    let oldForwardingRecognizer = try #require(
      view.gestureRecognizers?.compactMap { $0 as? ForwardingGestureRecognizer }.first)

    view.forceResetForwardingGestureRecognizerState()

    let forwardingRecognizers =
      view.gestureRecognizers?.compactMap { $0 as? ForwardingGestureRecognizer } ?? []
    #expect(forwardingRecognizers.count == 1)
    let newForwardingRecognizer = try #require(forwardingRecognizers.first)
    #expect(newForwardingRecognizer !== oldForwardingRecognizer)
    #expect(delayingRecognizer.forwardingRecognizer === newForwardingRecognizer)
  }

  /// Verifies that a web view is found however deeply it's nested, as in the AdMob banner, which
  /// has a web view at depth 7.
  @Test func containsWebViewFindsANestedWebView() {
    let view = makeTouchInterceptingView()
    let root = UIView()
    var parent = root
    for _ in 0..<6 {
      let child = UIView()
      parent.addSubview(child)
      parent = child
    }
    parent.addSubview(WKWebView())

    #expect(view.containsWebView(root))
  }

  /// Verifies that a hierarchy without a web view isn't reported as containing one.
  @Test func containsWebViewIgnoresHierarchiesWithoutAWebView() {
    let view = makeTouchInterceptingView()
    let root = UIView()
    root.addSubview(UIView())

    #expect(!view.containsWebView(root))
  }

  /// Verifies that the enabled touch events recognizers inside a web view are disabled and
  /// re-enabled, and that disabled ones and ones outside a web view are left alone.
  @Test func searchAndFixWebViewResetsEnabledTouchEventsRecognizersInWebViews() {
    let view = makeTouchInterceptingView()
    let root = UIView()
    let container = UIView()
    let webView = WKWebView()
    let webViewSubview = UIView()
    root.addSubview(container)
    container.addSubview(webView)
    webView.addSubview(webViewSubview)

    let enabledRecognizer = FakeTouchEventsGestureRecognizer()
    webViewSubview.addGestureRecognizer(enabledRecognizer)
    let disabledRecognizer = FakeTouchEventsGestureRecognizer()
    disabledRecognizer.isEnabled = false
    disabledRecognizer.isEnabledChanges = []
    webViewSubview.addGestureRecognizer(disabledRecognizer)
    let recognizerOutsideWebView = FakeTouchEventsGestureRecognizer()
    container.addGestureRecognizer(recognizerOutsideWebView)

    view.searchAndFixWebView(root)

    #expect(enabledRecognizer.isEnabledChanges == [false, true])
    #expect(disabledRecognizer.isEnabledChanges.isEmpty)
    #expect(recognizerOutsideWebView.isEnabledChanges.isEmpty)
  }
}
