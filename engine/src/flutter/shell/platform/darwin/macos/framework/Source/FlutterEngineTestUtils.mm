
// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngineTestUtils.h"

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngine_Internal.h"

#include "flutter/testing/testing.h"

FLUTTER_ASSERT_ARC

/**
 * Fake pasteboard implementation to allow tests to work in environments without a real
 * pasteboard.
 */
@interface FakePasteboard : FlutterPasteboard
@end

@implementation FakePasteboard {
  NSString* _result;
  NSMutableDictionary<NSPasteboardType, NSData*>* _dataByType;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _dataByType = [[NSMutableDictionary alloc] init];
  }
  return self;
}

- (NSInteger)clearContents {
  size_t changeCount = (_result != nil || _dataByType.count > 0) ? 1 : 0;
  _result = nil;
  [_dataByType removeAllObjects];
  return changeCount;
}

- (NSInteger)declareTypes:(NSArray<NSPasteboardType>*)newTypes owner:(nullable id)newOwner {
  _result = nil;
  [_dataByType removeAllObjects];
  return 1;
}

- (NSString*)stringForType:(NSPasteboardType)dataType {
  return _result;
}

- (BOOL)setString:(NSString*)string forType:(NSPasteboardType)dataType {
  _result = string;
  if (string != nil && dataType != nil) {
    _dataByType[dataType] = [string dataUsingEncoding:NSUTF8StringEncoding];
  }
  return YES;
}

- (NSData*)dataForType:(NSPasteboardType)dataType {
  return _dataByType[dataType];
}

- (BOOL)setData:(NSData*)data forType:(NSPasteboardType)dataType {
  if (!data || !dataType) {
    return NO;
  }
  _dataByType[dataType] = [data copy];
  return YES;
}

- (NSPasteboardType)availableTypeFromArray:(NSArray<NSPasteboardType>*)types {
  for (NSPasteboardType type in types) {
    if (_dataByType[type] != nil) {
      return type;
    }
  }
  return nil;
}

@end

namespace flutter::testing {

FlutterEngineTest::FlutterEngineTest() = default;

void FlutterEngineTest::SetUp() {
  native_resolver_ = std::make_shared<TestDartNativeResolver>();
  NSString* fixtures = @(testing::GetFixturesPath());
  project_ = [[FlutterDartProject alloc]
      initWithAssetsPath:fixtures
             ICUDataPath:[fixtures stringByAppendingString:@"/icudtl.dat"]];
  project_.rootIsolateCreateCallback = FlutterEngineTest::IsolateCreateCallback;
  engine_ = [[FlutterEngine alloc] initWithName:@"test"
                                        project:project_
                         allowHeadlessExecution:true];
}

void FlutterEngineTest::TearDown() {
  [engine_ shutDownEngine];
  engine_ = nil;
  native_resolver_.reset();
}

void FlutterEngineTest::ShutDownEngine() {
  [engine_ shutDownEngine];
  engine_ = nil;
}

void FlutterEngineTest::IsolateCreateCallback(void* user_data) {
  native_resolver_->SetNativeResolverForIsolate();
}

void FlutterEngineTest::AddNativeCallback(const char* name, Dart_NativeFunction function) {
  native_resolver_->AddNativeCallback({name}, function);
}

void FlutterEngineTest::AddFfiNativeCallback(const char* name, void* function) {
  native_resolver_->AddFfiNativeCallback({name}, function);
}

id CreateMockFlutterEngine(NSString* pasteboardString) {
  NSString* fixtures = @(testing::GetFixturesPath());
  FlutterDartProject* project = [[FlutterDartProject alloc]
      initWithAssetsPath:fixtures
             ICUDataPath:[fixtures stringByAppendingString:@"/icudtl.dat"]];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"test"
                                                      project:project
                                       allowHeadlessExecution:true];

  FakePasteboard* pasteboardMock = [[FakePasteboard alloc] init];
  [pasteboardMock setString:pasteboardString forType:NSPasteboardTypeString];
  engine.pasteboard = pasteboardMock;
  id engineMock = OCMPartialMock(engine);
  return engineMock;
}

MockFlutterEngineTest::MockFlutterEngineTest() = default;

void MockFlutterEngineTest::SetUp() {
  engine_mock_ = CreateMockFlutterEngine(@"");
}

void MockFlutterEngineTest::TearDown() {
  [engine_mock_ shutDownEngine];
  [engine_mock_ stopMocking];
  engine_mock_ = nil;
}

void MockFlutterEngineTest::ShutDownEngine() {
  [engine_mock_ shutDownEngine];
  engine_mock_ = nil;
}

}  // namespace flutter::testing
