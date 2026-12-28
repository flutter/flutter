// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <XCTest/XCTest.h>

#import <OCMock/OCMock.h>
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterChannels.h"
#import "flutter/shell/platform/darwin/ios/framework/Headers/FlutterEngine.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformPlugin.h"

@interface FlutterFakeUIPasteboard : NSObject
@property(nonatomic, copy, nullable) NSString* string;
@property(nonatomic, copy) NSArray<NSDictionary<NSString*, id>*>* items;
@property(nonatomic, readonly) BOOL hasStrings;
@property(nonatomic, strong, nullable) UIImage* image;
@property(nonatomic, readonly) BOOL hasImages;
- (nullable NSData*)dataForPasteboardType:(NSString*)pasteboardType;
- (void)setData:(NSData*)data forPasteboardType:(NSString*)pasteboardType;
- (BOOL)containsPasteboardTypes:(NSArray<NSString*>*)pasteboardTypes;
@end

@implementation FlutterFakeUIPasteboard {
  NSMutableDictionary<NSString*, NSData*>* _dataByType;
  NSString* _string;
}

- (instancetype)init {
  self = [super init];
  if (self) {
    _dataByType = [[NSMutableDictionary alloc] init];
  }
  return self;
}

- (NSString*)string {
  return _string;
}

- (void)setString:(NSString*)string {
  // Mirrors UIKit UIPasteboard: assigning to .string replaces all pasteboard items.
  [_dataByType removeAllObjects];
  _string = [string copy];
  if (_string != nil) {
    _dataByType[@"public.utf8-plain-text"] = [_string dataUsingEncoding:NSUTF8StringEncoding];
  }
}

- (NSArray<NSDictionary<NSString*, id>*>*)items {
  if (_dataByType.count == 0) {
    return @[];
  }
  return @[ [_dataByType copy] ];
}

- (void)setItems:(NSArray<NSDictionary<NSString*, id>*>*)items {
  [_dataByType removeAllObjects];
  _string = nil;
  for (NSDictionary<NSString*, id>* item in items) {
    for (NSString* type in item) {
      id value = item[type];
      if ([value isKindOfClass:[NSData class]]) {
        _dataByType[type] = [value copy];
      } else if ([value isKindOfClass:[NSString class]]) {
        NSString* strValue = (NSString*)value;
        _dataByType[type] = [strValue dataUsingEncoding:NSUTF8StringEncoding];
        if ([type isEqualToString:@"public.utf8-plain-text"]) {
          _string = [strValue copy];
        }
      }
    }
  }
}

- (BOOL)hasStrings {
  return _string.length > 0;
}

- (BOOL)hasImages {
  return _image != nil;
}

- (NSData*)dataForPasteboardType:(NSString*)pasteboardType {
  return _dataByType[pasteboardType];
}

- (void)setData:(NSData*)data forPasteboardType:(NSString*)pasteboardType {
  if (!data || !pasteboardType) {
    return;
  }
  _dataByType[pasteboardType] = [data copy];
}

- (BOOL)containsPasteboardTypes:(NSArray<NSString*>*)pasteboardTypes {
  for (NSString* type in pasteboardTypes) {
    if (_dataByType[type] != nil) {
      return YES;
    }
  }
  return NO;
}

@end

@interface FlutterPlatformPluginClipboardTest : XCTestCase
@end

@implementation FlutterPlatformPluginClipboardTest {
  FlutterFakeUIPasteboard* _fakePasteboard;
  id _mockPasteboardClass;
}

- (void)setUp {
  [super setUp];
  _fakePasteboard = [[FlutterFakeUIPasteboard alloc] init];
  _mockPasteboardClass = OCMClassMock([UIPasteboard class]);
  OCMStub([_mockPasteboardClass generalPasteboard]).andReturn(_fakePasteboard);
}

- (void)tearDown {
  [_mockPasteboardClass stopMocking];
  _mockPasteboardClass = nil;
  _fakePasteboard = nil;
  [super tearDown];
}

- (FlutterPlatformPlugin*)createPlugin {
  id dummyEngine = (FlutterEngine*)[[NSObject alloc] init];
  return [[FlutterPlatformPlugin alloc] initWithEngine:dummyEngine];
}

