// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Foundation/Foundation.h>
#import <OCMock/OCMock.h>
#import <XCTest/XCTest.h>

#import <objc/runtime.h>

#import "flutter/common/settings.h"
#include "flutter/fml/synchronization/sync_switch.h"
#include "flutter/lib/ui/window/platform_message.h"
#include "flutter/lib/ui/window/platform_message_response.h"
#import "flutter/shell/platform/darwin/common/InternalFlutterSwiftCommon/InternalFlutterSwiftCommon.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/common/framework/Source/FlutterBinaryMessengerRelay.h"
#import "flutter/shell/platform/darwin/common/test_utils_swift/test_utils_swift.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine+TaskRunners.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine+Test.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterEngine_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSceneLifeCycle_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterSharedApplication.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterShell_Internal.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterTextInputPlugin.h"
#import "flutter/shell/platform/darwin/ios/platform_view_ios.h"
FLUTTER_ASSERT_ARC

namespace {
// A `PlatformMessageResponse` that records completion.
//
// This allows tests to inject an inbound platform message the way the engine's platform view would
// and observe that it was answered.
class TestPlatformMessageResponse : public flutter::PlatformMessageResponse {
 public:
  static fml::RefPtr<TestPlatformMessageResponse> Create() {
    return fml::AdoptRef(new TestPlatformMessageResponse());
  }
  void Complete(std::unique_ptr<fml::Mapping> data) override { is_complete_ = true; }
  void CompleteEmpty() override { is_complete_ = true; }

 private:
  TestPlatformMessageResponse() = default;
};

// Returns a mock view controller whose view is in a window on a screen with the given native size
// and scale.
id CreateMockViewControllerOnScreen(CGSize screenNativeSize, CGFloat screenScale) {
  UIScreen* screen = OCMClassMock([UIScreen class]);
  OCMStub([screen nativeBounds]).andDo(^(NSInvocation* invocation) {
    CGRect nativeBounds = CGRectMake(0, 0, screenNativeSize.width, screenNativeSize.height);
    [invocation setReturnValue:&nativeBounds];
  });
  OCMStub([screen scale]).andDo(^(NSInvocation* invocation) {
    CGFloat scale = screenScale;
    [invocation setReturnValue:&scale];
  });
  UIWindowScene* windowScene = OCMClassMock([UIWindowScene class]);
  OCMStub([windowScene screen]).andReturn(screen);
  UIWindow* window = OCMClassMock([UIWindow class]);
  OCMStub([window windowScene]).andReturn(windowScene);
  UIView* view = OCMClassMock([UIView class]);
  OCMStub([view window]).andReturn(window);
  FlutterViewController* viewController = OCMClassMock([FlutterViewController class]);
  OCMStub([viewController viewIfLoaded]).andReturn(view);
  return viewController;
}
}  // namespace

/// A `FlutterTexture` that vends no frames. Used to obtain a registered texture id.
@interface TestFlutterTexture : NSObject <FlutterTexture>
@end

@implementation TestFlutterTexture
- (CVPixelBufferRef _Nullable)copyPixelBuffer {
  return nullptr;
}
@end

@protocol TestFlutterPluginWithSceneEvents <NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate>
@end

/// A minimal FlutterPlugin that does not implement any lifecycle methods.
/// Used to verify that plugins not using lifecycle events do not trigger a warning.
@interface TestMinimalFlutterPlugin : NSObject <FlutterPlugin>
@end

@implementation TestMinimalFlutterPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar {
}
@end

@interface FlutterEngineSpy : FlutterEngine
@property(nonatomic) BOOL ensureSemanticsEnabledCalled;
@end

@implementation FlutterEngineSpy

- (void)ensureSemanticsEnabled {
  _ensureSemanticsEnabledCalled = YES;
}

@end

@interface FlutterEngine () <FlutterTextInputDelegate>

@end

/// FlutterBinaryMessengerRelay used for testing that setting FlutterEngine.binaryMessenger to
/// the current instance doesn't trigger a use-after-free bug.
///
/// See: testSetBinaryMessengerToSameBinaryMessenger
@interface FakeBinaryMessengerRelay : FlutterBinaryMessengerRelay
@property(nonatomic, assign) BOOL failOnDealloc;
@end

@implementation FakeBinaryMessengerRelay
- (void)dealloc {
  if (_failOnDealloc) {
    XCTFail("FakeBinaryMessageRelay should not be deallocated");
  }
}
@end

@interface FlutterEngineTest : XCTestCase
@end

@implementation FlutterEngineTest

- (void)setUp {
}

- (void)tearDown {
}

- (void)testCreate {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  XCTAssertNotNil(engine);
}

- (void)testShellGetters {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  XCTAssertNotNil(engine);

  // Ensure getters don't deref _shell when it's null, and instead return nullptr.
  XCTAssertNil(engine.platformTaskRunner);
  XCTAssertNil(engine.uiTaskRunner);
  XCTAssertNil(engine.rasterTaskRunner);
}

- (void)testTaskRunnerPropertyStability {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  // Since the taskRunners are wrappers, ensure that we generate them once and they keep the same
  // identity over time. This makes identity checks on the runners safe/possible.
  XCTAssertNotNil(engine.platformTaskRunner);
  XCTAssertEqual(engine.platformTaskRunner, engine.platformTaskRunner);
  XCTAssertNotNil(engine.uiTaskRunner);
  XCTAssertEqual(engine.uiTaskRunner, engine.uiTaskRunner);
  XCTAssertNotNil(engine.rasterTaskRunner);
  XCTAssertEqual(engine.rasterTaskRunner, engine.rasterTaskRunner);
}

- (void)testRunOnRunningEngineIsRefused {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);
  FlutterFMLTaskRunner* platformTaskRunner = engine.platformTaskRunner;

  // Verify a second call reports that it did not restart the engine.
  XCTAssertFalse([engine run]);
  XCTAssertEqual(engine.platformTaskRunner, platformTaskRunner);
}

- (void)testRunWithDifferentEntrypointOnRunningEngineIsRefused {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);

  // Verify a second call reports that it did not restart the engine with a new entrypoint.
  XCTAssertFalse([engine runWithEntrypoint:@"someOtherEntrypoint"]);
}

- (void)testRunAfterDestroyContextIsRefused {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);
  [engine destroyContext];

  // A destroyed engine releases the shell, so the `_shell != nullptr` guard against double
  // invocation no longer catches a second run. Verify the destroyed state is refused on its own.
  XCTAssertFalse([engine run]);
  XCTAssertNil(engine.platformTaskRunner);
  XCTAssertNil(engine.uiTaskRunner);
  XCTAssertNil(engine.rasterTaskRunner);
}

