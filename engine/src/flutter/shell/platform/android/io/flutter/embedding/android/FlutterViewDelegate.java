// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.android;

import android.app.Activity;
import android.content.Context;
import android.graphics.Rect;
import android.view.Window;
import android.view.WindowInsets;
import androidx.annotation.RequiresApi;
import androidx.annotation.VisibleForTesting;
import io.flutter.Build;
import io.flutter.embedding.engine.renderer.FlutterRenderer;
import io.flutter.util.ViewUtils;
import java.util.Collections;
import java.util.List;

/**
 * Reads the host activity's root insets for {@link FlutterView}.
 *
 * <p>The delegate reports window geometry. {@link FlutterView} combines it with its position when
 * updating the engine's viewport metrics.
 */
public class FlutterViewDelegate {
  /**
   * Returns the root insets for the window of the activity associated with {@code context}.
   *
   * <p>Pass the view's context to select the host activity. Different activities can have different
   * window insets. Returns {@code null} if the context has no associated activity, the activity has
   * no window, or the window's root insets are unavailable.
   */
  @VisibleForTesting
  public WindowInsets getWindowInsets(Context context) {
    Activity activity = ViewUtils.getActivity(context);
    if (activity == null) {
      return null;
    }
    Window window = activity.getWindow();
    if (window == null) {
      return null;
    }
    return window.getDecorView().getRootWindowInsets();
  }

  /** Returns the caption bar bounds in window coordinates, or an empty list if unavailable. */
  @RequiresApi(api = Build.API_LEVELS.API_35)
  public List<Rect> getCaptionBarInsets(Context context) {
    WindowInsets insets = getWindowInsets(context);
    if (insets == null) {
      return Collections.emptyList();
    }
    return insets.getBoundingRects(WindowInsets.Type.captionBar());
  }

  /** Grows the top padding to clear the caption bar for a view at the top of the window. */
  @RequiresApi(api = Build.API_LEVELS.API_35)
  public void growViewportMetricsToCaptionBar(
      Context context, FlutterRenderer.ViewportMetrics viewportMetrics) {
    viewportMetrics.viewPaddingTop =
        Math.max(viewportMetrics.viewPaddingTop, getCaptionBarBottom(context));
  }

  /** Returns the greatest bottom edge of the caption bar bounds, or zero if none are reported. */
  @RequiresApi(api = Build.API_LEVELS.API_35)
  int getCaptionBarBottom(Context context) {
    int captionBarBottom = 0;
    for (Rect rect : getCaptionBarInsets(context)) {
      captionBarBottom = Math.max(captionBarBottom, rect.bottom);
    }
    return captionBarBottom;
  }
}
