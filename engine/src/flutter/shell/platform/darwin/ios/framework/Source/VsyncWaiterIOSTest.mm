// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <OCMock/OCMock.h>
#import <XCTest/XCTest.h>

#include <memory>

#include "flutter/common/task_runners.h"
#include "flutter/fml/message_loop.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/vsync_waiter_ios.h"

FLUTTER_ASSERT_ARC

namespace {

flutter::TaskRunners CreateTestTaskRunners() {
  fml::MessageLoop::EnsureInitializedForCurrentThread();
  fml::RefPtr<fml::TaskRunner> task_runner = fml::MessageLoop::GetCurrent().GetTaskRunner();
  return flutter::TaskRunners("VsyncWaiterIOSTest", task_runner, task_runner, task_runner,
                              task_runner);
}

}  // namespace

@interface VsyncWaiterIOSTest : XCTestCase
@end

@implementation VsyncWaiterIOSTest

- (void)testSnapDurationWithValidDuration {
  // 60Hz: 1/60 = 0.016666...
  CFTimeInterval duration = 0.016667;
  CFTimeInterval snapped = flutter::VsyncWaiterIOS::SnapDuration(duration, 60.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 60.0, 0.0001);

  // 120Hz: 1/120 = 0.008333...
  duration = 0.008334;
  snapped = flutter::VsyncWaiterIOS::SnapDuration(duration, 120.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 120.0, 0.0001);
}

- (void)testSnapDurationWithInvalidDuration {
  // Zero duration should fallback to max_refresh_rate.
  CFTimeInterval snapped = flutter::VsyncWaiterIOS::SnapDuration(0.0, 120.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 120.0, 0.0001);

  // Negative duration should fallback to max_refresh_rate.
  snapped = flutter::VsyncWaiterIOS::SnapDuration(-0.1, 80.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 80.0, 0.0001);
}

- (void)testSnapDurationWithZeroMaxRefreshRateFallback {
  // If duration is invalid AND max_refresh_rate is 0, fallback to 60Hz.
  CFTimeInterval snapped = flutter::VsyncWaiterIOS::SnapDuration(0.0, 0.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 60.0, 0.0001);

  snapped = flutter::VsyncWaiterIOS::SnapDuration(-1.0, -10.0);
  XCTAssertEqualWithAccuracy(snapped, 1.0 / 60.0, 0.0001);
}

- (void)testConstructorUsesInjectedDisplayLinkManagerRefreshRate {
  id mockDisplayLinkManager = OCMPartialMock([FlutterDisplayLinkManager shared]);
  [self addTeardownBlock:^{
    [mockDisplayLinkManager stopMocking];
  }];
  double maxFrameRate = 120;
  (void)[[[mockDisplayLinkManager stub] andReturnValue:@(maxFrameRate)] displayRefreshRate];

  flutter::TaskRunners taskRunners = CreateTestTaskRunners();
  auto waiter = std::make_unique<flutter::VsyncWaiterIOS>(taskRunners, mockDisplayLinkManager);

  XCTAssertEqual(waiter->GetMaxRefreshRateForTesting(), maxFrameRate);
}

- (void)testAwaitVSyncPicksUpRefreshRateChangesFromInjectedDisplayLinkManager {
  id mockDisplayLinkManager = OCMPartialMock([FlutterDisplayLinkManager shared]);
  [self addTeardownBlock:^{
    [mockDisplayLinkManager stopMocking];
  }];
  // A single stub whose return value is re-read on every invocation via the __block variable.
  // OCMock stubs aren't replaced by re-stubbing the same selector — the first-registered stub
  // keeps answering — so a fixed andReturnValue: can't model a value that changes over time.
  double initialFrameRate = 60;
  __block double refreshRate = initialFrameRate;
  OCMStub([mockDisplayLinkManager displayRefreshRate]).andDo(^(NSInvocation* invocation) {
    [invocation setReturnValue:&refreshRate];
  });

  flutter::TaskRunners taskRunners = CreateTestTaskRunners();
  auto waiter = std::make_unique<flutter::VsyncWaiterIOS>(taskRunners, mockDisplayLinkManager);
  XCTAssertEqual(waiter->GetMaxRefreshRateForTesting(), initialFrameRate);

  double updatedFrameRate = 120;
  refreshRate = updatedFrameRate;
  waiter->AwaitVSync();

  XCTAssertEqual(waiter->GetMaxRefreshRateForTesting(), updatedFrameRate);
}