- (void)testDestroyContextIsIdempotent {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertEqual(engine.backend.threadHost, nullptr);
  XCTAssertTrue([engine run]);
  XCTAssertNotEqual(engine.backend.threadHost, nullptr);

  // Both `appOrSceneWillTerminate` and view controller deallocation can destroy the same engine.
  // Verify a second call is a no-op and not a double teardown.
  [engine destroyContext];
  XCTAssertEqual(engine.backend.threadHost, nullptr);
  [engine destroyContext];
  XCTAssertEqual(engine.backend.threadHost, nullptr);
  XCTAssertNil(engine.platformTaskRunner);
}

- (void)testTextureCallbacksAfterDestroyContextAreIgnored {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);
  NSObject<FlutterTextureRegistry>* textures = [[engine registrarForPlugin:@"test"] textures];
  int64_t textureId = [textures registerTexture:[[TestFlutterTexture alloc] init]];
  [engine destroyContext];

  // Texture producers outlive the shell. Verify a frame callback arriving after teardown or during
  // app termination don't crash.
  [textures textureFrameAvailable:textureId];
  [textures unregisterTexture:textureId];
}

- (void)testSetMessageHandlerAfterDestroyContextIsIgnored {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);
  NSObject<FlutterBinaryMessenger>* messenger = engine.binaryMessenger;
  [engine destroyContext];

  // Message handlers queued before teardown can run after it and register channels, for example
  // through -[FlutterEventChannel setStreamHandler:].
  // Verify this doesn't throw and returns the error connection.
  FlutterBinaryMessageHandler handler = ^(NSData* _Nullable message, FlutterBinaryReply reply) {
  };
  FlutterBinaryMessengerConnection connection = 0;
  XCTAssertNoThrow(connection = [messenger setMessageHandlerOnChannel:@"foo"
                                                 binaryMessageHandler:handler]);
  XCTAssertEqual(connection, [FlutterConnectionCollection makeErrorConnectionWithErrorCode:-1L]);
}

- (void)testSendMessageAfterDestroyContextIsIgnored {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:nil];
  XCTAssertTrue([engine run]);
  NSObject<FlutterBinaryMessenger>* messenger = engine.binaryMessenger;
  [engine destroyContext];

  // Native event sinks can send messages after teardown.
  // Verify this doesn't throw, with and without a reply.
  NSData* message = [@"bar" dataUsingEncoding:NSUTF8StringEncoding];
  XCTAssertNoThrow([messenger sendOnChannel:@"foo" message:message]);
  XCTAssertNoThrow([messenger sendOnChannel:@"foo"
                                    message:message
                                binaryReply:^(NSData* _Nullable reply){
                                }]);
}

- (void)testInfoPlist {
  // Check the embedded Flutter.framework Info.plist, not the linked dylib.
  NSURL* flutterFrameworkURL =
      [NSBundle.mainBundle.privateFrameworksURL URLByAppendingPathComponent:@"Flutter.framework"];
  NSBundle* flutterBundle = [NSBundle bundleWithURL:flutterFrameworkURL];
  XCTAssertEqualObjects(flutterBundle.bundleIdentifier, @"io.flutter.flutter");

  NSDictionary<NSString*, id>* infoDictionary = flutterBundle.infoDictionary;

  // OS version can have one, two, or three digits: "8", "8.0", "8.0.0"
  NSError* regexError = NULL;
  NSRegularExpression* osVersionRegex =
      [NSRegularExpression regularExpressionWithPattern:@"((0|[1-9]\\d*)\\.)*(0|[1-9]\\d*)"
                                                options:NSRegularExpressionCaseInsensitive
                                                  error:&regexError];
  XCTAssertNil(regexError);

  // Smoke test the test regex.
  NSString* testString = @"9";
  NSUInteger versionMatches =
      [osVersionRegex numberOfMatchesInString:testString
                                      options:NSMatchingAnchored
                                        range:NSMakeRange(0, testString.length)];
  XCTAssertEqual(versionMatches, 1UL);
  testString = @"9.1";
  versionMatches = [osVersionRegex numberOfMatchesInString:testString
                                                   options:NSMatchingAnchored
                                                     range:NSMakeRange(0, testString.length)];
  XCTAssertEqual(versionMatches, 1UL);
  testString = @"9.0.1";
  versionMatches = [osVersionRegex numberOfMatchesInString:testString
                                                   options:NSMatchingAnchored
                                                     range:NSMakeRange(0, testString.length)];
  XCTAssertEqual(versionMatches, 1UL);
  testString = @".0.1";
  versionMatches = [osVersionRegex numberOfMatchesInString:testString
                                                   options:NSMatchingAnchored
                                                     range:NSMakeRange(0, testString.length)];
  XCTAssertEqual(versionMatches, 0UL);

  // Test Info.plist values.
  NSString* minimumOSVersion = infoDictionary[@"MinimumOSVersion"];
  versionMatches = [osVersionRegex numberOfMatchesInString:minimumOSVersion
                                                   options:NSMatchingAnchored
                                                     range:NSMakeRange(0, minimumOSVersion.length)];
  XCTAssertEqual(versionMatches, 1UL);

  // SHA length is 40.
  XCTAssertEqual(((NSString*)infoDictionary[@"FlutterEngine"]).length, 40UL);

  // {clang_version} placeholder is 15 characters. The clang string version
  // is longer than that, so check if the placeholder has been replaced, without
  // actually checking a literal string, which could be different on various machines.
  XCTAssertTrue(((NSString*)infoDictionary[@"ClangVersion"]).length > 15UL);
}

// Checks releasing a running engine without calling -destroyContext doesn't
// fail.
//
// Shell::~Shell waits for tasks it posts to the raster and IO threads, which
// _backend owns, so this deadlocks unless FlutterEngine destroys _shell before
// _backend. FlutterShell must also stop the profiler before it joins the
// profiler thread.
- (void)testDeallocated {
  // Watchdog to prevent hangs and fail immediately if FlutterEngine->_shell was
  // destroyed before the ThreadHost in FlutterShell.
  dispatch_block_t watchdog = dispatch_block_create(static_cast<dispatch_block_flags_t>(0), ^{
    FML_LOG(FATAL) << "Releasing a running FlutterEngine deadlocked. Check that FlutterEngine "
                      "destroys _shell before _backend.";
  });
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(30 * NSEC_PER_SEC)),
                 dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), watchdog);

  __weak FlutterEngine* weakEngine = nil;
  __weak FlutterShell* weakBackend = nil;
  @autoreleasepool {
    FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
    // Check that there is a running shell and a thread host to tear down.
    XCTAssertTrue([engine run]);
    XCTAssertNotEqual(engine.backend.threadHost, nullptr);
    weakEngine = engine;
    weakBackend = engine.backend;
  }
  dispatch_block_cancel(watchdog);

  XCTAssertNil(weakEngine);
  XCTAssertNil(weakBackend);
}

