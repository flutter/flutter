// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <XCTest/XCTest.h>
#import "XCUIApplication+Scenarios.h"

static const NSInteger kSecondsToWaitForPlatformView = 30;

@interface PlatformViewGestureRecognizerTests : XCTestCase

@end

@implementation PlatformViewGestureRecognizerTests

- (void)setUp {
  self.continueAfterFailure = NO;
}

- (void)testRejectPolicyUtilTouchesEnded {
  XCUIApplication* app = [XCUIApplication scenariosApplicationWithLaunchArguments:@[
    @"--platform-view-gesture-reject-after-touches-ended"
  ]];
  [app launch];

  NSPredicate* predicateToFindPlatformView =
      [NSPredicate predicateWithBlock:^BOOL(id _Nullable evaluatedObject,
                                            NSDictionary<NSString*, id>* _Nullable bindings) {
        XCUIElement* element = evaluatedObject;
        return [element.identifier hasPrefix:@"platform_view"];
      }];
  XCUIElement* textView =
      [app.otherElements elementMatchingPredicate:predicateToFindPlatformView].textViews.firstMatch;
  if (![textView waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]) {
    NSLog(@"%@", app.debugDescription);
    XCTFail(@"Failed due to not able to find any textView with %@ seconds",
            @(kSecondsToWaitForPlatformView));
  }

  XCTAssertNotNil(textView);
  XCTAssertEqualObjects(textView.label, @"");

  NSPredicate* predicate =
      [NSPredicate predicateWithFormat:@"label == %@", @"-gestureTouchesBegan-gestureTouchesEnded"];
  XCTNSPredicateExpectation* exception =
      [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:textView];

  [textView tap];
  [self waitForExpectations:@[ exception ] timeout:kSecondsToWaitForPlatformView];
  XCTAssertEqualObjects(textView.label, @"-gestureTouchesBegan-gestureTouchesEnded");
}

- (void)testRejectPolicyEager {
  XCUIApplication* app = [XCUIApplication
      scenariosApplicationWithLaunchArguments:@[ @"--platform-view-gesture-reject-eager" ]];
  [app launch];

  NSPredicate* predicateToFindPlatformView =
      [NSPredicate predicateWithBlock:^BOOL(id _Nullable evaluatedObject,
                                            NSDictionary<NSString*, id>* _Nullable bindings) {
        XCUIElement* element = evaluatedObject;
        return [element.identifier hasPrefix:@"platform_view"];
      }];
  XCUIElement* textView =
      [app.otherElements elementMatchingPredicate:predicateToFindPlatformView].textViews.firstMatch;
  if (![textView waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]) {
    NSLog(@"%@", app.debugDescription);
    XCTFail(@"Failed due to not able to find any textView with %@ seconds",
            @(kSecondsToWaitForPlatformView));
  }

  XCTAssertNotNil(textView);
  XCTAssertEqualObjects(textView.label, @"");

  NSPredicate* predicate =
      [NSPredicate predicateWithBlock:^BOOL(id _Nullable evaluatedObject,
                                            NSDictionary<NSString*, id>* _Nullable bindings) {
        XCUIElement* view = (XCUIElement*)evaluatedObject;
        return [view.label containsString:@"-gestureTouchesBegan"];
      }];
  XCTNSPredicateExpectation* exception =
      [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:textView];

  [textView tap];
  [self waitForExpectations:@[ exception ] timeout:kSecondsToWaitForPlatformView];
  XCTAssertTrue([textView.label containsString:@"-gestureTouchesBegan"]);
}