- (void)testClipboardRichDataRoundTrip {
  FlutterPlatformPlugin* plugin = [self createPlugin];

  const uint8_t kRawPng[] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  NSData* expectedPngData = [NSData dataWithBytes:kRawPng length:sizeof(kRawPng)];
  NSArray<NSNumber*>* pngBytes = @[ @0x89, @0x50, @0x4E, @0x47, @0x0D, @0x0A, @0x1A, @0x0A ];
  FlutterMethodCall* setCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                        arguments:@{@"data" : pngBytes, @"format" : @"image/png"}];
  __block BOOL setCalled = NO;
  [plugin handleMethodCall:setCall
                    result:^(id _Nullable result) {
                      XCTAssertNil(result);
                      setCalled = YES;
                    }];
  XCTAssertTrue(setCalled);

  FlutterMethodCall* hasPngCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings"
                                        arguments:@{@"format" : @"image/png"}];
  __block NSDictionary* hasPngResult = nil;
  [plugin handleMethodCall:hasPngCall
                    result:^(id _Nullable result) {
                      hasPngResult = result;
                    }];
  XCTAssertEqualObjects(hasPngResult[@"value"], @YES);

  FlutterMethodCall* hasGifCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings"
                                        arguments:@{@"format" : @"image/gif"}];
  __block NSDictionary* hasGifResult = nil;
  [plugin handleMethodCall:hasGifCall
                    result:^(id _Nullable result) {
                      hasGifResult = result;
                    }];
  XCTAssertEqualObjects(hasGifResult[@"value"], @NO);

  FlutterMethodCall* getCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                 arguments:@"image/png"];
  __block NSDictionary* getResult = nil;
  [plugin handleMethodCall:getCall
                    result:^(id _Nullable result) {
                      getResult = result;
                    }];
  XCTAssertNotNil(getResult);
  XCTAssertEqualObjects(getResult[@"data"], [expectedPngData base64EncodedStringWithOptions:0]);
}

- (void)testClipboardPlainTextRoundTrip {
  FlutterPlatformPlugin* plugin = [self createPlugin];

  FlutterMethodCall* setCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                        arguments:@{@"text" : @"hello ios"}];
  [plugin handleMethodCall:setCall
                    result:^(id _Nullable result){
                    }];

  FlutterMethodCall* hasTextCall =
      [FlutterMethodCall methodCallWithMethodName:@"Clipboard.hasStrings" arguments:@"text/plain"];
  __block NSDictionary* hasTextResult = nil;
  [plugin handleMethodCall:hasTextCall
                    result:^(id _Nullable result) {
                      hasTextResult = result;
                    }];
  XCTAssertEqualObjects(hasTextResult[@"value"], @YES);

  FlutterMethodCall* getCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                 arguments:@"text/plain"];
  __block NSDictionary* getResult = nil;
  [plugin handleMethodCall:getCall
                    result:^(id _Nullable result) {
                      getResult = result;
                    }];
  XCTAssertNotNil(getResult);
  XCTAssertEqualObjects(getResult[@"text"], @"hello ios");
}

- (void)testClipboardRichDataWithTextPreservesBoth {
  FlutterPlatformPlugin* plugin = [self createPlugin];

  const uint8_t kRawPng[] = {0x89, 0x50, 0x4E, 0x47};
  NSData* expectedPngData = [NSData dataWithBytes:kRawPng length:sizeof(kRawPng)];
  NSArray<NSNumber*>* pngBytes = @[ @0x89, @0x50, @0x4E, @0x47 ];
  FlutterMethodCall* setCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.setData"
                                                                 arguments:@{
                                                                   @"data" : pngBytes,
                                                                   @"format" : @"image/png",
                                                                   @"text" : @"image caption",
                                                                 }];
  [plugin handleMethodCall:setCall
                    result:^(id _Nullable result){
                    }];

  FlutterMethodCall* getPngCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                    arguments:@"image/png"];
  __block NSDictionary* pngResult = nil;
  [plugin handleMethodCall:getPngCall
                    result:^(id _Nullable result) {
                      pngResult = result;
                    }];
  XCTAssertEqualObjects(pngResult[@"data"], [expectedPngData base64EncodedStringWithOptions:0]);

  FlutterMethodCall* getTextCall = [FlutterMethodCall methodCallWithMethodName:@"Clipboard.getData"
                                                                     arguments:@"text/plain"];
  __block NSDictionary* textResult = nil;
  [plugin handleMethodCall:getTextCall
                    result:^(id _Nullable result) {
                      textResult = result;
                    }];
  XCTAssertEqualObjects(textResult[@"text"], @"image caption");
}

@end