- (void)testSendMessageBeforeRun {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  XCTAssertNotNil(engine);
  XCTAssertThrows([engine.binaryMessenger
      sendOnChannel:@"foo"
            message:[@"bar" dataUsingEncoding:NSUTF8StringEncoding]
        binaryReply:nil]);
}

- (void)testSetMessageHandlerBeforeRun {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  XCTAssertNotNil(engine);
  XCTAssertThrows([engine.binaryMessenger
      setMessageHandlerOnChannel:@"foo"
            binaryMessageHandler:^(NSData* _Nullable message, FlutterBinaryReply _Nonnull reply){

            }]);
}

- (void)testNilSetMessageHandlerBeforeRun {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  XCTAssertNotNil(engine);
  XCTAssertNoThrow([engine.binaryMessenger setMessageHandlerOnChannel:@"foo"
                                                 binaryMessageHandler:nil]);
}

- (void)testNotifyPluginOfDealloc {
  id plugin = OCMProtocolMock(@protocol(FlutterPlugin));
  OCMStub([plugin detachFromEngineForRegistrar:[OCMArg any]]);
  @autoreleasepool {
    FlutterDartProject* project = [[FlutterDartProject alloc] init];
    FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
    NSObject<FlutterPluginRegistrar>* registrar = [engine registrarForPlugin:@"plugin"];
    [registrar publish:plugin];
  }
  OCMVerify([plugin detachFromEngineForRegistrar:[OCMArg any]]);
}

- (void)testGetViewControllerFromRegistrar {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  id mockEngine = OCMPartialMock(engine);
  NSObject<FlutterPluginRegistrar>* registrar = [mockEngine registrarForPlugin:@"plugin"];

  // Verify accessing the viewController getter calls FlutterEngine.viewController.
  (void)[registrar viewController];
  OCMVerify(times(1), [mockEngine viewController]);
}

- (void)testSetBinaryMessengerToSameBinaryMessenger {
  FakeBinaryMessengerRelay* fakeBinaryMessenger = [[FakeBinaryMessengerRelay alloc] init];

  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine setBinaryMessenger:fakeBinaryMessenger];

  // Verify that the setter doesn't free the old messenger before setting the new messenger.
  fakeBinaryMessenger.failOnDealloc = YES;
  [engine setBinaryMessenger:fakeBinaryMessenger];

  // Don't fail when ARC releases the binary messenger.
  fakeBinaryMessenger.failOnDealloc = NO;
}

- (void)testRunningInitialRouteSendsNavigationMessage {
  id mockBinaryMessenger = OCMClassMock([FlutterBinaryMessengerRelay class]);

  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine setBinaryMessenger:mockBinaryMessenger];

  // Run with an initial route.
  [engine runWithEntrypoint:FlutterDefaultDartEntrypoint initialRoute:@"test"];

  // Now check that an encoded method call has been made on the binary messenger to set the
  // initial route to "test".
  FlutterMethodCall* setInitialRouteMethodCall =
      [FlutterMethodCall methodCallWithMethodName:@"setInitialRoute" arguments:@"test"];
  NSData* encodedSetInitialRouteMethod =
      [[FlutterJSONMethodCodec sharedInstance] encodeMethodCall:setInitialRouteMethodCall];
  OCMVerify([mockBinaryMessenger sendOnChannel:@"flutter/navigation"
                                       message:encodedSetInitialRouteMethod]);
}

- (void)testInitialRouteSettingsSendsNavigationMessage {
  id mockBinaryMessenger = OCMClassMock([FlutterBinaryMessengerRelay class]);

  auto settings = FLTDefaultSettingsForBundle();
  settings.route = "test";
  FlutterDartProject* project = [[FlutterDartProject alloc] initWithSettings:settings];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine setBinaryMessenger:mockBinaryMessenger];
  [engine run];

  // Now check that an encoded method call has been made on the binary messenger to set the
  // initial route to "test".
  FlutterMethodCall* setInitialRouteMethodCall =
      [FlutterMethodCall methodCallWithMethodName:@"setInitialRoute" arguments:@"test"];
  NSData* encodedSetInitialRouteMethod =
      [[FlutterJSONMethodCodec sharedInstance] encodeMethodCall:setInitialRouteMethodCall];
  OCMVerify([mockBinaryMessenger sendOnChannel:@"flutter/navigation"
                                       message:encodedSetInitialRouteMethod]);
}

- (void)testWaitForFirstFrameTimeout {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  XCTestExpectation* timeoutFirstFrame = [self expectationWithDescription:@"timeoutFirstFrame"];
  [engine waitForFirstFrame:0.1
                   callback:^(BOOL didTimeout) {
                     if (timeoutFirstFrame) {
                       [timeoutFirstFrame fulfill];
                     }
                   }];
  [self waitForExpectations:@[ timeoutFirstFrame ]];
}

- (void)testSpawn {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  FlutterEngine* spawn = [engine spawnWithEntrypoint:nil
                                          libraryURI:nil
                                        initialRoute:nil
                                      entrypointArgs:nil];
  XCTAssertNotNil(spawn);
}

- (void)testEngineId {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  int64_t id1 = engine.engineIdentifier;
  XCTAssertTrue(id1 != 0);
  NSObject<FlutterPluginRegistrar>* registrar1 = [engine registrarForPlugin:@"foo"];
  XCTAssertEqual(registrar1.engineIdentifier, id1);
  FlutterEngine* spawn = [engine spawnWithEntrypoint:nil
                                          libraryURI:nil
                                        initialRoute:nil
                                      entrypointArgs:nil];
  int64_t id2 = spawn.engineIdentifier;
  NSObject<FlutterPluginRegistrar>* registrar2 = [spawn registrarForPlugin:@"foo"];
  XCTAssertEqual(registrar2.engineIdentifier, id2);
  XCTAssertEqual([FlutterEngine engineForIdentifier:id1], engine);
  XCTAssertEqual([FlutterEngine engineForIdentifier:id2], spawn);
}

- (void)testSetHandlerAfterRun {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  XCTestExpectation* gotMessage = [self expectationWithDescription:@"gotMessage"];
  dispatch_async(dispatch_get_main_queue(), ^{
    NSObject<FlutterPluginRegistrar>* registrar = [engine registrarForPlugin:@"foo"];
    fml::AutoResetWaitableEvent latch;
    [engine run];
    flutter::Shell& shell = engine.shell;
    fml::TaskRunner::RunNowOrPostTask(
        engine.shell.GetTaskRunners().GetUITaskRunner(), [&latch, &shell] {
          flutter::Engine::Delegate& delegate = shell;
          auto message = std::make_unique<flutter::PlatformMessage>("foo", nullptr);
          delegate.OnEngineHandlePlatformMessage(std::move(message));
          latch.Signal();
        });
    latch.Wait();
    [registrar.messenger setMessageHandlerOnChannel:@"foo"
                               binaryMessageHandler:^(NSData* message, FlutterBinaryReply reply) {
                                 [gotMessage fulfill];
                               }];
  });
  [self waitForExpectations:@[ gotMessage ]];
}

