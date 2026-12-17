// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// The view that wraps an embedded platform view.
///
/// This view has two roles:
/// 1. Delaying or preventing touch events from reaching the embedded view.
/// 2. Dispatching all events that are hit tested to the embedded view to the Flutter view.
@objc(FlutterTouchInterceptingView)
final class TouchInterceptingView: UIView {

  /// The plugin-provided view that this view wraps.
  private(set) weak var embeddedView: UIView?

  /// The gesture recognizers blocking policy of the platform view.
  @objc let blockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicy

  /// The object to return as this view's `accessibilityContainer`.
  @objc var flutterAccessibilityContainer: Any?

  private weak var platformViewsController: PlatformViewsController?

  private weak var flutterViewController: (UIViewController & FlutterViewResponder)?

  /// The recognizer that delays touches from reaching the embedded view until the framework
  /// accepts or rejects the gesture.
  ///
  /// This is nil only for views created with `init(frame:)`, which is used by tests.
  private var delayingRecognizer: DelayingGestureRecognizer?

  /// Creates a view that wraps `embeddedView` and handles its gestures according to
  /// `blockingPolicy`.
  init(
    embeddedView: UIView, platformViewsController: PlatformViewsController,
    gestureRecognizersBlockingPolicy blockingPolicy:
      FlutterPlatformViewGestureRecognizersBlockingPolicy
  ) {
    self.embeddedView = embeddedView
    self.platformViewsController = platformViewsController
    self.flutterViewController = platformViewsController.flutterViewController
    self.blockingPolicy = blockingPolicy
    super.init(frame: embeddedView.frame)

    isMultipleTouchEnabled = true
    embeddedView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    addSubview(embeddedView)

    let forwardingRecognizer = ForwardingGestureRecognizer(
      target: self, platformViewsController: platformViewsController)
    let delayingRecognizer = DelayingGestureRecognizer(
      target: self, forwardingRecognizer: forwardingRecognizer)
    self.delayingRecognizer = delayingRecognizer

    // For hit test, don't block gestures using delaying recognizer. However, we still forward
    // touches so Flutter can process it in its gesture arena (e.g. dismiss a drop-down menu when
    // tapping outside of the menu but inside the platform view).
    if blockingPolicy != FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture {
      addGestureRecognizer(delayingRecognizer)
    }
    addGestureRecognizer(forwardingRecognizer)
  }

