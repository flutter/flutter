// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:unified_analytics/unified_analytics.dart';

import '../context/context_core.dart';

/// Provides access to [Analytics].
abstract interface class AnalyticsProvider {
  Analytics get analytics;
}

/// Convenience getter for [Analytics] on [HasContext] classes.
extension AnalyticsContextGetter on HasContext<AnalyticsProvider> {
  Analytics get analytics => context.analytics;
}
