// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import <Cocoa/Cocoa.h>
#import <Metal/Metal.h>

#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterSurface.h"
#import "flutter/shell/platform/darwin/macos/framework/Source/FlutterSurfaceManager.h"

#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#include "flutter/testing/testing.h"
#include "gtest/gtest.h"

FLUTTER_ASSERT_ARC

@interface TestView : NSView <FlutterSurfaceManagerDelegate>

@property(readwrite, nonatomic) CGSize presentedFrameSize;
@property(readwrite, nonatomic) BOOL didPresentEmptyFrame;
- (nonnull instancetype)init;

@end

@implementation TestView

- (instancetype)init {
  self = [super initWithFrame:NSZeroRect];
  if (self) {
    [self setWantsLayer:YES];
    self.layer.contentsScale = 2.0;
  }
  return self;
}

- (void)onPresent:(CGSize)frameSize
        withBlock:(nonnull dispatch_block_t)block
            delay:(NSTimeInterval)delay {
  self.presentedFrameSize = frameSize;
  block();
}

- (void)onPresentEmptyFrameWithBlock:(nonnull dispatch_block_t)block delay:(NSTimeInterval)delay {
  self.didPresentEmptyFrame = YES;
  block();
}

@end

namespace flutter::testing {

static FlutterSurfaceManager* CreateSurfaceManager(TestView* testView, BOOL enableWideGamut = NO) {
  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  id<MTLCommandQueue> commandQueue = [device newCommandQueue];
  CALayer* layer = reinterpret_cast<CALayer*>(testView.layer);
  return [[FlutterSurfaceManager alloc] initWithDevice:device
                                          commandQueue:commandQueue
                                                 layer:layer
                                              delegate:testView
                                             wideGamut:enableWideGamut];
}

static FlutterSurfacePresentInfo* CreatePresentInfo(
    FlutterSurface* surface,
    CGPoint offset = CGPointZero,
    size_t index = 0,
    const std::vector<FlutterRect>& paintRegion = {}) {
  FlutterSurfacePresentInfo* res = [[FlutterSurfacePresentInfo alloc] init];
  res.surface = surface;
  res.offset = offset;
  res.zIndex = index;
  res.paintRegion = paintRegion;
  return res;
}

TEST(FlutterSurfaceManager, MetalTextureSizeMatchesSurfaceSize) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  // Get back buffer, lookup should work for borrowed surfaces util present.
  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture = surface.asFlutterMetalTexture;
  id<MTLTexture> metalTexture = (__bridge id)texture.texture;
  EXPECT_EQ(metalTexture.width, 100ul);
  EXPECT_EQ(metalTexture.height, 50ul);
  texture.destruction_callback(texture.user_data);
}

TEST(FlutterSurfaceManager, TestSurfaceLookupFromTexture) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  // Get back buffer, lookup should work for borrowed surfaces util present.
  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];

  // SurfaceManager should keep texture alive while borrowed.
  auto texture = surface.asFlutterMetalTexture;
  texture.destruction_callback(texture.user_data);

  FlutterMetalTexture dummyTexture{.texture_id = 1, .texture = nullptr, .user_data = nullptr};
  auto surface1 = [FlutterSurface fromFlutterMetalTexture:&dummyTexture];
  EXPECT_EQ(surface1, nil);

  auto surface2 = [FlutterSurface fromFlutterMetalTexture:&texture];
  EXPECT_EQ(surface2, surface);
}

TEST(FlutterSurfaceManager, BackBufferCacheDoesNotLeak) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);
  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);

  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];

  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);

  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(110, 110)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface2) ] atTime:0 notify:nil];

  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);

  auto surface3 = [surfaceManager surfaceForSize:CGSizeMake(120, 120)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface3) ] atTime:0 notify:nil];

  // Cache should be cleaned during present and only contain the last visible
  // surface(s).
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);
  auto surfaceFromCache = [surfaceManager surfaceForSize:CGSizeMake(110, 110)];
  EXPECT_EQ(surfaceFromCache, surface2);

  // Submit empty surfaces until the one in cache gets to age >= kSurfaceEvictionAge, in which case
  // it should be removed.

  for (int i = 0; i < 30 /* kSurfaceEvictionAge */; ++i) {
    [surfaceManager presentSurfaces:@[] atTime:0 notify:nil];
    EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);
  }

  [surfaceManager presentSurfaces:@[] atTime:0 notify:nil];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);
}