- (void)testAwaitVSyncFromPausedDisplayLinkUsesSyntheticTargetTime {
  id mockDisplayLinkManager = OCMPartialMock([FlutterDisplayLinkManager shared]);
  [self addTeardownBlock:^{
    [mockDisplayLinkManager stopMocking];
  }];
  double maxFrameRate = 120;
  (void)[[[mockDisplayLinkManager stub] andReturnValue:@(maxFrameRate)] displayRefreshRate];

  flutter::TaskRunners taskRunners = CreateTestTaskRunners();
  auto waiter = std::make_unique<flutter::VsyncWaiterIOS>(taskRunners, mockDisplayLinkManager);

  bool fired = false;
  fml::TimeDelta frameInterval;
  waiter->SetDispatchingEvent(true);
  waiter->AsyncWaitForVsync([&](std::unique_ptr<flutter::FrameTimingsRecorder> recorder) {
    fired = true;
    frameInterval = recorder->GetVsyncTargetTime() - recorder->GetVsyncStartTime();
  });
  waiter->SetDispatchingEvent(false);
  fml::MessageLoop::GetCurrent().RunExpiredTasksNow();

  XCTAssertTrue(fired);
  XCTAssertGreaterThan(frameInterval.ToNanoseconds(), 0);
  XCTAssertEqualWithAccuracy(frameInterval.ToSecondsF(), 1.0 / maxFrameRate, 0.0001);
}

- (void)testAwaitVSyncFromPausedDisplayLinkWhenNotDispatchingEvent {
  id mockDisplayLinkManager = OCMPartialMock([FlutterDisplayLinkManager shared]);
  [self addTeardownBlock:^{
    [mockDisplayLinkManager stopMocking];
  }];
  double maxFrameRate = 120;
  (void)[[[mockDisplayLinkManager stub] andReturnValue:@(maxFrameRate)] displayRefreshRate];

  flutter::TaskRunners taskRunners = CreateTestTaskRunners();
  auto waiter = std::make_unique<flutter::VsyncWaiterIOS>(taskRunners, mockDisplayLinkManager);

  bool fired = false;
  XCTestExpectation* expectation = [self expectationWithDescription:@"display link callback"];
  waiter->AsyncWaitForVsync([&](std::unique_ptr<flutter::FrameTimingsRecorder> recorder) {
    fired = true;
    [expectation fulfill];
  });
  fml::MessageLoop::GetCurrent().RunExpiredTasksNow();

  XCTAssertFalse(fired);
  [self waitForExpectationsWithTimeout:5.0 handler:nil];
  XCTAssertTrue(fired);
}

- (void)testDisplayLinkIsScheduledWhenCreated {
  // The display link must be added to the run loop in the same call that creates it. Otherwise iOS
  // can retarget the app's display links to another display in between (e.g. when a foldable
  // iPhone launches unfolded) and skip the not-yet-scheduled link, leaving it bound to a display
  // that no longer refreshes. See https://github.com/flutter/flutter/issues/195401.
  id mockDisplayLink = OCMClassMock([CADisplayLink class]);
  [self addTeardownBlock:^{
    [mockDisplayLink stopMocking];
  }];
  OCMStub(ClassMethod([mockDisplayLink displayLinkWithTarget:[OCMArg any]
                                                    selector:sel_registerName("onDisplayLink:")]))
      .andReturn(mockDisplayLink);

  flutter::TaskRunners taskRunners = CreateTestTaskRunners();
  auto waiter =
      std::make_unique<flutter::VsyncWaiterIOS>(taskRunners, [FlutterDisplayLinkManager shared]);

  // No pending tasks have run yet, so the link must have been scheduled during construction.
  OCMVerify([mockDisplayLink addToRunLoop:[OCMArg any] forMode:NSRunLoopCommonModes]);
}

@end
