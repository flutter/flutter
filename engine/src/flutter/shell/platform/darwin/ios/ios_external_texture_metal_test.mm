// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>
#import <XCTest/XCTest.h>

#include <memory>

#include "flutter/fml/message_loop.h"
#include "flutter/fml/platform/darwin/cf_utils.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/graphics/FlutterDarwinExternalTextureMetal.h"
#import "flutter/shell/platform/darwin/ios/ios_external_texture_metal.h"

FLUTTER_ASSERT_ARC

namespace {

fml::CFRef<CVPixelBufferRef> CreateIOSurfaceBackedPixelBuffer() {
  NSDictionary* attributes = @{
    (id)kCVPixelBufferIOSurfacePropertiesKey : @{},
    (id)kCVPixelBufferMetalCompatibilityKey : @YES,
  };
  CVPixelBufferRef pixelBuffer = nullptr;
  CVPixelBufferCreate(kCFAllocatorDefault, 64, 64, kCVPixelFormatType_32BGRA,
                      (__bridge CFDictionaryRef)attributes, &pixelBuffer);
  return fml::CFRef<CVPixelBufferRef>(pixelBuffer);
}

}  // namespace

@interface IOSExternalTextureMetalTestTexture : NSObject <FlutterTexture>
@end

@implementation IOSExternalTextureMetalTestTexture
- (CVPixelBufferRef _Nullable)copyPixelBuffer {
  return nullptr;
}
@end

@interface IOSExternalTextureMetalTest : XCTestCase
@end

@implementation IOSExternalTextureMetalTest

- (void)testDestroyedTextureReleasesTheSurfacesOfItsLastFrames {
  fml::MessageLoop::EnsureInitializedForCurrentThread();

  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  XCTAssertNotNil(device);
  CVMetalTextureCacheRef cacheRef = nullptr;
  XCTAssertEqual(CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cacheRef),
                 kCVReturnSuccess);
  fml::CFRef<CVMetalTextureCacheRef> cache(cacheRef);

  // A frame of the texture, and a pixel buffer the cache never sees.
  fml::CFRef<CVPixelBufferRef> frame = CreateIOSurfaceBackedPixelBuffer();
  fml::CFRef<CVPixelBufferRef> unsampled = CreateIOSurfaceBackedPixelBuffer();
  XCTAssertTrue(frame && unsampled);
  fml::CFRef<IOSurfaceRef> frameSurface;
  frameSurface.Retain(CVPixelBufferGetIOSurface(frame));
  fml::CFRef<IOSurfaceRef> unsampledSurface;
  unsampledSurface.Retain(CVPixelBufferGetIOSurface(unsampled));

  auto texture =
      std::make_unique<flutter::IOSExternalTextureMetal>([[FlutterDarwinExternalTextureMetal alloc]
          initWithTextureCache:cache
                     textureID:1
                       texture:[[IOSExternalTextureMetalTestTexture alloc] init]
                enableImpeller:YES]);

  // Sample the frame through the cache, as the texture does when it paints.
  @autoreleasepool {
    CVMetalTextureRef metalTexture = nullptr;
    XCTAssertEqual(CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, frame,
                                                             nullptr, MTLPixelFormatBGRA8Unorm, 64,
                                                             64, /*planeIndex=*/0u, &metalTexture),
                   kCVReturnSuccess);
    XCTAssertNotNil(CVMetalTextureGetTexture(metalTexture));
    CVBufferRelease(metalTexture);
  }

  // The producer releases its pixel buffers and the engine destroys the texture, moments after its
  // last frame was drawn.
  frame.Reset();
  unsampled.Reset();
  @autoreleasepool {
    texture.reset();
  }

  // The cache keeps the frame's IOSurface until a flush finds the entry older than the cache's
  // maximum texture age. Nothing else samples through the cache, so only a flush scheduled by the
  // destroyed texture lets the surface go.
  CFIndex unsampledRetainCount = CFGetRetainCount(unsampledSurface);
  CFTypeRef surface = frameSurface;
  NSPredicate* released = [NSPredicate predicateWithBlock:^BOOL(id object, NSDictionary* bindings) {
    return CFGetRetainCount(surface) == unsampledRetainCount;
  }];
  [self waitForExpectations:@[ [[XCTNSPredicateExpectation alloc] initWithPredicate:released
                                                                             object:nil] ]
                    timeout:5.0];
}

@end