TEST(FlutterSurfaceManager, SurfacesAreRecycled) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  EXPECT_EQ(surfaceManager.frontSurfaces.count, 0ul);

  // Get first surface and present it.

  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  EXPECT_TRUE(CGSizeEqualToSize(surface1.size, CGSizeMake(100, 100)));

  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);
  EXPECT_EQ(surfaceManager.frontSurfaces.count, 0ul);

  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];

  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);
  EXPECT_EQ(surfaceManager.frontSurfaces.count, 1ul);
  EXPECT_EQ(testView.layer.sublayers.count, 1ul);

  // Get second surface and present it.

  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  EXPECT_TRUE(CGSizeEqualToSize(surface2.size, CGSizeMake(100, 100)));

  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);

  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface2) ] atTime:0 notify:nil];

  // Check that current front surface returns to cache.
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);
  EXPECT_EQ(surfaceManager.frontSurfaces.count, 1ul);
  EXPECT_EQ(testView.layer.sublayers.count, 1ull);

  // Check that surface is properly reused.
  auto surface3 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  EXPECT_EQ(surface3, surface1);
}

TEST(FlutterSurfaceManager, BackingStoreCacheSurfaceStuckInUse) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];

  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];
  // Pretend that compositor is holding on to the surface. The surface will be kept
  // in cache until the age of kSurfaceEvictionAge is reached, and then evicted.
  surface1.isInUseOverride = YES;

  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface2) ] atTime:0 notify:nil];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);

  for (int i = 0; i < 30 /* kSurfaceEvictionAge */ - 1; ++i) {
    auto surface3 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
    [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface3) ] atTime:0 notify:nil];
    EXPECT_EQ(surfaceManager.backBufferCache.count, 2ul);
  }

  auto surface4 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface4) ] atTime:0 notify:nil];
  // Surface in use should bet old enough at this point to be evicted.
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);
}

// Regression test for https://github.com/flutter/flutter/issues/185394.
//
// The cache is meant to hold surfaces of a single size (the last requested
// one), but returnSurfaces: appended the previous front surfaces without
// checking their size. A size flip-flop (A -> B -> A) while the previous A
// surface is still held by the window server therefore left a mixed-size
// cache, and the next request for A got the B surface. Impeller then wrapped a
// Metal texture whose real size disagreed with the descriptor, the texture
// invalidated itself, the color attachment was dropped, and the raster thread
// crashed in impeller::Canvas::SetupRenderPass.
TEST(FlutterSurfaceManager, BackBufferCacheNeverReturnsSurfaceOfDifferentSize) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  const CGSize sizeA = CGSizeMake(100, 100);
  const CGSize sizeB = CGSizeMake(50, 50);

  // Frame 1 at A.
  auto surfaceA1 = [surfaceManager surfaceForSize:sizeA];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surfaceA1) ] atTime:0 notify:nil];

  // Frame 2 at B: A1 returns to the cache.
  auto surfaceB1 = [surfaceManager surfaceForSize:sizeB];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surfaceB1) ] atTime:0 notify:nil];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);

  // The window server is still displaying A1, so it cannot be recycled yet.
  surfaceA1.isInUseOverride = YES;

  // Frame 3 at A: cache head is A1 (size matches, no purge), A1 is busy, so a
  // fresh A surface is created and A1 stays cached.
  auto surfaceA2 = [surfaceManager surfaceForSize:sizeA];
  EXPECT_NE(surfaceA2, surfaceA1);
  EXPECT_TRUE(CGSizeEqualToSize(surfaceA2.size, sizeA));
  // Presenting A2 returns B1, whose size differs from the cached A1. The cache
  // must drop it rather than hold two sizes.
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surfaceA2) ] atTime:0 notify:nil];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);

  surfaceA1.isInUseOverride = NO;

  // Frame 4 at A must never receive the B surface.
  auto surfaceA3 = [surfaceManager surfaceForSize:sizeA];
  EXPECT_TRUE(CGSizeEqualToSize(surfaceA3.size, sizeA))
      << "cache returned " << surfaceA3.size.width << "x" << surfaceA3.size.height << " for a "
      << sizeA.width << "x" << sizeA.height << " request";
  EXPECT_NE(surfaceA3, surfaceB1);

  // Every surface the cache hands out must match the request, whatever is cached.
  auto surfaceB2 = [surfaceManager surfaceForSize:sizeB];
  EXPECT_TRUE(CGSizeEqualToSize(surfaceB2.size, sizeB));
}