  /// Creates a view with no embedded view or gesture recognizers, for tests.
  override init(frame: CGRect) {
    blockingPolicy = FlutterPlatformViewGestureRecognizersBlockingPolicyEager
    super.init(frame: frame)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Replaces the forwarding gesture recognizer with a new one.
  ///
  /// When an iPad pencil is involved in a finger touch gesture, the forwarding recognizer isn't
  /// reset to the possible state, and is stuck in the failed state, which blocks subsequent
  /// touches. Recreating the recognizer resets its state.
  /// See: https://github.com/flutter/flutter/issues/136244
  func forceResetForwardingGestureRecognizerState() {
    guard let delayingRecognizer else {
      return
    }
    let oldForwardingRecognizer = delayingRecognizer.forwardingRecognizer
    guard let newForwardingRecognizer = oldForwardingRecognizer.recreateRecognizer(withTarget: self)
    else {
      return
    }
    delayingRecognizer.forwardingRecognizer = newForwardingRecognizer
    removeGestureRecognizer(oldForwardingRecognizer)
    addGestureRecognizer(newForwardingRecognizer)
  }

  /// Stops delaying any active touch sequence, and lets it reach the embedded view.
  func releaseGesture() {
    delayingRecognizer?.state = .failed
  }

  /// Prevents the touch sequence from ever reaching the embedded view.
  @objc func blockGesture() {
    switch blockingPolicy {
    case FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture:
      // No-op. Handled by hit test.
      break
    case FlutterPlatformViewGestureRecognizersBlockingPolicyEager:
      // We block all other gesture recognizers immediately in this policy.
      delayingRecognizer?.state = .ended
      applyWebViewWorkarounds()
    case FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded:
      guard let delayingRecognizer else {
        break
      }
      if delayingRecognizer.touchesEndedWithoutBlocking {
        // If `touchesEnded` of the delaying recognizer has already been called, set its state to
        // ended as soon as possible.
        delayingRecognizer.state = .ended
      } else if delayingRecognizer.numberOfTouches > 0 {
        // A touch is in progress, so tell the delaying recognizer to set its state to ended when
        // `touchesEnded` is called.
        // TODO(cbracken): Remove this check once the framework stops rejecting touches that the
        // platform view never received. https://github.com/flutter/flutter/issues/198280
        delayingRecognizer.shouldEndInNextTouchesEnded = true
      }
    default:
      break
    }
  }

  /// Works around web views whose links aren't tappable after `blockGesture()` ends the delaying
  /// recognizer.
  private func applyWebViewWorkarounds() {
    guard let embeddedView else {
      return
    }
    if #available(iOS 26.4, *) {
      // Skip workaround as this non-tappable web view bug has been fixed on iOS 26.4.
      // See: https://github.com/WebKit/WebKit/pull/57358.
    } else if #available(iOS 26.0, *) {
      // This performs a nested DFS, with the outer one searching for any web view, and the inner
      // one searching for a TouchEventsGestureRecognizer inside the web view. Once found, disable
      // and immediately reenable it to reset its state.
      // TODO(hellohuanlin): remove this flag after it is battle tested.
      if !isWebViewGestureResetDisabled {
        searchAndFixWebView(embeddedView)
      }
    } else if #available(iOS 18.2, *) {
      // On iOS 18.2, WKWebView's internal recognizer likely caches the old state of its blocking
      // recognizers (i.e. delaying recognizer), resulting in non-tappable links. See
      // https://github.com/flutter/flutter/issues/158961. Removing and adding back the delaying
      // recognizer solves the problem, possibly because UIKit notifies all the recognizers
      // related to (blocking or blocked by) this recognizer. It is not possible to inject this
      // workaround from the web view plugin level. Right now we only observe this issue for
      // FlutterPlatformViewGestureRecognizersBlockingPolicyEager, but we should try it if a
      // similar issue arises for the other policy.
      //
      // The 1P web view plugin provides a WKWebView itself as the platform view. However, some 3P
      // plugins provide wrappers of WKWebView instead, and AdMob banner has a WKWebView at depth
      // 7. So we perform DFS to search the view hierarchy.
      if let delayingRecognizer, containsWebView(embeddedView) {
        removeGestureRecognizer(delayingRecognizer)
        addGestureRecognizer(delayingRecognizer)
      }
    }
  }

  /// Whether the app disables the iOS 26 web view gesture reset workaround, with the
  /// `FLTDisableWebViewGestureReset` Info.plist key.
  private var isWebViewGestureResetDisabled: Bool {
    let value = Bundle.main.object(forInfoDictionaryKey: "FLTDisableWebViewGestureReset")
    return (value as? NSNumber)?.boolValue ?? (value as? NSString)?.boolValue ?? false
  }

  /// Returns whether `view` or any of its descendants is a web view.
  func containsWebView(_ view: UIView) -> Bool {
    view is WKWebView || view.subviews.contains { containsWebView($0) }
  }

  /// Resets the touch events gesture recognizers of the web views in `view`'s hierarchy.
  func searchAndFixWebView(_ view: UIView) {
    if view is WKWebView {
      searchAndFixWebViewGestureRecognizer(view)
    } else {
      for subview in view.subviews {
        searchAndFixWebView(subview)
      }
    }
  }

  /// Resets the enabled touch events gesture recognizers in `view`'s hierarchy.
  private func searchAndFixWebViewGestureRecognizer(_ view: UIView) {
    for recognizer in view.gestureRecognizers ?? [] {
      // This is to fix a bug on iOS 26 where web view link is not tappable.
      // We reset the web view's WKTouchEventsGestureRecognizer in a bad state
      // by disabling and re-enabling it.
      // See: https://github.com/flutter/flutter/issues/175099.
      // See also: https://github.com/flutter/engine/pull/56804 for an explanation of the
      // bug on iOS 18.2, which is still valid on iOS 26.
      // Warning: This is just a quick fix that patches the bug. For example,
      // touches on a drawing website is still not completely blocked. A proper solution
      // should rely on overriding the hitTest behavior.
      // See: https://github.com/flutter/flutter/issues/179916.
      if recognizer.isEnabled
        && NSStringFromClass(type(of: recognizer)).hasSuffix("TouchEventsGestureRecognizer")
      {
        recognizer.isEnabled = false
        recognizer.isEnabled = true
      }
    }
    for subview in view.subviews {
      searchAndFixWebViewGestureRecognizer(subview)
    }
  }

  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    // In release mode, this view's init is called before `flutterViewController` is set on the
    // platform views controller.
    if flutterViewController == nil {
      flutterViewController = platformViewsController?.flutterViewController
    }
    // Consult the framework on whether the touch should be handled by the platform view.
    // If not, Flutter UI covers the platform view here, so hit-testing continues behind it.
    // If so, the touch should continue to the standard hit-testing (through super), allowing the
    // touch to be delivered to the underlying native platform view or one of its subviews.
    guard let flutterViewController,
      flutterViewController.platformViewShouldAcceptTouch(
        atTouchBeganLocation: convert(point, to: flutterViewController.view))
    else {
      return nil
    }
    return super.hitTest(point, with: event)
  }

  // This view consumes touches rather than passing them up to its superview, so the touch event
  // methods don't call super.
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {}

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}

  // `accessibilityContainer` isn't declared publicly on `UIView`, so this overrides it by selector.
  @objc func accessibilityContainer() -> Any? {
    flutterAccessibilityContainer
  }
}

