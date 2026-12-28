// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Cocoa/Cocoa.h>
#import <XCTest/XCTest.h>

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterChannels.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterDartProject.h"
#import "flutter/shell/platform/darwin/macos/framework/Headers/FlutterEngine.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterDartProject_Internal.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterEngine_Internal.h"

@interface FlutterTestClipboardPasteboard : FlutterPasteboard
@end

@implementation FlutterTestClipboardPasteboard {
  NSMutableDictionary<NSPasteboardType, NSData*>* _dataByType;
  NSMutableSet<NSPasteboardType>* _declaredTypes;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _dataByType = [[NSMutableDictionary alloc] init];
    _declaredTypes = [[NSMutableSet alloc] init];
  }
  return self;
}

- (NSInteger)clearContents {
  NSInteger count = _dataByType.count > 0 ? 1 : 0;
  [_dataByType removeAllObjects];
  [_declaredTypes removeAllObjects];
  return count;
}

- (NSInteger)declareTypes:(NSArray<NSPasteboardType>*)newTypes owner:(nullable id)newOwner {
  [_dataByType removeAllObjects];
  [_declaredTypes removeAllObjects];
  [_declaredTypes addObjectsFromArray:newTypes];
  return 1;
}

- (NSString*)stringForType:(NSPasteboardType)dataType {
  NSData* data = _dataByType[dataType];
  if (!data) {
    return nil;
  }
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

- (BOOL)setString:(NSString*)string forType:(NSPasteboardType)dataType {
  if (!string || !dataType) {
    return NO;
  }
  if (_declaredTypes.count == 0) {
    [_declaredTypes addObject:dataType];
  } else if (![_declaredTypes containsObject:dataType]) {
    return NO;
  }
  _dataByType[dataType] = [string dataUsingEncoding:NSUTF8StringEncoding];
  return YES;
}

- (NSData*)dataForType:(NSPasteboardType)dataType {
  return _dataByType[dataType];
}

- (BOOL)setData:(NSData*)data forType:(NSPasteboardType)dataType {
  // Mirrors AppKit NSPasteboard: setData:forType: requires types to be declared first
  // (unlike setString:forType:, calling setData:forType: right after clearContents returns NO).
  if (!data || !dataType || ![_declaredTypes containsObject:dataType]) {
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

@interface FlutterClipboardTest : XCTestCase
@end

@implementation FlutterClipboardTest

- (FlutterEngine*)createTestEngineWithPasteboard:(FlutterPasteboard*)pasteboard {
  FlutterDartProject* project = [[FlutterDartProject alloc] initWithAssetsPath:@"assets"
                                                                   ICUDataPath:@"icudtl.dat"];
  FlutterEngine* engine = [[FlutterEngine alloc] initWithName:@"test"
                                                      project:project
                                       allowHeadlessExecution:YES];
  engine.pasteboard = pasteboard;
  return engine;
}

- (void)testClipboardRichDataRoundTrip {
  FlutterTestClipboardPasteboard* pasteboard = [[FlutterTestClipboardPasteboard alloc] init];
  FlutterEngine* engine = [self createTestEngineWithPasteboard:pasteboard];

  const uint8_t kRawPng[] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  NSData* expectedPngData = [NSData dataWithBytes:kRawPng length:sizeof(kRawPng)];
  NSArray<NSNumber*>* pngBytes = @[ @0x89, @0x50, @0x4E, @0x47, @0x0D, @0x0A, @0x1A, @0x0A ];
  FlutterMethodCall* setCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                        arguments:@{@"data" : pngBytes, @"format" : @"image/png"}];
  __block BOOL setCalled = NO;
  [engine handleMethodCall:setCall
                    result:^(id _Nullable result) {
                      XCTAssertNil(result);
                      setCalled = YES;
                    }];
  XCTAssertTrue(setCalled);

  FlutterMethodCall* hasPngCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings"
                                        arguments:@{@"format" : @"image/png"}];
  __block NSDictionary* hasPngResult = nil;
  [engine handleMethodCall:hasPngCall
                    result:^(id _Nullable result) {
                      hasPngResult = result;
                    }];
  XCTAssertEqualObjects(hasPngResult[@"value"], @YES);

  FlutterMethodCall* hasGifCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings"
                                        arguments:@{@"format" : @"image/gif"}];
  __block NSDictionary* hasGifResult = nil;
  [engine handleMethodCall:hasGifCall
                    result:^(id _Nullable result) {
                      hasGifResult = result;
                    }];
  XCTAssertEqualObjects(hasGifResult[@"value"], @NO);

  FlutterMethodCall* getCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                 arguments:@"image/png"];
  __block NSDictionary* getResult = nil;
  [engine handleMethodCall:getCall
                    result:^(id _Nullable result) {
                      getResult = result;
                    }];
  XCTAssertNotNil(getResult);
  XCTAssertEqualObjects(getResult[@"data"], [expectedPngData base64EncodedStringWithOptions:0]);

  [engine shutDownEngine];
}

