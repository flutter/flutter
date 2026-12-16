// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_TXT_SRC_TXT_PLATFORM_ANDROID_H_
#define FLUTTER_TXT_SRC_TXT_PLATFORM_ANDROID_H_

#include <string>

#include "third_party/skia/include/core/SkFontMgr.h"

namespace txt {

// Records the path to a copy of /system/etc/fonts.xml whose font entries are
// absolute paths, some pointing at updated fonts under /data/fonts. Only takes
// effect before GetDefaultFontManager() builds the process-wide manager
void SetUpdatedSystemFontsXml(std::string path);

// Creates a fresh Android font manager from the path set by
// SetUpdatedSystemFontsXml() instead of /system/etc/fonts.xml; falls back to
// the system config when the path is unset or yields no named families
sk_sp<SkFontMgr> MakeAndroidFontManager();

}  // namespace txt

#endif  // FLUTTER_TXT_SRC_TXT_PLATFORM_ANDROID_H_
