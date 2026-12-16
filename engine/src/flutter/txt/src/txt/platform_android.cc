// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "txt/platform_android.h"

#include <mutex>
#include <utility>

#include "flutter/fml/logging.h"
#include "txt/platform.h"

#if defined(SK_FONTMGR_ANDROID_AVAILABLE)
#include "third_party/skia/include/ports/SkFontMgr_android.h"
#include "third_party/skia/include/ports/SkFontScanner_FreeType.h"
#endif

#if defined(SK_FONTMGR_FREETYPE_EMPTY_AVAILABLE)
#include "third_party/skia/include/ports/SkFontMgr_empty.h"
#endif

namespace txt {

namespace {

struct UpdatedSystemFontsState {
  std::mutex mutex;
  std::string xml_path;
  bool default_manager_created = false;
};

UpdatedSystemFontsState& State() {
  static UpdatedSystemFontsState* state = new UpdatedSystemFontsState();
  return *state;
}

// Reading the path and marking the default manager as created happen under one
// lock, so a concurrent SetUpdatedSystemFontsXml() either wins or warns
std::string ReadUpdatedSystemFontsXml(bool for_default_manager) {
  UpdatedSystemFontsState& state = State();
  std::lock_guard<std::mutex> lock(state.mutex);
  state.default_manager_created |= for_default_manager;
  return state.xml_path;
}

sk_sp<SkFontMgr> MakeFontManager(const std::string& updated_fonts_xml) {
#if defined(SK_FONTMGR_ANDROID_AVAILABLE)
  if (!updated_fonts_xml.empty()) {
    // The XML is a full copy of the system config with absolute font paths, so
    // it replaces /system/etc/fonts.xml and needs no base path
    SkFontMgr_Android_CustomFonts custom = {
        .fSystemFontUse = SkFontMgr_Android_CustomFonts::kOnlyCustom,
        .fBasePath = "",
        .fFontsXml = updated_fonts_xml.c_str(),
        .fFallbackFontsXml = nullptr,
        .fIsolated = false,
    };
    sk_sp<SkFontMgr> mgr =
        SkFontMgr_New_Android(&custom, SkFontScanner_Make_FreeType());
    // A missing, unreadable, or unparsable XML yields no named families; never
    // ship an empty manager in place of the system one
    if (mgr->countFamilies() > 0) {
      return mgr;
    }
    FML_LOG(WARNING) << "No font families in " << updated_fonts_xml
                     << ", using system fonts";
  }
  return SkFontMgr_New_Android(nullptr, SkFontScanner_Make_FreeType());
#elif defined(SK_FONTMGR_FREETYPE_EMPTY_AVAILABLE)
  return SkFontMgr_New_Custom_Empty();
#else
  return SkFontMgr::RefEmpty();
#endif
}

}  // namespace

void SetUpdatedSystemFontsXml(std::string path) {
  UpdatedSystemFontsState& state = State();
  std::lock_guard<std::mutex> lock(state.mutex);
  if (state.default_manager_created && !path.empty()) {
    FML_LOG(WARNING) << "Ignoring updated system fonts XML " << path
                     << ": the default font manager already exists";
  }
  state.xml_path = std::move(path);
}

sk_sp<SkFontMgr> MakeAndroidFontManager() {
  return MakeFontManager(
      ReadUpdatedSystemFontsXml(/*for_default_manager=*/false));
}

std::vector<std::string> GetDefaultFontFamilies() {
  return {"sans-serif"};
}

sk_sp<SkFontMgr> GetDefaultFontManager(uint32_t font_initialization_data) {
  static sk_sp<SkFontMgr> mgr =
      MakeFontManager(ReadUpdatedSystemFontsXml(/*for_default_manager=*/true));
  return mgr;
}

}  // namespace txt