- (void)testThreadPrioritySetCorrectly {
  XCTestExpectation* prioritiesSet = [self expectationWithDescription:@"prioritiesSet"];
  prioritiesSet.expectedFulfillmentCount = 2;

  IMP mockSetThreadPriority =
      imp_implementationWithBlock(^(NSThread* thread, double threadPriority) {
        if ([thread.name hasSuffix:@".raster"]) {
          XCTAssertEqual(threadPriority, 1.0);
          [prioritiesSet fulfill];
        } else if ([thread.name hasSuffix:@".io"]) {
          XCTAssertEqual(threadPriority, 0.5);
          [prioritiesSet fulfill];
        }
      });
  Method method = class_getInstanceMethod([NSThread class], @selector(setThreadPriority:));
  IMP originalSetThreadPriority = method_getImplementation(method);
  method_setImplementation(method, mockSetThreadPriority);

  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine run];
  [self waitForExpectations:@[ prioritiesSet ]];

  method_setImplementation(method, originalSetThreadPriority);
}

- (void)testCanEnableDisableEmbedderAPIThroughInfoPlist {
  {
    // Not enable embedder API by default
    auto settings = FLTDefaultSettingsForBundle();
    FlutterDartProject* project = [[FlutterDartProject alloc] initWithSettings:settings];
    FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
    XCTAssertFalse(engine.enableEmbedderAPI);
  }
  {
    // Enable embedder api
    id mockMainBundle = OCMPartialMock([NSBundle mainBundle]);
    OCMStub([mockMainBundle objectForInfoDictionaryKey:@"FLTEnableIOSEmbedderAPI"])
        .andReturn(@"YES");
    auto settings = FLTDefaultSettingsForBundle();
    FlutterDartProject* project = [[FlutterDartProject alloc] initWithSettings:settings];
    FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
    XCTAssertTrue(engine.enableEmbedderAPI);
    [mockMainBundle stopMocking];
  }
}

- (void)testFlutterTextInputViewDidResignFirstResponderWillCallTextInputClientConnectionClosed {
  id mockBinaryMessenger = OCMClassMock([FlutterBinaryMessengerRelay class]);
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine setBinaryMessenger:mockBinaryMessenger];
  [engine runWithEntrypoint:FlutterDefaultDartEntrypoint initialRoute:@"test"];
  [engine flutterTextInputView:nil didResignFirstResponderWithTextInputClient:1];
  FlutterMethodCall* methodCall =
      [FlutterMethodCall methodCallWithMethodName:@"TextInputClient.onConnectionClosed"
                                        arguments:@[ @(1) ]];
  NSData* encodedMethodCall = [[FlutterJSONMethodCodec sharedInstance] encodeMethodCall:methodCall];
  OCMVerify([mockBinaryMessenger sendOnChannel:@"flutter/textinput" message:encodedMethodCall]);
}

- (void)testFlutterTextInputViewDidRestoreFirstResponderWillCallTextInputClientOnFocusReceived {
  id mockBinaryMessenger = OCMClassMock([FlutterBinaryMessengerRelay class]);
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  [engine setBinaryMessenger:mockBinaryMessenger];
  [engine runWithEntrypoint:FlutterDefaultDartEntrypoint initialRoute:@"test"];
  FlutterMethodCall* methodCall =
      [FlutterMethodCall methodCallWithMethodName:@"TextInputClient.onFocusReceived"
                                        arguments:@[ @(123) ]];
  NSData* encodedMethodCall = [[FlutterJSONMethodCodec sharedInstance] encodeMethodCall:methodCall];
  NSData* encodedReply = [[FlutterJSONMethodCodec sharedInstance] encodeSuccessEnvelope:@NO];
  id mockBinaryReply = [OCMArg invokeBlockWithArgs:encodedReply, nil];
  OCMStub([mockBinaryMessenger sendOnChannel:@"flutter/textinput"
                                     message:encodedMethodCall
                                 binaryReply:mockBinaryReply]);

  __block id focusReceivedResult;
  [engine flutterTextInputView:nil
      didRestoreFirstResponderWithTextInputClient:123
                                           result:^(id result) {
                                             focusReceivedResult = result;
                                           }];
  XCTAssertEqualObjects(focusReceivedResult, @NO);
}

- (void)testFlutterEngineUpdatesDisplays {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);

  [engine run];
  OCMVerify(times(1), [mockEngine updateDisplays]);
  engine.viewController = nil;
  OCMVerify(times(2), [mockEngine updateDisplays]);
}

- (void)testUpdateDisplaysFallsBackToMainScreenBeforeViewIsInWindow {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);

  // The framework can read the display as soon as the isolate launches, before any view controller
  // is attached, so `run` must send a display even though there is no screen to ask yet.
  [engine run];

  CGSize mainScreenNativeSize = UIScreen.mainScreen.nativeBounds.size;
  CGFloat mainScreenScale = UIScreen.mainScreen.scale;
  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:mainScreenNativeSize
                                                            scale:mainScreenScale]);
}

- (void)testUpdateDisplaysUsesScreenOfViewWindow {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);
  __block id viewController = nil;
  OCMStub([mockEngine viewController]).andDo(^(NSInvocation* invocation) {
    __unsafe_unretained id value = viewController;
    [invocation setReturnValue:&value];
  });
  [engine run];

  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];

  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(1001, 2002) scale:3]);
}

- (void)testUpdateDisplaysDoesNotResendUnchangedDisplay {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);
  __block id viewController = nil;
  OCMStub([mockEngine viewController]).andDo(^(NSInvocation* invocation) {
    __unsafe_unretained id value = viewController;
    [invocation setReturnValue:&value];
  });
  [engine run];

  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];
  [engine updateDisplays];
  // A different view controller on a screen with the same size and scale.
  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];

  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(1001, 2002) scale:3]);
}

- (void)testUpdateDisplaysResendsWhenScreenChanges {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);
  __block id viewController = nil;
  OCMStub([mockEngine viewController]).andDo(^(NSInvocation* invocation) {
    __unsafe_unretained id value = viewController;
    [invocation setReturnValue:&value];
  });
  [engine run];

  // E.g. moving between the outer and inner displays of a device with multiple built-in displays.
  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];
  viewController = CreateMockViewControllerOnScreen(CGSizeMake(3003, 4004), 3);
  [engine updateDisplays];
  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];
  // Same size, different scale.
  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 2);
  [engine updateDisplays];

  OCMVerify(times(2), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(1001, 2002) scale:3]);
  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(3003, 4004) scale:3]);
  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(1001, 2002) scale:2]);
}

