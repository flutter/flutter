// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// What the converter reads of GN's build configuration file itself
/// (`//build/config/BUILDCONFIG.gn`, which `.gn` names).
///
/// GN runs the file before every build file. The converter does not: what
/// the file gives every target (the default configs, the toolchains) is the
/// Bazel toolchains' and the mapping tables' to say. One thing in it is
/// about single targets by label, which no table of defaults can say: the
/// `shared_library` template that takes Windows' ThinLTO config off the
/// libraries it names. [windowsThinLtoOptOuts] reads those labels from the
/// file, so that the list is GN's own and a roll that changes it changes
/// the generated files with it.
library;

import 'gn_ast.dart';

/// The config BUILDCONFIG.gn lists for every target of an optimized Windows
/// build: `-flto=thin` on the compiles of a build with ThinLTO. The Windows
/// toolchain carries it as a feature (bazel_mapping.dart's
/// `windowsThinLtoFeature`).
const String windowsThinLtoConfig = '//build/config/compiler:win_thin_lto';

/// BUILDCONFIG.gn's variable that holds [windowsThinLtoConfig].
const String _configVariable = '_win_thin_lto_config';

/// BUILDCONFIG.gn's variable for "this build lists the config".
const String _conditionVariable = '_use_win_thin_lto_config';

/// The labels of the shared libraries [buildconfig] (BUILDCONFIG.gn's tree)
/// compiles without Windows' ThinLTO config, whatever the build's settings.
///
/// The file is read strictly, as the shape it has:
///
/// ```gn
/// _win_thin_lto_config = "//build/config/compiler:win_thin_lto"
/// _use_win_thin_lto_config = is_win && !is_debug
/// if (_use_win_thin_lto_config) {
///   _native_compiler_configs += [ _win_thin_lto_config ]
/// }
/// if (_use_win_thin_lto_config) {
///   template("shared_library") {
///     target("shared_library", target_name) {
///       forward_variables_from(invoker, "*")
///       _label = get_label_info(":$target_name", "label_no_toolchain")
///       if (_label == "//some:library") {
///         configs -= [ _win_thin_lto_config ]
///       }
///     }
///   }
/// }
/// ```
///
/// Every use of the config's variable has to be one of these three -- its
/// definition, its place among the default configs, its removal from a
/// shared library named by label -- and the condition has to be an
/// optimized Windows build, which is where the Windows toolchain has the
/// feature. Anything else is a [GnError]: a second way of building without
/// (another target type, a condition on something other than the label)
/// would otherwise be built with ThinLTO here where GN builds without, and
/// GN's reason for building without is a link that can hang.
///
/// A file that never mentions the variable names no library.
Set<String> windowsThinLtoOptOuts(GnBlock buildconfig) {
  final understood = Set<GnNode>.identity();
  final labels = <String>{};
  for (final GnNode statement in buildconfig.statements) {
    switch (statement) {
      case GnBinary(op: '=', left: final GnIdentifier left, :final GnNode right)
          when left.name == _configVariable:
        if (right is! GnLiteral || !right.isString || right.stringValue != windowsThinLtoConfig) {
          throw GnError(
            statement.location,
            '$_configVariable is not $windowsThinLtoConfig, the config the Windows '
            "toolchain's ThinLTO feature stands for",
          );
        }
        understood.add(left);
      case GnBinary(op: '=', left: GnIdentifier(name: _conditionVariable), :final GnNode right):
        if (!_isOptimizedWindowsBuild(right)) {
          throw GnError(
            statement.location,
            '$_conditionVariable is not `is_win && !is_debug`, the builds in which the Windows '
            "toolchain has its ThinLTO feature (windows_toolchain.bzl's win_thin_lto): the two "
            'have to change together',
          );
        }
      case GnCondition(
        condition: GnIdentifier(name: _conditionVariable),
        :final GnBlock thenBlock,
        orElse: null,
      ):
        for (final GnNode inner in thenBlock.statements) {
          switch (inner) {
            case GnBinary(
                  op: '+=',
                  left: GnIdentifier(name: '_native_compiler_configs'),
                  right: GnList(items: [final GnIdentifier item]),
                )
                when item.name == _configVariable:
              understood.add(item);
            case GnFunctionCall(
                  name: 'template',
                  args: [final GnLiteral type],
                  block: final GnBlock block,
                )
                when type.isString && type.stringValue == 'shared_library':
              _readTemplate(block, labels, understood);
            default:
              break;
          }
        }
      default:
        break;
    }
  }
  for (final GnNode use in _uses(buildconfig)) {
    if (!understood.contains(use)) {
      throw GnError(
        use.location,
        '$_configVariable is used in a way the converter does not read. It reads the '
        "config's definition, its place among the default configs under "
        '$_conditionVariable, and its removal from the shared libraries a '
        '`shared_library` template under that condition names by label '
        '(lib/src/buildconfig.dart)',
      );
    }
  }
  return labels;
}