inline bool operator==(const CGRect& lhs, const CGRect& rhs) {
  return CGRectEqualToRect(lhs, rhs);
}

TEST(FlutterSurfaceManager, LayerManagement) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  EXPECT_EQ(testView.layer.sublayers.count, 0ul);

  auto surface1_1 = [surfaceManager surfaceForSize:CGSizeMake(50, 30)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1_1, CGPointMake(20, 10)) ]
                           atTime:0
                           notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 1ul);
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(70, 40)));

  auto surface2_1 = [surfaceManager surfaceForSize:CGSizeMake(50, 30)];
  auto surface2_2 = [surfaceManager surfaceForSize:CGSizeMake(20, 20)];
  [surfaceManager presentSurfaces:@[
    CreatePresentInfo(surface2_1, CGPointMake(20, 10), 1),
    CreatePresentInfo(surface2_2, CGPointMake(40, 50), 2,
                      {
                          FlutterRect{0, 0, 20, 20},
                          FlutterRect{40, 0, 60, 20},
                      })
  ]
                           atTime:0
                           notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 2ul);
  EXPECT_EQ(testView.layer.sublayers[0].zPosition, 1.0);
  EXPECT_EQ(testView.layer.sublayers[1].zPosition, 2.0);
  CALayer* firstOverlaySublayer;
  {
    NSArray<CALayer*>* sublayers = testView.layer.sublayers[1].sublayers;
    EXPECT_EQ(sublayers.count, 2ul);
    EXPECT_TRUE(CGRectEqualToRect(sublayers[0].frame, CGRectMake(0, 0, 10, 10)));
    EXPECT_TRUE(CGRectEqualToRect(sublayers[1].frame, CGRectMake(20, 0, 10, 10)));
    EXPECT_TRUE(CGRectEqualToRect(sublayers[0].contentsRect, CGRectMake(0, 0, 1, 1)));
    EXPECT_TRUE(CGRectEqualToRect(sublayers[1].contentsRect, CGRectMake(2, 0, 1, 1)));
    EXPECT_EQ(sublayers[0].contents, sublayers[1].contents);
    firstOverlaySublayer = sublayers[0];
  }
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(70, 70)));

  // Check second overlay sublayer is removed while first is reused and updated
  [surfaceManager presentSurfaces:@[
    CreatePresentInfo(surface2_1, CGPointMake(20, 10), 1),
    CreatePresentInfo(surface2_2, CGPointMake(40, 50), 2,
                      {
                          FlutterRect{0, 10, 20, 20},
                      })
  ]
                           atTime:0
                           notify:nil];
  EXPECT_EQ(testView.layer.sublayers.count, 2ul);
  {
    NSArray<CALayer*>* sublayers = testView.layer.sublayers[1].sublayers;
    EXPECT_EQ(sublayers.count, 1ul);
    EXPECT_EQ(sublayers[0], firstOverlaySublayer);
    EXPECT_TRUE(CGRectEqualToRect(sublayers[0].frame, CGRectMake(0, 5, 10, 5)));
  }

  // Check that second overlay sublayer is added back while first is reused and updated
  [surfaceManager presentSurfaces:@[
    CreatePresentInfo(surface2_1, CGPointMake(20, 10), 1),
    CreatePresentInfo(surface2_2, CGPointMake(40, 50), 2,
                      {
                          FlutterRect{0, 0, 20, 20},
                          FlutterRect{40, 0, 60, 20},
                      })
  ]
                           atTime:0
                           notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 2ul);
  {
    NSArray<CALayer*>* sublayers = testView.layer.sublayers[1].sublayers;
    EXPECT_EQ(sublayers.count, 2ul);
    EXPECT_EQ(sublayers[0], firstOverlaySublayer);
    EXPECT_TRUE(CGRectEqualToRect(sublayers[0].frame, CGRectMake(0, 0, 10, 10)));
    EXPECT_TRUE(CGRectEqualToRect(sublayers[1].frame, CGRectMake(20, 0, 10, 10)));
    EXPECT_EQ(sublayers[0].contents, sublayers[1].contents);
  }

  auto surface3_1 = [surfaceManager surfaceForSize:CGSizeMake(50, 30)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface3_1, CGPointMake(20, 10)) ]
                           atTime:0
                           notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 1ul);
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(70, 40)));

  // Check removal of all surfaces.
  [surfaceManager presentSurfaces:@[] atTime:0 notify:nil];
  EXPECT_EQ(testView.layer.sublayers.count, 0ul);
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(0, 0)));
}