/// A gesture recognizer that delays touch events from being dispatched to the responder chain
/// until it fails to recognize a gesture.
///
/// This recognizer only fails when the framework asks it to (with the `acceptGesture` platform views
/// method channel call). This is how the framework delays or prevents the embedded view from
/// receiving a touch sequence.
@objc(FlutterDelayingGestureRecognizer)
final class DelayingGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {

  /// Whether to set the state to ended in the next `touchesEnded`.
  @objc var shouldEndInNextTouchesEnded = false

  /// Whether `touchesEnded` has been called without setting the state to ended.
  var touchesEndedWithoutBlocking = false

  /// The recognizer that forwards touches to the Flutter view, which this recognizer never
  /// requires to fail.
  var forwardingRecognizer: ForwardingGestureRecognizer

  init(target: Any?, forwardingRecognizer: ForwardingGestureRecognizer) {
    self.forwardingRecognizer = forwardingRecognizer
    super.init(target: target, action: nil)
    delaysTouchesBegan = true
    delaysTouchesEnded = true
    delegate = self
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    // The forwarding gesture recognizer should always get all touch events, so it should not be
    // required to fail by any other gesture recognizer.
    otherGestureRecognizer !== forwardingRecognizer && otherGestureRecognizer !== self
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    otherGestureRecognizer === self
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    touchesEndedWithoutBlocking = false
    super.touchesBegan(touches, with: event)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    if shouldEndInNextTouchesEnded {
      state = .ended
      shouldEndInNextTouchesEnded = false
    } else {
      touchesEndedWithoutBlocking = true
    }
    super.touchesEnded(touches, with: event)
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    state = .failed
  }
}