- (void)testAccept {
  XCUIApplication* app = [XCUIApplication
      scenariosApplicationWithLaunchArguments:@[ @"--platform-view-gesture-accept" ]];
  [app launch];

  NSPredicate* predicateToFindPlatformView =
      [NSPredicate predicateWithBlock:^BOOL(id _Nullable evaluatedObject,
                                            NSDictionary<NSString*, id>* _Nullable bindings) {
        XCUIElement* element = evaluatedObject;
        return [element.identifier hasPrefix:@"platform_view"];
      }];
  XCUIElement* textView =
      [app.otherElements elementMatchingPredicate:predicateToFindPlatformView].textViews.firstMatch;
  if (![textView waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]) {
    NSLog(@"%@", app.debugDescription);
    XCTFail(@"Failed due to not able to find any textView with %@ seconds",
            @(kSecondsToWaitForPlatformView));
  }

  XCTAssertNotNil(textView);
  XCTAssertEqualObjects(textView.label, @"");

  NSPredicate* predicate = [NSPredicate
      predicateWithFormat:@"label == %@",
                          @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped"];
  XCTNSPredicateExpectation* exception =
      [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:textView];

  [textView tap];

  [self waitForExpectations:@[ exception ] timeout:kSecondsToWaitForPlatformView];
  XCTAssertEqualObjects(textView.label,
                        @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped");
}

- (void)testGestureWithMaskViewBlockingPlatformView {
  XCUIApplication* app = [XCUIApplication scenariosApplicationWithLaunchArguments:@[
    @"--platform-view-gesture-accept", @"--maskview-blocking"
  ]];
  [app launch];

  NSPredicate* predicateToFindPlatformView =
      [NSPredicate predicateWithBlock:^BOOL(id _Nullable evaluatedObject,
                                            NSDictionary<NSString*, id>* _Nullable bindings) {
        XCUIElement* element = evaluatedObject;
        return [element.identifier hasPrefix:@"platform_view"];
      }];
  XCUIElement* textView =
      [app.otherElements elementMatchingPredicate:predicateToFindPlatformView].textViews.firstMatch;
  if (![textView waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]) {
    NSLog(@"%@", app.debugDescription);
    XCTFail(@"Failed due to not able to find any platformView with %@ seconds",
            @(kSecondsToWaitForPlatformView));
  }

  XCTAssertNotNil(textView);
  XCTAssertEqualObjects(textView.label, @"");

  NSPredicate* predicate = [NSPredicate
      predicateWithFormat:@"label == %@",
                          @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped"];
  XCTNSPredicateExpectation* exception =
      [[XCTNSPredicateExpectation alloc] initWithPredicate:predicate object:textView];

  XCUICoordinate* coordinate =
      [self getNormalizedCoordinate:app
                              point:CGVectorMake(textView.frame.origin.x + 10,
                                                 textView.frame.origin.y + 10)];
  [coordinate tap];

  [self waitForExpectations:@[ exception ] timeout:kSecondsToWaitForPlatformView];
  XCTAssertEqualObjects(textView.label,
                        @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped");
}

- (XCUICoordinate*)getNormalizedCoordinate:(XCUIApplication*)app point:(CGVector)vector {
  XCUICoordinate* appZero = [app coordinateWithNormalizedOffset:CGVectorMake(0, 0)];
  XCUICoordinate* coordinate = [appZero coordinateWithOffset:vector];
  return coordinate;
}

- (void)testGestureWithOverlappingPlatformViews {
  XCUIApplication* app = [XCUIApplication scenariosApplicationWithLaunchArguments:@[
    @"--platform-view-gesture-accept-with-overlapping-platform-views"
  ]];
  [app launch];

  XCUIElement* foreground = app.otherElements[@"platform_view[0]"];
  XCTAssertEqual(foreground.frame.origin.x, 50);
  XCTAssertEqual(foreground.frame.origin.y, 50);
  XCTAssertEqual(foreground.frame.size.width, 50);
  XCTAssertEqual(foreground.frame.size.height, 50);
  XCTAssertTrue([foreground waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);

  XCUIElement* background = app.otherElements[@"platform_view[1]"];
  XCTAssertEqual(background.frame.origin.x, 0);
  XCTAssertEqual(background.frame.origin.y, 0);
  XCTAssertEqual(background.frame.size.width, 150);
  XCTAssertEqual(background.frame.size.height, 150);
  XCTAssertTrue([background waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);

  XCUIElement* textView = foreground.textViews.firstMatch;
  XCTAssertTrue(textView.exists);

  XCTAssertTrue(foreground.isHittable);
  [foreground tap];

  XCTAssertEqualObjects(textView.label,
                        @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped");
}

#pragma mark - Platform view under Flutter UI

// The scenarios below show a full-screen platform view with Flutter UI covering its left half.
static const CGPoint kPointOnFlutterUI = {90, 80};
static const CGPoint kOtherPointOnFlutterUI = {90, 140};

- (CGPoint)pointOnPlatformView:(XCUIApplication*)app {
  return CGPointMake(app.frame.size.width - 90, 80);
}

- (void)tap:(XCUIApplication*)app atPoint:(CGPoint)point {
  [[self getNormalizedCoordinate:app point:CGVectorMake(point.x, point.y)] tap];
}

// The element that the scenario adds when Flutter receives a pointer down at the point.
- (XCUIElement*)pointerDown:(XCUIApplication*)app atPoint:(CGPoint)point {
  NSString* value = [NSString stringWithFormat:@"pointer_down:%.0f,%.0f", point.x, point.y];
  return [app.textFields
      elementMatchingPredicate:[NSPredicate predicateWithFormat:@"value == %@", value]];
}

- (XCUIElement*)platformViewTextView:(XCUIApplication*)app {
  XCUIElement* textView = app.otherElements[@"platform_view[0]"].textViews.firstMatch;
  XCTAssertTrue([textView waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);
  return textView;
}

- (void)testTapOnFlutterUIOverPlatformViewGoesToFlutter {
  XCUIApplication* app = [XCUIApplication
      scenariosApplicationWithLaunchArguments:@[ @"--platform-view-under-flutter-ui" ]];
  [app launch];
  XCUIElement* textView = [self platformViewTextView:app];

  [self tap:app atPoint:kPointOnFlutterUI];

  XCUIElement* pointerDown = [self pointerDown:app atPoint:kPointOnFlutterUI];
  XCTAssertTrue([pointerDown waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);
  XCTAssertEqualObjects(textView.label, @"");
}

- (void)verifyTapOnPlatformViewAfterTapOnFlutterUIWithLaunchArgument:(NSString*)argument {
  XCUIApplication* app = [XCUIApplication scenariosApplicationWithLaunchArguments:@[ argument ]];
  [app launch];
  XCUIElement* textView = [self platformViewTextView:app];

  [self tap:app atPoint:kPointOnFlutterUI];
  XCUIElement* pointerDown = [self pointerDown:app atPoint:kPointOnFlutterUI];
  XCTAssertTrue([pointerDown waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);

  [self tap:app atPoint:[self pointOnPlatformView:app]];

  NSPredicate* tapped = [NSPredicate
      predicateWithFormat:@"label == %@",
                          @"-gestureTouchesBegan-gestureTouchesEnded-platformViewTapped"];
  [self waitForExpectations:@[ [[XCTNSPredicateExpectation alloc] initWithPredicate:tapped
                                                                             object:textView] ]
                    timeout:kSecondsToWaitForPlatformView];
}

- (void)testTapOnPlatformViewAfterTapOnFlutterUI {
  [self verifyTapOnPlatformViewAfterTapOnFlutterUIWithLaunchArgument:
            @"--platform-view-under-flutter-ui"];
}

- (void)testTapOnPlatformViewAfterTapOnFlutterUIWithRejectPolicyUntilTouchesEnded {
  [self verifyTapOnPlatformViewAfterTapOnFlutterUIWithLaunchArgument:
            @"--platform-view-under-flutter-ui-reject-after-touches-ended"];
}

// See: https://github.com/flutter/flutter/issues/196236.
- (void)testTapOnFlutterUIOverPlatformViewDismissesShareSheet {
  XCUIApplication* app = [XCUIApplication
      scenariosApplicationWithLaunchArguments:@[ @"--platform-view-under-flutter-ui-share-sheet" ]];
  [app launch];
  XCTAssertTrue([app.staticTexts[@"share_sheet_presented"]
      waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);

  [self tap:app atPoint:kPointOnFlutterUI];

  XCTAssertTrue([app.staticTexts[@"share_sheet_dismissed"]
      waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);

  // Flutter receives the next tap, but not the one that dismissed the share sheet.
  [self tap:app atPoint:kOtherPointOnFlutterUI];
  XCUIElement* pointerDown = [self pointerDown:app atPoint:kOtherPointOnFlutterUI];
  XCTAssertTrue([pointerDown waitForExistenceWithTimeout:kSecondsToWaitForPlatformView]);
  XCTAssertFalse([self pointerDown:app atPoint:kPointOnFlutterUI].exists);
}
@end