- (void)testUpdateDisplaysKeepsLastDisplayWhenViewIsNotInWindow {
  FlutterEngine* engine = [[FlutterEngine alloc] init];
  id mockEngine = OCMPartialMock(engine);
  __block id viewController = nil;
  OCMStub([mockEngine viewController]).andDo(^(NSInvocation* invocation) {
    __unsafe_unretained id value = viewController;
    [invocation setReturnValue:&value];
  });
  [engine run];

  viewController = CreateMockViewControllerOnScreen(CGSizeMake(1001, 2002), 3);
  [engine updateDisplays];
  // A view controller whose view is not loaded (e.g. a newly attached view controller).
  viewController = OCMClassMock([FlutterViewController class]);
  [engine updateDisplays];
  // No view controller.
  viewController = nil;
  [engine updateDisplays];

  // Only the initial display (from `run`) used the `UIScreen.mainScreen` fallback.
  CGSize mainScreenNativeSize = UIScreen.mainScreen.nativeBounds.size;
  CGFloat mainScreenScale = UIScreen.mainScreen.scale;
  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:mainScreenNativeSize
                                                            scale:mainScreenScale]);
  OCMVerify(times(1), [mockEngine sendDisplayWithScreenNativeSize:CGSizeMake(1001, 2002) scale:3]);
}

- (void)testLifeCycleNotificationDidEnterBackgroundForApplication {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockEngine = OCMPartialMock(engine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify(times(1), [mockEngine applicationDidEnterBackground:[OCMArg any]]);
  XCTAssertTrue(engine.isGpuDisabled);
  BOOL gpuDisabled = NO;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);
}

- (void)testLifeCycleNotificationDidEnterBackgroundForScene {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationDidEnterBackgroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockEngine = OCMPartialMock(engine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify(times(1), [mockEngine sceneDidEnterBackground:[OCMArg any]]);
  XCTAssertTrue(engine.isGpuDisabled);
  BOOL gpuDisabled = NO;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);
  [mockBundle stopMocking];
}

- (void)testLifeCycleNotificationWillEnterForegroundForApplication {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockEngine = OCMPartialMock(engine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify(times(1), [mockEngine applicationWillEnterForeground:[OCMArg any]]);
  XCTAssertFalse(engine.isGpuDisabled);
  BOOL gpuDisabled = YES;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertFalse(gpuDisabled);
}

- (void)testLifeCycleNotificationWillEnterForegroundForScene {
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];
  NSNotification* sceneNotification =
      [NSNotification notificationWithName:UISceneWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  NSNotification* applicationNotification =
      [NSNotification notificationWithName:UIApplicationWillEnterForegroundNotification
                                    object:nil
                                  userInfo:nil];
  id mockEngine = OCMPartialMock(engine);
  [NSNotificationCenter.defaultCenter postNotification:sceneNotification];
  [NSNotificationCenter.defaultCenter postNotification:applicationNotification];
  OCMVerify(times(1), [mockEngine sceneWillEnterForeground:[OCMArg any]]);
  XCTAssertFalse(engine.isGpuDisabled);
  BOOL gpuDisabled = YES;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertFalse(gpuDisabled);
  [mockBundle stopMocking];
}

// Verifies a value assigned to `isGpuDisabled` before the engine runs is set on the shell.
//
// The property is public and readwrite, so an embedder that knows it is starting an engine into the
// background can set it before `run`. Reading the lifecycle state anywhere on the creation path
// would overwrite that assignment, and the caller has no way to observe it happening.
//
// See: https://github.com/flutter/flutter/issues/190835
- (void)testGpuStateSetBeforeRunIsAppliedToShell {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];

  engine.isGpuDisabled = YES;
  XCTAssertTrue(engine.isGpuDisabled);

  [engine run];

  XCTAssertTrue(engine.isGpuDisabled);

  BOOL gpuDisabled = NO;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);
}

// Verifies an engine created while the application is backgrounded starts with the GPU disabled.
//
// Lifecycle notifications only report transitions. Verify that we explicitly check GPU state on
// creation.
//
// See: https://github.com/flutter/flutter/issues/190835
- (void)testGpuIsDisabledWhenCreatedWhileBackgrounded {
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateBackground);
  [self addTeardownBlock:^{
    [mockApplication stopMocking];
  }];

  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];

  // Read at init. No notification could have arrived yet.
  XCTAssertTrue(engine.isGpuDisabled);

  [engine run];

  BOOL gpuDisabled = NO;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);
}

// Verifies an engine created while the app is foregrounded starts with the GPU available, and that
// detaching a view controller re-enables the GPU on an engine that currently has it disabled.
//
// Attaching or detaching a view controller must re-read the lifecycle state and update the current
// engine GPU state. An engine disabled by an earlier background transition must come back up with
// the GPU available once the application reads as foregrounded.
//
// This is specifically testing *app* scenarios, where `UIApplication.sharedApplication` is
// available.
//
// See: https://github.com/flutter/flutter/issues/190835
- (void)testGpuIsEnabledWhenCreatedWhileForegrounded {
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication applicationState]).andReturn(UIApplicationStateActive);
  [self addTeardownBlock:^{
    [mockApplication stopMocking];
  }];

  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  XCTAssertFalse(engine.isGpuDisabled);

  BOOL gpuDisabled = YES;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertFalse(gpuDisabled);

  // Detaching re-reads the lifecycle state. The application is readable, so the read must overwrite
  // this rather than preserve it.
  engine.isGpuDisabled = YES;
  engine.viewController = nil;

  XCTAssertFalse(engine.isGpuDisabled);

  gpuDisabled = YES;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertFalse(gpuDisabled);
}

// Verifies that detaching a view controller leaves the GPU disabled when the lifecycle state cannot
// be read.
//
// Attaching or detaching a view controller re-reads the lifecycle state. In an app extension, there
// is no `UIApplication`, and no scene without a view controller whose view is attached to a
// window's view hierarchy, so we have no source to check. The value determined by the last scene
// notification is the only information available, so we preserve that.
//
// In particular, an engine disabled while its scene is backgrounded must stay disabled, since
// rendering in the background will result in app termination.
//
// See: https://github.com/flutter/flutter/issues/190835
- (void)testGpuStateIsPreservedWhenLifecycleStateIsUnknown {
  // Declaring `NSExtension` puts `FlutterSharedApplication` into its app extension configuration
  // rather than stubbing its result.
  //
  // `isAvailable` is NO, `application` returns nil without touching `UIApplication`, and the engine
  // registers the scene observers rather than the application ones.
  id mockBundle = OCMPartialMock([NSBundle mainBundle]);
  OCMStub([mockBundle objectForInfoDictionaryKey:@"NSExtension"]).andReturn(@{
    @"NSExtensionPointIdentifier" : @"com.apple.share-services"
  });
  [self addTeardownBlock:^{
    [mockBundle stopMocking];
  }];
  XCTAssertNil(FlutterSharedApplication.application);

  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  // The scene notification is the only signal available in this configuration, and the engine is
  // observing for it because the bundle declares an extension.
  [[NSNotificationCenter defaultCenter]
      postNotification:[NSNotification notificationWithName:UISceneDidEnterBackgroundNotification
                                                     object:nil
                                                   userInfo:nil]];
  XCTAssertTrue(engine.isGpuDisabled);

  // Detaching re-reads the lifecycle state, and must find no source to overwrite the above with.
  engine.viewController = nil;

  XCTAssertTrue(engine.isGpuDisabled);

  BOOL gpuDisabled = NO;
  [engine shell].GetIsGpuDisabledSyncSwitch()->Execute(
      fml::SyncSwitch::Handlers().SetIfTrue([&] { gpuDisabled = YES; }).SetIfFalse([&] {
        gpuDisabled = NO;
      }));
  XCTAssertTrue(gpuDisabled);
}

