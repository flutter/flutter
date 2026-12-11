// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <dwrite.h>
#include <windows.h>
#include <wrl/client.h>

#include <memory>
#include <type_traits>

#include "flutter/testing/testing.h"
#include "gtest/gtest.h"
#include "third_party/skia/include/core/SkCanvas.h"
#include "third_party/skia/include/core/SkFont.h"
#include "third_party/skia/include/core/SkFontMgr.h"
#include "third_party/skia/include/core/SkPixmap.h"
#include "third_party/skia/include/core/SkSurface.h"
#include "third_party/skia/include/core/SkTypeface.h"
#include "txt/platform.h"

namespace txt {
namespace testing {
namespace {

using Microsoft::WRL::ComPtr;

struct ModuleDeleter {
  void operator()(HMODULE module) const { FreeLibrary(module); }
};
using UniqueModule =
    std::unique_ptr<std::remove_pointer_t<HMODULE>, ModuleDeleter>;

// Older SDKs do not declare IDWriteFontFace7, so its IID is spelled out.
constexpr GUID kIID_IDWriteFontFace7 = {
    0x3945b85b,
    0xbc95,
    0x40f7,
    {0xb7, 0x2c, 0x8b, 0x73, 0xbf, 0xc7, 0xe1, 0x3b}};

// Skia draws COLRv1 glyphs with IDWriteFontFace7::CreatePaintReader, which
// only newer Windows 11 releases of DirectWrite implement.
bool SystemDirectWriteSupportsColrV1() {
  UniqueModule dwrite(
      LoadLibraryExW(L"dwrite.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32));
  if (!dwrite) {
    return false;
  }
  using DWriteCreateFactoryProc = decltype(DWriteCreateFactory)*;
  auto create_factory = reinterpret_cast<DWriteCreateFactoryProc>(
      GetProcAddress(dwrite.get(), "DWriteCreateFactory"));
  ComPtr<IDWriteFactory> factory;
  if (!create_factory ||
      FAILED(create_factory(DWRITE_FACTORY_TYPE_SHARED,
                            __uuidof(IDWriteFactory), &factory))) {
    return false;
  }
  ComPtr<IDWriteFontCollection> collection;
  ComPtr<IDWriteFontFamily> family;
  ComPtr<IDWriteFont> font;
  ComPtr<IDWriteFontFace> face;
  if (FAILED(factory->GetSystemFontCollection(&collection)) ||
      FAILED(collection->GetFontFamily(0, &family)) ||
      FAILED(family->GetFont(0, &font)) ||
      FAILED(font->CreateFontFace(&face))) {
    return false;
  }
  ComPtr<IUnknown> face7;
  return SUCCEEDED(face->QueryInterface(kIID_IDWriteFontFace7, &face7));
}

bool HasColoredPixel(const SkPixmap& pixmap) {
  for (int y = 0; y < pixmap.height(); y++) {
    for (int x = 0; x < pixmap.width(); x++) {
      SkColor color = pixmap.getColor(x, y);
      if (SkColorGetR(color) != SkColorGetG(color) ||
          SkColorGetG(color) != SkColorGetB(color)) {
        return true;
      }
    }
  }
  return false;
}

}  // namespace

// Skia compiles its DirectWrite COLRv1 renderer only when the Windows SDK
// declares IDWritePaintReader behind NTDDI_WIN11_ZN (Windows SDK 10.0.26100).
// With an older SDK, COLRv1 fonts such as Noto Color Emoji draw blank.
TEST(PlatformWindowsTests, WindowsSdkDeclaresColrV1Api) {
#if defined(NTDDI_WIN11_ZN)
  SUCCEED();
#else
  FAIL() << "The Windows SDK is too old for Skia's COLRv1 support.";
#endif
}

TEST(PlatformWindowsTests, DrawsColrV1Glyph) {
  if (!SystemDirectWriteSupportsColrV1()) {
    GTEST_SKIP() << "DirectWrite on this Windows version has no COLRv1 API.";
  }
  sk_sp<SkData> data =
      flutter::testing::OpenFixtureAsSkData("test_glyphs-glyf_colr_1.ttf");
  ASSERT_NE(data, nullptr);
  sk_sp<SkTypeface> typeface = GetDefaultFontManager()->makeFromData(data);
  ASSERT_NE(typeface, nullptr);

  SkFont font(typeface, 64);
  // A glyph filled with a colored gradient. Without COLRv1 support Skia falls
  // back to the monochrome outline, which has no colored pixels.
  const SkGlyphID glyph = font.unicharToGlyph(0xf0100);
  ASSERT_NE(glyph, 0);

  sk_sp<SkSurface> surface =
      SkSurfaces::Raster(SkImageInfo::MakeN32Premul(96, 96));
  ASSERT_NE(surface, nullptr);
  SkCanvas* canvas = surface->getCanvas();
  canvas->clear(SK_ColorWHITE);
  canvas->drawSimpleText(&glyph, sizeof(glyph), SkTextEncoding::kGlyphID, 16,
                         80, font, SkPaint());

  SkPixmap pixmap;
  ASSERT_TRUE(surface->peekPixels(&pixmap));
  EXPECT_TRUE(HasColoredPixel(pixmap));
}

}  // namespace testing
}  // namespace txt
