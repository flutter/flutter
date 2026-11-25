// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "txt/platform_android.h"

#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <initializer_list>
#include <memory>
#include <string>
#include <system_error>
#include <utility>
#include <vector>

#include "flutter/runtime/test_font_data.h"
#include "gtest/gtest.h"
#include "third_party/skia/include/core/SkFontStyle.h"
#include "third_party/skia/include/core/SkStream.h"
#include "third_party/skia/include/core/SkTypeface.h"

namespace txt {
namespace testing {

namespace {

class ScopedUpdatedFontsXmlReset {
 public:
  explicit ScopedUpdatedFontsXmlReset(std::string path = "") {
    SetUpdatedSystemFontsXml(std::move(path));
  }
  ~ScopedUpdatedFontsXmlReset() { SetUpdatedSystemFontsXml(""); }
  ScopedUpdatedFontsXmlReset(const ScopedUpdatedFontsXmlReset&) = delete;
  ScopedUpdatedFontsXmlReset& operator=(const ScopedUpdatedFontsXmlReset&) =
      delete;
};

class ScopedTempDir {
 public:
  ScopedTempDir() {
    std::string tmpl =
        (std::filesystem::temp_directory_path() / "txt_android_fonts_XXXXXX")
            .string();
    if (char* dir = ::mkdtemp(tmpl.data())) {
      path_ = dir;
    }
  }
  ~ScopedTempDir() {
    if (!path_.empty()) {
      std::error_code ec;
      std::filesystem::remove_all(path_, ec);
    }
  }
  ScopedTempDir(const ScopedTempDir&) = delete;
  ScopedTempDir& operator=(const ScopedTempDir&) = delete;

  const std::filesystem::path& path() const { return path_; }