// Verifies a handler registered against a background FlutterTaskQueue runs off the platform thread.
//
// Using the `FlutterTaskQueue` public API, a plugin may register a channel handler against a
// background queue and expect to be called off the platform thread. `PlatformMessageHandlerIosTest`
// tests the handler in isolation, but doesn't cover the full path an actual plugin takes:
//
// `-[FlutterEngine makeBackgroundTaskQueue]` and
// `-[FlutterEngine setMessageHandlerOnChannel:binaryMessageHandler:taskQueue:]`.
//
// The embedder API has no equivalent concept: `EmbedderPlatformMessageHandler` always trampolines
// to the platform thread, so this contract has to be reproduced explicitly during embedder API
// migration.
//
// `testNilTaskQueueDeliversOnThePlatformThread`, tests the other direction.
- (void)testBackgroundTaskQueueDeliversOffThePlatformThread {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  NSObject<FlutterTaskQueue>* taskQueue = [engine makeBackgroundTaskQueue];
  XCTAssertNotNil(taskQueue);

  NSString* channel = @"com.example.background";
  XCTestExpectation* didCallHandler = [self expectationWithDescription:@"didCallHandler"];
  FlutterBinaryMessengerConnection connection =
      [engine setMessageHandlerOnChannel:channel
                    binaryMessageHandler:^(NSData* _Nullable message, FlutterBinaryReply reply) {
                      XCTAssertFalse([NSThread isMainThread]);
                      reply(nil);
                      [didCallHandler fulfill];
                    }
                               taskQueue:taskQueue];
  XCTAssertTrue(connection > 0);

  // Deliver a message the way the platform view would on receiving one from the engine.
  auto response = TestPlatformMessageResponse::Create();
  engine.platformView->GetPlatformMessageHandlerIos()->HandlePlatformMessage(
      std::make_unique<flutter::PlatformMessage>(channel.UTF8String, response));

  [self waitForExpectationsWithTimeout:5.0 handler:nil];
  XCTAssertTrue(response->is_complete());

  [engine cleanUpConnection:connection];
}

// Verifies a handler registered without a task queue runs on the platform thread.
//
// Together with `testBackgroundTaskQueueDeliversOffThePlatformThread` locks in the invariant that
// the task queue argument, and nothing else, decides the thread. The default is the platform
// thread, which needs to be preserved throughout embedder API migration: this is what allows
// plugins interact with UIKit directly from their channel handlers.
//
// This is the half the embedder API migration is most likely to cause to pass by accident.
// `EmbedderPlatformMessageHandler` trampolines everything to the platform thread, so an
// implementation that never leaves it goes green here and fails only in
// `testBackgroundTaskQueueDeliversOffThePlatformThread`.
- (void)testNilTaskQueueDeliversOnThePlatformThread {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  NSString* channel = @"com.example.platform";
  XCTestExpectation* didCallHandler = [self expectationWithDescription:@"didCallHandler"];
  FlutterBinaryMessengerConnection connection =
      [engine setMessageHandlerOnChannel:channel
                    binaryMessageHandler:^(NSData* _Nullable message, FlutterBinaryReply reply) {
                      XCTAssertTrue([NSThread isMainThread]);
                      reply(nil);
                      [didCallHandler fulfill];
                    }
                               taskQueue:nil];
  XCTAssertTrue(connection > 0);

  auto response = TestPlatformMessageResponse::Create();
  engine.platformView->GetPlatformMessageHandlerIos()->HandlePlatformMessage(
      std::make_unique<flutter::PlatformMessage>(channel.UTF8String, response));

  [self waitForExpectationsWithTimeout:5.0 handler:nil];
  XCTAssertTrue(response->is_complete());

  [engine cleanUpConnection:connection];
}

- (void)testSingleSceneEngineRegistersWithSceneLifeCycleDelegate {
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication supportsMultipleScenes]).andReturn(NO);

  id mockLifeCycleDelegate = OCMClassMock([FlutterPluginSceneLifeCycleDelegate class]);

  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  OCMVerify(times(1), [mockLifeCycleDelegate registerEngineForSingleScene:engine]);
  [mockApplication stopMocking];
  [mockLifeCycleDelegate stopMocking];
}

- (void)testMultiSceneEngineDoesNotRegisterWithSingleSceneLifeCycleDelegate {
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication supportsMultipleScenes]).andReturn(YES);

  id mockLifeCycleDelegate = OCMClassMock([FlutterPluginSceneLifeCycleDelegate class]);

  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  OCMVerify(times(0), [mockLifeCycleDelegate registerEngineForSingleScene:engine]);
  [mockApplication stopMocking];
  [mockLifeCycleDelegate stopMocking];
}

- (void)testSpawnsShareGpuContext {
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar"];
  [engine run];
  FlutterEngine* spawn = [engine spawnWithEntrypoint:nil
                                          libraryURI:nil
                                        initialRoute:nil
                                      entrypointArgs:nil];
  XCTAssertNotNil(spawn);
  XCTAssertTrue(engine.platformView != nullptr);
  XCTAssertTrue(spawn.platformView != nullptr);
  std::shared_ptr<flutter::IOSContext> engine_context = engine.platformView->GetIosContext();
  std::shared_ptr<flutter::IOSContext> spawn_context = spawn.platformView->GetIosContext();
  XCTAssertEqual(engine_context, spawn_context);
}

- (void)testEnableSemanticsWhenFlutterViewAccessibilityDidCall {
  FlutterEngineSpy* engine = [[FlutterEngineSpy alloc] initWithName:@"foobar"];
  engine.ensureSemanticsEnabledCalled = NO;
  [engine flutterViewAccessibilityDidCall];
  XCTAssertTrue(engine.ensureSemanticsEnabledCalled);
}