- (void)testClipboardPlainTextRoundTrip {
  FlutterTestClipboardPasteboard* pasteboard = [[FlutterTestClipboardPasteboard alloc] init];
  FlutterEngine* engine = [self createTestEngineWithPasteboard:pasteboard];

  FlutterMethodCall* setCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                        arguments:@{@"text" : @"hello macos"}];
  [engine handleMethodCall:setCall
                    result:^(id _Nullable result){
                    }];

  FlutterMethodCall* hasTextCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings" arguments:@"text/plain"];
  __block NSDictionary* hasTextResult = nil;
  [engine handleMethodCall:hasTextCall
                    result:^(id _Nullable result) {
                      hasTextResult = result;
                    }];
  XCTAssertEqualObjects(hasTextResult[@"value"], @YES);

  FlutterMethodCall* getCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                 arguments:@"text/plain"];
  __block NSDictionary* getResult = nil;
  [engine handleMethodCall:getCall
                    result:^(id _Nullable result) {
                      getResult = result;
                    }];
  XCTAssertNotNil(getResult);
  XCTAssertEqualObjects(getResult[@"text"], @"hello macos");

  [engine shutDownEngine];
}

- (void)testClipboardRichDataWithTextPreservesBoth {
  FlutterTestClipboardPasteboard* pasteboard = [[FlutterTestClipboardPasteboard alloc] init];
  FlutterEngine* engine = [self createTestEngineWithPasteboard:pasteboard];

  const uint8_t kRawPng[] = {0x89, 0x50, 0x4E, 0x47};
  NSData* expectedPngData = [NSData dataWithBytes:kRawPng length:sizeof(kRawPng)];
  NSArray<NSNumber*>* pngBytes = @[ @0x89, @0x50, @0x4E, @0x47 ];
  FlutterMethodCall* setCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                                                 arguments:@{
                                                                   @"data" : pngBytes,
                                                                   @"format" : @"image/png",
                                                                   @"text" : @"macos caption",
                                                                 }];
  [engine handleMethodCall:setCall
                    result:^(id _Nullable result){
                    }];

  FlutterMethodCall* getPngCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                    arguments:@"image/png"];
  __block NSDictionary* pngResult = nil;
  [engine handleMethodCall:getPngCall
                    result:^(id _Nullable result) {
                      pngResult = result;
                    }];
  XCTAssertEqualObjects(pngResult[@"data"], [expectedPngData base64EncodedStringWithOptions:0]);

  FlutterMethodCall* getTextCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                     arguments:@"text/plain"];
  __block NSDictionary* textResult = nil;
  [engine handleMethodCall:getTextCall
                    result:^(id _Nullable result) {
                      textResult = result;
                    }];
  XCTAssertEqualObjects(textResult[@"text"], @"macos caption");

  [engine shutDownEngine];
}

@end