// Regression test for https://github.com/flutter/flutter/issues/190075: a frame size of zero never
// matches the size the platform thread waits for during a window resize.
TEST(FlutterSurfaceManager, PresentingEmptyFrameReportsNoFrameSize) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface) ] atTime:0 notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 1ul);
  EXPECT_FALSE(testView.didPresentEmptyFrame);
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(100, 50)));

  [surfaceManager presentEmptyFrameAtTime:0 notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 0ul);
  EXPECT_TRUE(testView.didPresentEmptyFrame);
  // The last committed frame size is left unchanged.
  EXPECT_TRUE(CGSizeEqualToSize(testView.presentedFrameSize, CGSizeMake(100, 50)));
}

TEST(FlutterSurfaceManager, WideGamutSurfaceHasCorrectPixelFormat) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture = surface.asFlutterMetalTexture;
  id<MTLTexture> metalTexture = (__bridge id)texture.texture;
  EXPECT_EQ(metalTexture.pixelFormat, MTLPixelFormatBGRA10_XR);
  texture.destruction_callback(texture.user_data);
}

TEST(FlutterSurfaceManager, StandardGamutSurfaceHasCorrectPixelFormat) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/NO);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture = surface.asFlutterMetalTexture;
  id<MTLTexture> metalTexture = (__bridge id)texture.texture;
  EXPECT_EQ(metalTexture.pixelFormat, MTLPixelFormatBGRA8Unorm);
  texture.destruction_callback(texture.user_data);
}

TEST(FlutterSurfaceManager, WideGamutLayerWorksWithoutExplicitContentsFormat) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(50, 30)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface, CGPointMake(0, 0)) ]
                           atTime:0
                           notify:nil];

  EXPECT_EQ(testView.layer.sublayers.count, 1ul);
  EXPECT_NE(testView.layer.sublayers[0].contents, nil);
}

TEST(FlutterSurfaceManager, WideGamutIOSurfaceHasCorrectColorSpace) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  CFTypeRef colorSpace = IOSurfaceCopyValue(ioSurface, kIOSurfaceColorSpace);
  if (colorSpace == nullptr) {
    GTEST_FAIL() << "IOSurfaceCopyValue returned nullptr for kIOSurfaceColorSpace";
    return;
  }
  EXPECT_TRUE(CFEqual(colorSpace, kCGColorSpaceExtendedSRGB));
  CFRelease(colorSpace);
}

TEST(FlutterSurfaceManager, StandardGamutIOSurfaceHasCorrectColorSpace) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/NO);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  CFTypeRef colorSpace = IOSurfaceCopyValue(ioSurface, kIOSurfaceColorSpace);
  if (colorSpace == nullptr) {
    GTEST_FAIL() << "IOSurfaceCopyValue returned nullptr for kIOSurfaceColorSpace";
    return;
  }
  EXPECT_TRUE(CFEqual(colorSpace, kCGColorSpaceSRGB));
  CFRelease(colorSpace);
}

TEST(FlutterSurfaceManager, WideGamutIOSurfaceHasCorrectPixelFormat) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  uint32_t pixelFormat = (uint32_t)IOSurfaceGetPixelFormat(ioSurface);
  EXPECT_EQ(pixelFormat, (uint32_t)kCVPixelFormatType_40ARGBLEWideGamut);
}

TEST(FlutterSurfaceManager, StandardGamutIOSurfaceHasCorrectPixelFormat) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/NO);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  uint32_t pixelFormat = (uint32_t)IOSurfaceGetPixelFormat(ioSurface);
  EXPECT_EQ(pixelFormat, (uint32_t)kCVPixelFormatType_32BGRA);
}

TEST(FlutterSurfaceManager, WideGamutIOSurfaceHasCorrectBytesPerElement) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  size_t bytesPerElement = IOSurfaceGetBytesPerElement(ioSurface);
  EXPECT_EQ(bytesPerElement, 8ul);
}