- (void)testCanMergePlatformAndUIThread {
#if defined(TARGET_IPHONE_SIMULATOR) && TARGET_IPHONE_SIMULATOR
  auto settings = FLTDefaultSettingsForBundle();
  FlutterDartProject* project = [[FlutterDartProject alloc] initWithSettings:settings];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"foobar" project:project];
  [engine run];

  XCTAssertEqual(engine.shell.GetTaskRunners().GetUITaskRunner(),
                 engine.shell.GetTaskRunners().GetPlatformTaskRunner());
#endif  // defined(TARGET_IPHONE_SIMULATOR) && TARGET_IPHONE_SIMULATOR
}

- (void)testAddSceneDelegateToRegistrar {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  id mockEngine = OCMPartialMock(engine);
  NSObject<FlutterPluginRegistrar>* registrar = [mockEngine registrarForPlugin:@"plugin"];
  id mockPlugin = OCMProtocolMock(@protocol(TestFlutterPluginWithSceneEvents));
  [registrar addSceneDelegate:mockPlugin];

  OCMVerify(times(1), [mockEngine addSceneLifeCycleDelegate:[OCMArg any]]);
}

- (void)testNotifyAppDelegateOfEngineInitialization {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];

  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  id mockAppDelegate = OCMProtocolMock(@protocol(FlutterImplicitEngineDelegate));
  OCMStub([mockApplication delegate]).andReturn(mockAppDelegate);

  [engine performImplicitEngineCallback];
  OCMVerify(times(1), [mockAppDelegate didInitializeImplicitFlutterEngine:[OCMArg any]]);
}