/// A gesture recognizer that forwards touches to the Flutter view.
///
/// While `DelayingGestureRecognizer` prevents touches from reaching the responder chain, they
/// don't reach the Flutter view (and so the framework) either. This recognizer dispatches them to
/// the Flutter view directly.
///
/// If the framework decides to dispatch touches to the embedded view, it fails the delaying
/// recognizer, which sends them up the responder chain. Since the embedded view handles them, they
/// don't reach the framework in this phase either, so this recognizer also dispatches them to the
/// Flutter view.
@objc(ForwardingGestureRecognizer)
final class ForwardingGestureRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {

  /// The controller that has a reference to the `FlutterViewController` to dispatch touches to.
  ///
  /// The platform views controller's lifecycle is bound to the engine, which should always outlive
  /// the `FlutterViewController`. This recognizer is owned by a subview of the Flutter view, so it
  /// never outlives the `FlutterViewController`, and this shouldn't be nil in practice.
  private weak var platformViewsController: PlatformViewsController?

  /// The number of pointers that have started in the current touch sequence.
  private var currentTouchPointersCount = 0

  /// The `FlutterViewController` to dispatch touches to.
  ///
  /// This recognizer retains it until the end of a touch sequence, when all the touches in
  /// `touchesBegan` have ended or been cancelled.
  private var flutterViewController: (UIViewController & FlutterViewResponder)?

  init(target: Any?, platformViewsController: PlatformViewsController) {
    self.platformViewsController = platformViewsController
    super.init(target: target, action: nil)
    delegate = self
  }

  /// Returns a new recognizer with `target` and the same platform views controller, or nil if the
  /// platform views controller has been deallocated.
  func recreateRecognizer(withTarget target: Any?) -> ForwardingGestureRecognizer? {
    guard let platformViewsController else {
      return nil
    }
    return ForwardingGestureRecognizer(
      target: target, platformViewsController: platformViewsController)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    assert(currentTouchPointersCount >= 0)
    if currentTouchPointersCount == 0 {
      // TODO(hellohuanlin): the following comment is likely incorrect and very misleading.
      // The actual reason is a race condition when platform view is created before
      // flutterViewController is set in platformViewsController in debug mode. We should clean up
      // the code, either fix the race condition, or make flutterViewController a computed property
      // rather than a stored property.
      // See: https://github.com/flutter/flutter/issues/184354.
      //
      // At the start of each gesture sequence, we reset the `flutterViewController`, so that all
      // the touch events in the same sequence are forwarded to the same `flutterViewController`.
      flutterViewController = platformViewsController?.flutterViewController
    }
    flutterViewController?.touchesBegan(touches, with: event)
    currentTouchPointersCount += touches.count
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    flutterViewController?.touchesMoved(touches, with: event)
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    flutterViewController?.touchesEnded(touches, with: event)
    currentTouchPointersCount -= touches.count
    // Touches in one touch sequence are sent to `touchesEnded` separately if different fingers
    // stop touching the screen at different times. Only fail when all the touches in the current
    // touch sequence have ended.
    if currentTouchPointersCount == 0 {
      endTouchSequence()
    }
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    // When a platform view is removed, iOS generates a "stationary" change type instead of a
    // "cancelled" change type. Flutter needs all the cancelled touches to be "cancelled" change
    // types in order to correctly handle the gesture sequence, so always override the change type
    // to "cancelled".
    flutterViewController?.forceTouchesCancelled(touches)
    currentTouchPointersCount -= touches.count
    if currentTouchPointersCount == 0 {
      endTouchSequence()
    }
  }

  private func endTouchSequence() {
    state = .failed
    flutterViewController = nil
    forceResetStateIfNeeded()
  }

  private func forceResetStateIfNeeded() {
    // Apple fixed the bug where the gesture recognizer gets stuck at "failed" state in iOS 26.
    // The workaround is no longer needed on iOS 26+.
    // See: https://github.com/flutter/flutter/issues/179907
    if #available(iOS 26.0, *) {
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, state != .possible else {
        return
      }
      (view as? TouchInterceptingView)?.forceResetForwardingGestureRecognizerState()
    }
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    true
  }
}
