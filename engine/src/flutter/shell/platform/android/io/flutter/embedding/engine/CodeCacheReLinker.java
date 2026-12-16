// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine;

import android.content.Context;
import androidx.annotation.NonNull;
import androidx.annotation.VisibleForTesting;
import com.getkeepsafe.relinker.ReLinker;
import com.getkeepsafe.relinker.ReLinkerInstance;
import java.io.File;

/**
 * {@link ReLinkerInstance} subclass extracting fallback native libraries into {@link
 * Context#getCodeCacheDir()} instead of {@code app_lib}.
 *
 * <p>Android Auto Backup and device-to-device transfer exclude {@code code_cache}, and Android
 * clears {@code code_cache} on app and OS upgrades.
 */
final class CodeCacheReLinker extends ReLinkerInstance {
  @VisibleForTesting static final String WORKAROUND_LIB_DIR_NAME = "flutter_lib";

  CodeCacheReLinker() {
    super();
  }

  @VisibleForTesting
  CodeCacheReLinker(
      @NonNull ReLinker.LibraryLoader libraryLoader,
      @NonNull ReLinker.LibraryInstaller libraryInstaller) {
    super(libraryLoader, libraryInstaller);
  }

  @Override
  protected File getWorkaroundLibDir(@NonNull Context context) {
    File codeCacheDir = context.getCodeCacheDir();
    if (codeCacheDir != null) {
      File workaroundDir = new File(codeCacheDir, WORKAROUND_LIB_DIR_NAME);
      if (workaroundDir.isDirectory() || workaroundDir.mkdirs() || workaroundDir.isDirectory()) {
        return workaroundDir;
      }
    }
    return super.getWorkaroundLibDir(context);
  }
}