- (void)testRegistrarForPlugin {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  FlutterEngine* mockEngine = OCMPartialMock(engine);
  id mockViewController = OCMClassMock([FlutterViewController class]);
  id mockBinaryMessenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  id mockTextureRegistry = OCMProtocolMock(@protocol(FlutterTextureRegistry));
  id mockPlatformViewController = OCMClassMock([FlutterPlatformViewsController class]);
  OCMStub([mockEngine viewController]).andReturn(mockViewController);
  OCMStub([mockEngine binaryMessenger]).andReturn(mockBinaryMessenger);
  OCMStub([mockEngine textureRegistry]).andReturn(mockTextureRegistry);
  OCMStub([mockEngine platformViewsController]).andReturn(mockPlatformViewController);

  NSString* pluginKey = @"plugin";
  NSString* assetKey = @"asset";
  NSString* factoryKey = @"platform_view_factory";

  NSObject<FlutterPluginRegistrar>* registrar = [mockEngine registrarForPlugin:pluginKey];

  XCTAssertTrue([registrar respondsToSelector:@selector(messenger)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(textures)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(registerViewFactory:withId:)]);
  XCTAssertTrue([registrar
      respondsToSelector:@selector(registerViewFactory:withId:gestureRecognizersBlockingPolicy:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(viewController)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(publish:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(valuePublishedByPlugin:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(addMethodCallDelegate:channel:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(addApplicationDelegate:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(lookupKeyForAsset:)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(lookupKeyForAsset:fromPackage:)]);

  // Verify messenger, textures, and viewController forwards to FlutterEngine
  XCTAssertEqual(registrar.messenger, mockBinaryMessenger);
  XCTAssertEqual(registrar.textures, mockTextureRegistry);
  XCTAssertEqual(registrar.viewController, mockViewController);

  // Verify registerViewFactory:withId:, registerViewFactory:withId:gestureRecognizersBlockingPolicy
  // forwards to FlutterEngine
  id mockPlatformViewFactory = OCMProtocolMock(@protocol(FlutterPlatformViewFactory));
  [registrar registerViewFactory:mockPlatformViewFactory withId:factoryKey];
  [registrar registerViewFactory:mockPlatformViewFactory
                                withId:factoryKey
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  OCMVerify(times(2), [mockPlatformViewController registerViewFactory:mockPlatformViewFactory
                                                               withId:factoryKey
                                     gestureRecognizersBlockingPolicy:
                                         FlutterPlatformViewGestureRecognizersBlockingPolicyEager]);

  // Verify publish forwards to FlutterEngine
  id plugin = OCMProtocolMock(@protocol(FlutterPlugin));
  [registrar publish:plugin];
  XCTAssertEqual(mockEngine.pluginPublications[pluginKey], plugin);

  // Verify lookup forwards to FlutterEngine by fetching the published plugin
  id published = [registrar valuePublishedByPlugin:pluginKey];
  XCTAssertEqual(plugin, published);

  // Verify lookupKeyForAsset:, lookupKeyForAsset:fromPackage forward to engine
  [registrar lookupKeyForAsset:assetKey];
  OCMVerify(times(1), [mockEngine lookupKeyForAsset:assetKey]);
  [registrar lookupKeyForAsset:assetKey fromPackage:pluginKey];
  OCMVerify(times(1), [mockEngine lookupKeyForAsset:assetKey fromPackage:pluginKey]);
}

- (void)testRegistrarForApplication {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  FlutterEngine* mockEngine = OCMPartialMock(engine);
  id mockViewController = OCMClassMock([FlutterViewController class]);
  id mockBinaryMessenger = OCMProtocolMock(@protocol(FlutterBinaryMessenger));
  id mockTextureRegistry = OCMProtocolMock(@protocol(FlutterTextureRegistry));
  id mockPlatformViewController = OCMClassMock([FlutterPlatformViewsController class]);
  OCMStub([mockEngine viewController]).andReturn(mockViewController);
  OCMStub([mockEngine binaryMessenger]).andReturn(mockBinaryMessenger);
  OCMStub([mockEngine textureRegistry]).andReturn(mockTextureRegistry);
  OCMStub([mockEngine platformViewsController]).andReturn(mockPlatformViewController);

  NSString* pluginKey = @"plugin";
  NSString* factoryKey = @"platform_view_factory";

  NSObject<FlutterApplicationRegistrar>* registrar = [mockEngine registrarForApplication:pluginKey];

  XCTAssertTrue([registrar respondsToSelector:@selector(engineIdentifier)]);
  XCTAssertEqual(registrar.engineIdentifier, engine.engineIdentifier);
  XCTAssertTrue([registrar respondsToSelector:@selector(messenger)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(textures)]);
  XCTAssertTrue([registrar respondsToSelector:@selector(registerViewFactory:withId:)]);
  XCTAssertTrue([registrar
      respondsToSelector:@selector(registerViewFactory:withId:gestureRecognizersBlockingPolicy:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(viewController)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(publish:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(valuePublishedByPlugin:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(addMethodCallDelegate:channel:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(addApplicationDelegate:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(lookupKeyForAsset:)]);
  XCTAssertFalse([registrar respondsToSelector:@selector(lookupKeyForAsset:fromPackage:)]);

  // Verify messenger and textures forwards to FlutterEngine
  XCTAssertEqual(registrar.messenger, mockBinaryMessenger);
  XCTAssertEqual(registrar.textures, mockTextureRegistry);

  // Verify registerViewFactory:withId:, registerViewFactory:withId:gestureRecognizersBlockingPolicy
  // forwards to FlutterEngine
  id mockPlatformViewFactory = OCMProtocolMock(@protocol(FlutterPlatformViewFactory));
  [registrar registerViewFactory:mockPlatformViewFactory withId:factoryKey];
  [registrar registerViewFactory:mockPlatformViewFactory
                                withId:factoryKey
      gestureRecognizersBlockingPolicy:FlutterPlatformViewGestureRecognizersBlockingPolicyEager];
  OCMVerify(times(2), [mockPlatformViewController registerViewFactory:mockPlatformViewFactory
                                                               withId:factoryKey
                                     gestureRecognizersBlockingPolicy:
                                         FlutterPlatformViewGestureRecognizersBlockingPolicyEager]);
}

- (void)testSendDeepLinkToFrameworkTimesOut {
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  id mockEngine = OCMPartialMock(engine);
  id mockEngineFirstFrameCallback = [OCMArg invokeBlockWithArgs:@YES, nil];
  OCMStub([mockEngine waitForFirstFrame:3.0 callback:mockEngineFirstFrameCallback]);

  NSURL* url = [NSURL URLWithString:@"example.com"];

  [mockEngine sendDeepLinkToFramework:url
                    completionHandler:^(BOOL success) {
                      XCTAssertFalse(success);
                    }];
}

- (void)testSendDeepLinkToFrameworkUsingNavigationChannel {
  NSString* urlString = @"example.com";
  NSURL* url = [NSURL URLWithString:urlString];
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  id mockEngine = OCMPartialMock(engine);
  id mockEngineFirstFrameCallback = [OCMArg invokeBlockWithArgs:@NO, nil];
  OCMStub([mockEngine waitForFirstFrame:3.0 callback:mockEngineFirstFrameCallback]);
  id mockNavigationChannel = OCMClassMock([FlutterMethodChannel class]);
  OCMStub([mockEngine navigationChannel]).andReturn(mockNavigationChannel);
  id mockNavigationChannelCallback = [OCMArg invokeBlockWithArgs:@1, nil];
  OCMStub([mockNavigationChannel invokeMethod:@"pushRouteInformation"
                                    arguments:@{@"location" : urlString}
                                       result:mockNavigationChannelCallback]);

  [mockEngine sendDeepLinkToFramework:url
                    completionHandler:^(BOOL success) {
                      XCTAssertTrue(success);
                    }];
}

- (void)testSendDeepLinkToFrameworkUsingNavigationChannelFails {
  NSString* urlString = @"example.com";
  NSURL* url = [NSURL URLWithString:urlString];
  FlutterDartProject* project = [[FlutterDartProject alloc] init];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:project];
  id mockEngine = OCMPartialMock(engine);
  id mockEngineFirstFrameCallback = [OCMArg invokeBlockWithArgs:@NO, nil];
  OCMStub([mockEngine waitForFirstFrame:3.0 callback:mockEngineFirstFrameCallback]);
  id mockNavigationChannel = OCMClassMock([FlutterMethodChannel class]);
  OCMStub([mockEngine navigationChannel]).andReturn(mockNavigationChannel);
  id mockNavigationChannelCallback = [OCMArg invokeBlockWithArgs:@0, nil];
  OCMStub([mockNavigationChannel invokeMethod:@"pushRouteInformation"
                                    arguments:@{@"location" : urlString}
                                       result:mockNavigationChannelCallback]);

  [mockEngine sendDeepLinkToFramework:url
                    completionHandler:^(BOOL success) {
                      XCTAssertFalse(success);
                    }];
}

#pragma mark - Scene Lifecycle Warning Tests

- (void)testAddApplicationDelegateLogsWarningWhenPluginDoesNotConformToSceneDelegate {
  FlutterStringOutputWriter* writer = [[FlutterStringOutputWriter alloc] init];
  writer.expectedOutput = @"uses deprecated application lifecycle events";
  FlutterLogger.outputWriter = writer;

  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:nil];
  id<FlutterPluginRegistrar> registrar = [engine registrarForPlugin:@"TestPlugin"];

  // Create a mock plugin that does NOT conform to FlutterSceneLifeCycleDelegate.
  id mockPlugin = OCMProtocolMock(@protocol(FlutterPlugin));

  id mockAppDelegate = OCMProtocolMock(@protocol(FlutterAppLifeCycleProvider));
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication delegate]).andReturn(mockAppDelegate);

  [registrar addApplicationDelegate:mockPlugin];

  XCTAssertTrue(writer.gotExpectedOutput,
                @"Expected warning about plugin not adopting scenes was not logged");
}

- (void)testAddApplicationDelegateDoesNotLogWarningWhenPluginConformsToSceneDelegate {
  FlutterStringOutputWriter* writer = [[FlutterStringOutputWriter alloc] init];
  FlutterLogger.outputWriter = writer;

  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:nil];
  id<FlutterPluginRegistrar> registrar = [engine registrarForPlugin:@"TestPluginWithSceneEvents"];

  id mockPlugin = OCMProtocolMock(@protocol(TestFlutterPluginWithSceneEvents));

  id mockAppDelegate = OCMProtocolMock(@protocol(FlutterAppLifeCycleProvider));
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication delegate]).andReturn(mockAppDelegate);

  [registrar addApplicationDelegate:mockPlugin];

  XCTAssertFalse(writer.didLog, @"No warning should be logged for scene-conforming plugin");
}

- (void)testAddApplicationDelegateDoesNotLogWarningWhenPluginDoesNotUseLifecycleEvents {
  FlutterStringOutputWriter* writer = [[FlutterStringOutputWriter alloc] init];
  FlutterLogger.outputWriter = writer;

  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"engine" project:nil];
  id<FlutterPluginRegistrar> registrar = [engine registrarForPlugin:@"MinimalPlugin"];

  // Use a concrete FlutterPlugin that does NOT implement any lifecycle methods.
  // Even though it does not conform to FlutterSceneLifeCycleDelegate,
  // no warning should be logged because it doesn't use any lifecycle events.
  TestMinimalFlutterPlugin* plugin = [[TestMinimalFlutterPlugin alloc] init];

  id mockAppDelegate = OCMProtocolMock(@protocol(FlutterAppLifeCycleProvider));
  id mockApplication = OCMClassMock([UIApplication class]);
  OCMStub([mockApplication sharedApplication]).andReturn(mockApplication);
  OCMStub([mockApplication delegate]).andReturn(mockAppDelegate);

  [registrar addApplicationDelegate:plugin];

  XCTAssertFalse(writer.didLog,
                 @"No warning should be logged for a plugin that doesn't use lifecycle events");
}

@end