 private:
  std::filesystem::path path_;
};

// Writes contents to path, truncating any existing file, and returns true on
// success
bool WriteBinaryFile(const std::filesystem::path& path,
                     const std::string& contents) {
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  out.write(contents.data(), static_cast<std::streamsize>(contents.size()));
  return out.good();
}

// Stages the embedded FlutterTest font into temp_dir as a standalone TTF file
// so SkFontMgr_New_Android can load it from a version-21 XML config on device
std::string StageTestFontFixturePath(const std::filesystem::path& temp_dir) {
  std::vector<sk_sp<SkTypeface>> test_fonts = flutter::GetTestFontData();
  if (test_fonts.empty() || !test_fonts[0]) {
    return "";
  }
  std::unique_ptr<SkStreamAsset> stream = test_fonts[0]->openStream(nullptr);
  if (!stream) {
    return "";
  }
  size_t length = stream->getLength();
  std::string bytes(length, '\0');
  if (stream->read(bytes.data(), length) != length) {
    return "";
  }
  std::filesystem::path staged = temp_dir / "flutter_test.ttf";
  return WriteBinaryFile(staged, bytes) ? staged.string() : "";
}

}  // namespace

// Flutter issue #196723: a missing or unparsable updated fonts XML yields no
// families and must fall back to /system/etc/fonts.xml, not an empty manager
TEST(PlatformAndroidTests, MissingUpdatedXmlFallsBackToSystemFonts) {
  ScopedTempDir temp_dir;
  ASSERT_FALSE(temp_dir.path().empty());
  std::filesystem::path garbage = temp_dir.path() / "garbage.xml";
  ASSERT_TRUE(WriteBinaryFile(garbage, "not a fonts config"));

  for (const std::filesystem::path& xml :
       {temp_dir.path() / "does_not_exist.xml", garbage}) {
    SCOPED_TRACE(xml.string());
    ScopedUpdatedFontsXmlReset reset(xml.string());
    sk_sp<SkFontMgr> mgr = MakeAndroidFontManager();
    ASSERT_NE(mgr, nullptr);
    sk_sp<SkTypeface> sans =
        mgr->matchFamilyStyle("sans-serif", SkFontStyle::Normal());
    ASSERT_NE(sans, nullptr);
    EXPECT_NE(sans->unicharToGlyph('A'), 0);
  }
}

// Flutter issue #196723: the updated XML replaces /system/etc/fonts.xml, so
// its fallback order wins (earlier family first), system fallbacks it omits
// are not consulted, and named families load from the listed absolute paths
TEST(PlatformAndroidTests, UpdatedXmlReplacesSystemConfigInFallbackOrder) {
  constexpr char kSans[] = "/system/fonts/Roboto-Regular.ttf";
  constexpr char kSerif[] = "/system/fonts/NotoSerif-Regular.ttf";
  constexpr SkUnichar kLatinA = 'A';
  constexpr SkUnichar kCjkIdeographWen = 0x6587;
  constexpr SkUnichar kThaiKoKai = 0x0E01;
  ScopedTempDir temp_dir;
  ASSERT_FALSE(temp_dir.path().empty());
  std::string fixture_path = StageTestFontFixturePath(temp_dir.path());
  ASSERT_FALSE(fixture_path.empty());

  ScopedUpdatedFontsXmlReset reset;
  sk_sp<SkFontMgr> system_mgr = MakeAndroidFontManager();
  ASSERT_NE(system_mgr, nullptr);
  sk_sp<SkTypeface> sans = system_mgr->makeFromFile(kSans);
  sk_sp<SkTypeface> serif = system_mgr->makeFromFile(kSerif);
  sk_sp<SkTypeface> fixture = system_mgr->makeFromFile(fixture_path.c_str());
  ASSERT_NE(sans, nullptr);
  ASSERT_NE(serif, nullptr);
  ASSERT_NE(fixture, nullptr);
  // Glyph counts identify which of the three fonts a match returned
  ASSERT_NE(sans->countGlyphs(), serif->countGlyphs());
  ASSERT_NE(sans->countGlyphs(), fixture->countGlyphs());
  ASSERT_NE(serif->countGlyphs(), fixture->countGlyphs());
  ASSERT_NE(serif->unicharToGlyph(kLatinA), 0);
  ASSERT_NE(fixture->unicharToGlyph(kLatinA), 0);
  ASSERT_EQ(serif->unicharToGlyph(kCjkIdeographWen), 0);
  ASSERT_NE(fixture->unicharToGlyph(kCjkIdeographWen), 0);
  for (const sk_sp<SkTypeface>& typeface : {sans, serif, fixture}) {
    ASSERT_EQ(typeface->unicharToGlyph(kThaiKoKai), 0);
  }
  ASSERT_NE(system_mgr->matchFamilyStyleCharacter(
                "sans-serif", SkFontStyle::Normal(), nullptr, 0, kThaiKoKai),
            nullptr);

  std::filesystem::path xml_path = temp_dir.path() / "updated_system_fonts.xml";
  std::string font = "<font weight=\"400\" style=\"normal\">";
  std::string xml = "<familyset version=\"23\">\n<family name=\"sans-serif\">" +
                    font + kSans + "</font></family>\n<family>" + font +
                    kSerif + "</font></family>\n<family>" + font +
                    fixture_path + "</font></family>\n</familyset>\n";
  ASSERT_TRUE(WriteBinaryFile(xml_path, xml));
  SetUpdatedSystemFontsXml(xml_path.string());
  sk_sp<SkFontMgr> mgr = MakeAndroidFontManager();
  ASSERT_NE(mgr, nullptr);

  sk_sp<SkTypeface> named =
      mgr->matchFamilyStyle("sans-serif", SkFontStyle::Normal());
  ASSERT_NE(named, nullptr);
  EXPECT_EQ(named->countGlyphs(), sans->countGlyphs());
  // An unlisted family skips the named sans-serif, which also covers 'A', so
  // the first fallback family in XML order must win
  sk_sp<SkTypeface> shared = mgr->matchFamilyStyleCharacter(
      "unlisted-family", SkFontStyle::Normal(), nullptr, 0, kLatinA);
  ASSERT_NE(shared, nullptr);
  EXPECT_EQ(shared->countGlyphs(), serif->countGlyphs());
  sk_sp<SkTypeface> fixture_only = mgr->matchFamilyStyleCharacter(
      "sans-serif", SkFontStyle::Normal(), nullptr, 0, kCjkIdeographWen);
  ASSERT_NE(fixture_only, nullptr);
  EXPECT_EQ(fixture_only->countGlyphs(), fixture->countGlyphs());
  EXPECT_EQ(mgr->matchFamilyStyleCharacter("sans-serif", SkFontStyle::Normal(),
                                           nullptr, 0, kThaiKoKai),
            nullptr);
}

}  // namespace testing
}  // namespace txt