TEST(FlutterSurfaceManager, StandardGamutIOSurfaceHasCorrectBytesPerElement) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/NO);

  auto surface = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  IOSurfaceRef ioSurface = surface.ioSurface;
  size_t bytesPerElement = IOSurfaceGetBytesPerElement(ioSurface);
  EXPECT_EQ(bytesPerElement, 4ul);
}

TEST(FlutterSurfaceManager, SurfaceCacheDoesNotMixGamutModes) {
  TestView* testView = [[TestView alloc] init];
  // Create a wide gamut surface manager.
  FlutterSurfaceManager* wideManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  auto wideSurface = [wideManager surfaceForSize:CGSizeMake(100, 100)];
  auto wideTexture = wideSurface.asFlutterMetalTexture;
  id<MTLTexture> wideMetalTexture = (__bridge id)wideTexture.texture;
  EXPECT_EQ(wideMetalTexture.pixelFormat, MTLPixelFormatBGRA10_XR);

  // Present and get it cached.
  [wideManager presentSurfaces:@[ CreatePresentInfo(wideSurface) ] atTime:0 notify:nil];
  wideTexture.destruction_callback(wideTexture.user_data);

  // Request same size again - should get a recycled wide gamut surface.
  auto recycledSurface = [wideManager surfaceForSize:CGSizeMake(100, 100)];
  auto recycledTexture = recycledSurface.asFlutterMetalTexture;
  id<MTLTexture> recycledMetalTexture = (__bridge id)recycledTexture.texture;
  EXPECT_EQ(recycledMetalTexture.pixelFormat, MTLPixelFormatBGRA10_XR);
  recycledTexture.destruction_callback(recycledTexture.user_data);
}

TEST(FlutterSurfaceManager, DynamicSwitchFromStandardToWideGamut) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/NO);

  // Start with standard gamut surface.
  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture1 = surface1.asFlutterMetalTexture;
  id<MTLTexture> metalTexture1 = (__bridge id)texture1.texture;
  EXPECT_EQ(metalTexture1.pixelFormat, MTLPixelFormatBGRA8Unorm);
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];
  texture1.destruction_callback(texture1.user_data);

  // Switch to wide gamut.
  [surfaceManager setEnableWideGamut:YES];

  // Verify cache was flushed.
  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);

  // New surface should be wide gamut.
  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture2 = surface2.asFlutterMetalTexture;
  id<MTLTexture> metalTexture2 = (__bridge id)texture2.texture;
  EXPECT_EQ(metalTexture2.pixelFormat, MTLPixelFormatBGRA10_XR);
  texture2.destruction_callback(texture2.user_data);
}

TEST(FlutterSurfaceManager, DynamicSwitchFromWideToStandardGamut) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  // Start with wide gamut surface.
  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture1 = surface1.asFlutterMetalTexture;
  id<MTLTexture> metalTexture1 = (__bridge id)texture1.texture;
  EXPECT_EQ(metalTexture1.pixelFormat, MTLPixelFormatBGRA10_XR);
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];
  texture1.destruction_callback(texture1.user_data);

  // Switch to standard gamut.
  [surfaceManager setEnableWideGamut:NO];

  // Verify cache was flushed.
  EXPECT_EQ(surfaceManager.backBufferCache.count, 0ul);

  // New surface should be standard gamut.
  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(100, 50)];
  auto texture2 = surface2.asFlutterMetalTexture;
  id<MTLTexture> metalTexture2 = (__bridge id)texture2.texture;
  EXPECT_EQ(metalTexture2.pixelFormat, MTLPixelFormatBGRA8Unorm);
  texture2.destruction_callback(texture2.user_data);
}

TEST(FlutterSurfaceManager, DynamicSwitchNoOpWhenSameValue) {
  TestView* testView = [[TestView alloc] init];
  FlutterSurfaceManager* surfaceManager = CreateSurfaceManager(testView, /*enableWideGamut=*/YES);

  // Cache a surface.
  auto surface1 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface1) ] atTime:0 notify:nil];

  auto surface2 = [surfaceManager surfaceForSize:CGSizeMake(100, 100)];
  [surfaceManager presentSurfaces:@[ CreatePresentInfo(surface2) ] atTime:0 notify:nil];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);

  // Set same value — cache should not be flushed.
  [surfaceManager setEnableWideGamut:YES];
  EXPECT_EQ(surfaceManager.backBufferCache.count, 1ul);
}

}  // namespace flutter::testing
