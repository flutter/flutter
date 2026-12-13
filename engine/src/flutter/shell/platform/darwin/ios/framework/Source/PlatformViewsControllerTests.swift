// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

// The Swift name of the type under test, which is still implemented in Objective-C.
private typealias PlatformViewsController = FlutterPlatformViewsController

/// The view type that `makeController(view:)` registers a factory for.
private let fakeViewType = "fake"

/// A platform view whose `view` is the view it was created with.
private final class FakePlatformView: NSObject, FlutterPlatformView {
  private let embeddedView: UIView

  init(view: UIView) {
    embeddedView = view
  }

  func view() -> UIView {
    embeddedView
  }
}

/// A factory that creates platform views whose `view` is the view it was created with.
private final class FakePlatformViewFactory: NSObject, FlutterPlatformViewFactory {
  private let view: UIView

  init(view: UIView) {
    self.view = view
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?)
    -> FlutterPlatformView
  {
    FakePlatformView(view: view)
  }
}

/// Returns a controller with a factory registered for `fakeViewType` that creates platform views
/// whose `view` is `view`, or a new view if `view` is nil.
@MainActor
private func makeController(view: UIView? = nil) -> PlatformViewsController {
  let controller = PlatformViewsController()
  controller.register(
    FakePlatformViewFactory(view: view ?? UIView()), withId: fakeViewType,
    gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicyEager)
  return controller
}

/// Sends the `flutter/platform_views` method call `method` to `controller`, and returns the result.
///
/// Records an issue at `sourceLocation` if `controller` doesn't call the result callback.
@MainActor
private func send(
  _ method: String, _ arguments: Any?, to controller: PlatformViewsController,
  sourceLocation: SourceLocation = #_sourceLocation
) -> Any? {
  var result: Any?
  var resultCalled = false
  controller.onMethodCall(FlutterMethodCall(methodName: method, arguments: arguments)) {
    result = $0
    resultCalled = true
  }
  #expect(
    resultCalled, "The controller didn't call the result callback.",
    sourceLocation: sourceLocation)
  return result
}

/// Returns the arguments of a `create` method call.
private func createArguments(id: Int, viewType: String = fakeViewType) -> [String: Any] {
  ["id": id, "viewType": viewType, "gestureBlockingPolicy": "eager"]
}

/// Tests the `flutter/platform_views` method call handling of `PlatformViewsController`.
@MainActor
struct PlatformViewsControllerTests {

  @Test func createWithAnExistingIdReportsRecreatingView() {
    let controller = makeController()
    #expect(send("create", createArguments(id: 42), to: controller) == nil)

    let result = send("create", createArguments(id: 42), to: controller)

    #expect((result as? FlutterError)?.code == "recreating_view")
  }

  @Test func createWithAnUnregisteredViewTypeReportsUnregisteredViewType() {
    let controller = makeController()

    let result = send("create", createArguments(id: 42, viewType: "unregistered"), to: controller)

    #expect((result as? FlutterError)?.code == "unregistered_view_type")
    #expect(controller.platformView(forId: 42) == nil)
  }

  @Test func disposeOfAnUnknownViewReportsUnknownView() {
    let controller = makeController()

    let result = send("dispose", 42, to: controller)

    #expect((result as? FlutterError)?.code == "unknown_view")
  }

  @Test(arguments: ["acceptGesture", "rejectGesture"])
  func gestureCallForAnUnknownViewReportsUnknownView(method: String) {
    let controller = makeController()

    let result = send(method, ["id": 42], to: controller)

    #expect((result as? FlutterError)?.code == "unknown_view")
  }

  @Test(arguments: ["acceptGesture", "rejectGesture"])
  func gestureCallForAKnownViewSucceeds(method: String) {
    let controller = makeController()
    #expect(send("create", createArguments(id: 42), to: controller) == nil)

    let result = send(method, ["id": 42], to: controller)

    #expect(result == nil)
  }

  @Test func firstResponderPlatformViewIdIsTheViewContainingTheFirstResponder() throws {
    let textField = UITextField()
    let controller = makeController(view: textField)
    #expect(send("create", createArguments(id: 42), to: controller) == nil)
    #expect(controller.firstResponderPlatformViewId() == -1)

    // A view must be in a window to become the first responder, so add the platform view's root
    // view to one.
    var rootView: UIView = textField
    while let superview = rootView.superview {
      rootView = superview
    }
    let window = UIWindow()
    window.addSubview(rootView)
    textField.becomeFirstResponder()
    defer { textField.resignFirstResponder() }
    try #require(textField.isFirstResponder)

    #expect(controller.firstResponderPlatformViewId() == 42)
  }
}