/// Whether [condition] is `is_win && !is_debug`: an optimized build of a
/// Windows target (tools/gn's `is_debug` is its `--unoptimized`).
bool _isOptimizedWindowsBuild(GnNode condition) {
  return switch (condition) {
    GnBinary(
      op: '&&',
      left: GnIdentifier(name: 'is_win'),
      right: GnUnary(op: '!', operand: GnIdentifier(name: 'is_debug')),
    ) =>
      true,
    _ => false,
  };
}

/// The body of BUILDCONFIG.gn's `template("shared_library")`: the one
/// `target("shared_library", target_name)` whose block compares the
/// target's label and removes the config under the comparison. The labels
/// compared go into [labels], the removals read into [understood].
void _readTemplate(GnBlock template, Set<String> labels, Set<GnNode> understood) {
  if (template.statements
      case [
        GnFunctionCall(
          name: 'target',
          args: [final GnLiteral type, GnIdentifier(name: 'target_name')],
          block: final GnBlock block,
        ),
      ]
      when type.isString && type.stringValue == 'shared_library') {
    // Whether `_label` is the target's own label at this point of the block.
    var labelIsTheTargets = false;
    for (final GnNode statement in block.statements) {
      if (statement case GnBinary(
        :final String op,
        left: GnIdentifier(name: '_label'),
        :final GnNode right,
      )) {
        labelIsTheTargets = op == '=' && _isOwnLabel(right);
        continue;
      }
      if (!labelIsTheTargets) {
        continue;
      }
      if (statement
          case GnCondition(
            :final GnNode condition,
            thenBlock: GnBlock(
              statements: [
                GnBinary(
                  op: '-=',
                  left: GnIdentifier(name: 'configs'),
                  right: GnList(items: [final GnIdentifier item]),
                ),
              ],
            ),
            orElse: null,
          )
          when item.name == _configVariable) {
        final List<String>? compared = _labelsCompared(condition);
        if (compared != null) {
          labels.addAll(compared);
          understood.add(item);
        }
      }
    }
  }
}

/// Whether [value] is `get_label_info(":$target_name", "label_no_toolchain")`:
/// the label of the target a template is invoked for, as GN's files write it.
bool _isOwnLabel(GnNode value) {
  return switch (value) {
    GnFunctionCall(
      name: 'get_label_info',
      args: [final GnLiteral target, final GnLiteral what],
      block: null,
    ) =>
      target.isString &&
          target.stringValue == r':$target_name' &&
          what.isString &&
          what.stringValue == 'label_no_toolchain',
    _ => false,
  };
}

/// The labels of `_label == "<label>"`, or of several such joined by `||`;
/// null for any other condition.
List<String>? _labelsCompared(GnNode condition) {
  switch (condition) {
    case GnBinary(op: '==', left: GnIdentifier(name: '_label'), right: final GnLiteral label)
        when label.isString && !label.hasExpansion:
      return <String>[label.stringValue];
    case GnBinary(op: '||', :final GnNode left, :final GnNode right):
      final List<String>? first = _labelsCompared(left);
      final List<String>? second = _labelsCompared(right);
      return first == null || second == null ? null : <String>[...first, ...second];
    default:
      return null;
  }
}

/// The variable's name where a string expands it (`"$_win_thin_lto_config"`),
/// as a name of its own and not the end of a longer one.
final RegExp _expanded = RegExp('(?<![A-Za-z0-9_])$_configVariable(?![A-Za-z0-9_])');

/// Every mention of the config's variable under [node]: the identifier, an
/// accessor on it, a string that expands it.
Iterable<GnNode> _uses(GnNode node) sync* {
  switch (node) {
    case GnIdentifier(:final String name):
      if (name == _configVariable) {
        yield node;
      }
    case GnLiteral(:final String raw):
      if (node.isString && _expanded.hasMatch(raw)) {
        yield node;
      }
    case GnAccessor(:final String base, :final GnNode index):
      if (base == _configVariable) {
        yield node;
      }
      yield* _uses(index);
    case GnBlock(:final List<GnNode> statements):
      for (final statement in statements) {
        yield* _uses(statement);
      }
    case GnFunctionCall(:final List<GnNode> args, :final GnBlock? block):
      for (final argument in args) {
        yield* _uses(argument);
      }
      if (block != null) {
        yield* _uses(block);
      }
    case GnCondition(:final GnNode condition, :final GnBlock thenBlock, :final GnNode? orElse):
      yield* _uses(condition);
      yield* _uses(thenBlock);
      if (orElse != null) {
        yield* _uses(orElse);
      }
    case GnBinary(:final GnNode left, :final GnNode right):
      yield* _uses(left);
      yield* _uses(right);
    case GnUnary(:final GnNode operand):
      yield* _uses(operand);
    case GnList(:final List<GnNode> items):
      for (final item in items) {
        yield* _uses(item);
      }
    case GnComment():
      break;
  }
}
