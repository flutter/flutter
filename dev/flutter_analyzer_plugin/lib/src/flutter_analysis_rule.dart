// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';

/// Base class for all custom analysis rules in the Flutter repository.
abstract class FlutterAnalysisRule extends AnalysisRule {
  FlutterAnalysisRule({required super.name, required super.description});

  @override
  void registerNodeProcessors(RuleVisitorRegistry registry, RuleContext context) {
    registerCustomNodeProcessors(registry, context);
  }

  /// Registers AST node processors for this rule.
  void registerCustomNodeProcessors(RuleVisitorRegistry registry, RuleContext context);
}
