// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fakes.dart';

void main() {
  group('output preferences', () {
    test('can wrap output', () async {
      final bufferLogger = BufferLogger(
        outputPreferences: OutputPreferences.test(wrapText: true, wrapColumn: 40),
        terminal: TestTerminal(platform: FakePlatform()..stdoutSupportsAnsi = true),
      );
      bufferLogger.printStatus('0123456789' * 8);

      expect(bufferLogger.statusText, equals('${'0123456789' * 4}\n' * 2));
    });

    test('can turn off wrapping', () async {
      final bufferLogger = BufferLogger(
        outputPreferences: OutputPreferences.test(),
        terminal: TestTerminal(platform: FakePlatform()..stdoutSupportsAnsi = true),
      );
      final String testString = '0123456789' * 20;
      bufferLogger.printStatus(testString);

      expect(bufferLogger.statusText, equals('$testString\n'));
    });
  });

  group('ANSI coloring, bold, and clearing', () {
    late AnsiTerminal terminal;
    late FakePlatform platform;

    setUp(() {
      platform = FakePlatform()..stdoutSupportsAnsi = true;
      terminal = AnsiTerminal(
        stdio: Stdio(), // Danger, using real stdio.
        platform: platform,
      );
    });

    test('adding colors works', () {
      for (final TerminalColor color in TerminalColor.values) {
        expect(
          terminal.color('output', color),
          equals('${AnsiTerminal.colorCode(color)}output${AnsiTerminal.resetColor}'),
        );
      }
    });

    test('can opt-out of color using NO_COLOR', () {
      platform.environment = <String, String>{'NO_COLOR': ''};
      expect(
        terminal,
        isA<Terminal>().having((Terminal t) => t.supportsColor, 'supportsColor', isFalse),
      );

      expect(
        terminal.color('output-without-color', TerminalColor.red),
        equals('output-without-color'),
      );
    });

    test('adding bold works', () {
      expect(
        terminal.bolden('output'),
        equals('${AnsiTerminal.bold}output${AnsiTerminal.resetBold}'),
      );
    });

    test('nesting bold within color works', () {
      expect(
        terminal.color(terminal.bolden('output'), TerminalColor.blue),
        equals(
          '${AnsiTerminal.blue}${AnsiTerminal.bold}output${AnsiTerminal.resetBold}${AnsiTerminal.resetColor}',
        ),
      );
      expect(
        terminal.color('non-bold ${terminal.bolden('output')} also non-bold', TerminalColor.blue),
        equals(
          '${AnsiTerminal.blue}non-bold ${AnsiTerminal.bold}output${AnsiTerminal.resetBold} also non-bold${AnsiTerminal.resetColor}',
        ),
      );
    });

    test('nesting color within bold works', () {
      expect(
        terminal.bolden(terminal.color('output', TerminalColor.blue)),
        equals(
          '${AnsiTerminal.bold}${AnsiTerminal.blue}output${AnsiTerminal.resetColor}${AnsiTerminal.resetBold}',
        ),
      );
      expect(
        terminal.bolden('non-color ${terminal.color('output', TerminalColor.blue)} also non-color'),
        equals(
          '${AnsiTerminal.bold}non-color ${AnsiTerminal.blue}output${AnsiTerminal.resetColor} also non-color${AnsiTerminal.resetBold}',
        ),
      );
    });

    test('nesting color within color works', () {
      expect(
        terminal.color(terminal.color('output', TerminalColor.blue), TerminalColor.magenta),
        equals(
          '${AnsiTerminal.magenta}${AnsiTerminal.blue}output${AnsiTerminal.resetColor}${AnsiTerminal.magenta}${AnsiTerminal.resetColor}',
        ),
      );
      expect(
        terminal.color(
          'magenta ${terminal.color('output', TerminalColor.blue)} also magenta',
          TerminalColor.magenta,
        ),
        equals(
          '${AnsiTerminal.magenta}magenta ${AnsiTerminal.blue}output${AnsiTerminal.resetColor}${AnsiTerminal.magenta} also magenta${AnsiTerminal.resetColor}',
        ),
      );
    });

    test('nesting bold within bold works', () {
      expect(
        terminal.bolden(terminal.bolden('output')),
        equals('${AnsiTerminal.bold}output${AnsiTerminal.resetBold}'),
      );
      expect(
        terminal.bolden('bold ${terminal.bolden('output')} still bold'),
        equals('${AnsiTerminal.bold}bold output still bold${AnsiTerminal.resetBold}'),
      );
    });

    test('clearing lines works', () {
      expect(
        terminal.clearLines(3),
        equals(
          '${AnsiTerminal.cursorBeginningOfLineCode}'
          '${AnsiTerminal.clearEntireLineCode}'
          '${AnsiTerminal.cursorUpLineCode}'
          '${AnsiTerminal.clearEntireLineCode}'
          '${AnsiTerminal.cursorUpLineCode}'
          '${AnsiTerminal.clearEntireLineCode}',
        ),
      );

      expect(
        terminal.clearLines(1),
        equals(
          '${AnsiTerminal.cursorBeginningOfLineCode}'
          '${AnsiTerminal.clearEntireLineCode}',
        ),
      );
    });

    test('clearing lines when color is not supported does not work', () {
      terminal = AnsiTerminal(
        stdio: Stdio(), // Danger, using real stdio.
        platform: FakePlatform()..stdoutSupportsAnsi = false,
      );
      expect(terminal.clearLines(3), equals(''));
    });
  });

  group('character input prompt', () {
    late AnsiTerminal terminalUnderTest;

    setUp(() {
      terminalUnderTest = TestTerminal(stdio: FakeStdio());
    });

    test('character prompt throws if usesTerminalUi is false', () async {
      expect(
        terminalUnderTest.promptForCharInput(
          <String>['a', 'b', 'c'],
          prompt: 'Please choose something',
          logger: BufferLogger.test(),
        ),
        throwsStateError,
      );
    });

    test('character prompt', () async {
      final bufferLogger = BufferLogger(
        terminal: terminalUnderTest,
        outputPreferences: OutputPreferences.test(),
      );
      terminalUnderTest.usesTerminalUi = true;
      mockStdInStream = Stream<String>.fromFutures(<Future<String>>[
        Future<String>.value('d'), // Not in accepted list.
        Future<String>.value('\n'), // Not in accepted list
        Future<String>.value('b'),
      ]).asBroadcastStream();
      final String choice = await terminalUnderTest.promptForCharInput(
        <String>['a', 'b', 'c'],
        prompt: 'Please choose something',
        logger: bufferLogger,
      );
      expect(choice, 'b');
      expect(
        bufferLogger.statusText,
        'Please choose something [a|b|c]: d\n'
        'Please choose something [a|b|c]: \n'
        'Please choose something [a|b|c]: b\n',
      );
    });

    test('default character choice without displayAcceptedCharacters', () async {
      final bufferLogger = BufferLogger(
        terminal: terminalUnderTest,
        outputPreferences: OutputPreferences.test(),
      );
      terminalUnderTest.usesTerminalUi = true;
      mockStdInStream = Stream<String>.fromFutures(<Future<String>>[
        Future<String>.value('\n'), // Not in accepted list
      ]).asBroadcastStream();
      final String choice = await terminalUnderTest.promptForCharInput(
        <String>['a', 'b', 'c'],
        prompt: 'Please choose something',
        displayAcceptedCharacters: false,
        defaultChoiceIndex: 1, // which is b.
        logger: bufferLogger,
      );

      expect(choice, 'b');
      expect(bufferLogger.statusText, 'Please choose something: \n');
    });

    test('line input prompt', () async {
      final stdio = FakeStdio()
        .._stdin = Stream<List<int>>.fromIterable(<List<int>>[
          <int>[49, 49, 10], // 11\n
        ]);
      terminalUnderTest = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      expect(await terminalUnderTest.readLine(), '11');
    });

    test('readLine pauses stdin between calls so buffered lines are not dropped', () async {
      final stdio = FakeStdio()
        .._stdin = Stream<List<int>>.fromIterable(<List<int>>[
          'first\nsecond\n'.codeUnits,
          'third\n'.codeUnits,
        ]);
      terminalUnderTest = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      expect(await terminalUnderTest.readLine(), 'first');
      expect(await terminalUnderTest.readLine(), 'second');
      expect(await terminalUnderTest.readLine(), 'third');
    });

    test('interleaved readLine, keystrokes, and readLine do not leak keystrokes', () async {
      var canceled = false;
      final controller = StreamController<List<int>>(onCancel: () => canceled = true);
      final stdio = FakeStdio().._stdin = controller.stream;
      final terminal = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      final Future<String> firstLine = terminal.readLine();
      controller.add('first\n'.codeUnits);
      expect(await firstLine, 'first');

      final keystrokes = <String>[];
      final StreamSubscription<String> subscription = terminal.keystrokes.listen(keystrokes.add);
      controller.add('r'.codeUnits);
      await pumpEventQueue();
      expect(keystrokes, <String>['r']);
      await subscription.cancel();
      expect(controller.isPaused, isTrue);
      expect(canceled, isFalse);

      final Future<String> secondLine = terminal.readLine();
      expect(controller.isPaused, isFalse);
      controller.add('second\n'.codeUnits);
      expect(await secondLine, 'second');
      expect(controller.isPaused, isTrue);
      expect(canceled, isFalse);
    });

    test('readLine flushes trailing partial line on EOF and resolves concurrent calls', () async {
      final controller = StreamController<List<int>>();
      final stdio = FakeStdio().._stdin = controller.stream;
      final terminal = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      final Future<List<String>> lines = Future.wait<String>(<Future<String>>[
        terminal.readLine(),
        terminal.readLine(),
      ]);
      controller
        ..add('one\ntwo\n'.codeUnits)
        ..add('tail'.codeUnits);
      final Future<void> closed = controller.close();

      expect(await lines, <String>['one', 'two']);
      expect(controller.isPaused, isTrue);
      expect(await terminal.readLine(), 'tail');
      await expectLater(terminal.readLine(), throwsStateError);
      await closed;
    });

    test('Does not set single char mode when a terminal is not attached', () {
      final Stdio stdio = FakeStdio()..stdinHasTerminal = false;
      final ansiTerminal = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      expect(() => ansiTerminal.singleCharMode = true, returnsNormally);
    });

    test('promptForNumberedChoice uses single-char input for fewer than 10 options', () async {
      final bufferLogger = BufferLogger(
        terminal: terminalUnderTest,
        outputPreferences: OutputPreferences.test(),
      );
      mockStdInStream = Stream<String>.fromFutures(<Future<String>>[
        Future<String>.value('9'), // Out of range for 2 options.
        Future<String>.value('2'),
      ]).asBroadcastStream();

      final int? choice = await terminalUnderTest.promptForNumberedChoice(
        logger: bufferLogger,
        options: const <String>['alpha', 'beta'],
      );

      expect(terminalUnderTest.usesTerminalUi, isTrue);
      expect(choice, 1);
      expect(
        bufferLogger.statusText,
        '[1]: alpha\n'
        '[2]: beta\n'
        'Please choose one (or "q" to quit): 9\n'
        'Please choose one (or "q" to quit): 2\n',
      );

      mockStdInStream = Stream<String>.value('q').asBroadcastStream();
      final int? quitChoice = await terminalUnderTest.promptForNumberedChoice(
        logger: bufferLogger,
        options: const <String>['alpha', 'beta'],
      );
      expect(quitChoice, isNull);
    });

    test(
      'promptForNumberedChoice uses line input for 10 or more options and invokes onInvalidInput',
      () async {
        final stdio = FakeStdio()
          .._stdin = Stream<List<int>>.fromIterable(<List<int>>[
            '0\n'.codeUnits,
            '11\n'.codeUnits,
            '10\n'.codeUnits,
          ]);
        terminalUnderTest = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());
        final bufferLogger = BufferLogger(
          terminal: terminalUnderTest,
          outputPreferences: OutputPreferences.test(),
        );
        var invalidCount = 0;

        final int? choice = await terminalUnderTest.promptForNumberedChoice(
          logger: bufferLogger,
          onInvalidInput: () => invalidCount++,
          options: List<String>.generate(10, (int i) => 'option_$i'),
        );

        expect(choice, 9);
        expect(invalidCount, 2);
      },
    );

    test('readNumberedChoiceLine returns defaultChoiceIndex on empty input', () async {
      final stdio = FakeStdio()
        .._stdin = Stream<List<int>>.fromIterable(<List<int>>['\n'.codeUnits]);
      terminalUnderTest = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());

      expect(
        await terminalUnderTest.readNumberedChoiceLine(
          defaultChoiceIndex: 1,
          logger: BufferLogger.test(),
          optionCount: 3,
        ),
        '2',
      );
    });
  });

  test('AnsiTerminal.preferredStyle', () {
    final Stdio stdio = FakeStdio();
    expect(
      AnsiTerminal(stdio: stdio, platform: const LocalPlatform()).preferredStyle,
      0,
    ); // Defaults to 0 for backwards compatibility.

    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 2),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 3),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 4),
      ).preferredStyle,
      3,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 5),
      ).preferredStyle,
      4,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 6),
      ).preferredStyle,
      5,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 7),
      ).preferredStyle,
      5,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 8),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 9),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 10),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 11),
      ).preferredStyle,
      3,
    );

    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 1, 1),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 2, 1),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 3, 1),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 4, 1),
      ).preferredStyle,
      3,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 5, 1),
      ).preferredStyle,
      4,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 6, 1),
      ).preferredStyle,
      6,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 7, 1),
      ).preferredStyle,
      6,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 8, 1),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 9, 1),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 10, 1),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 11, 1),
      ).preferredStyle,
      3,
    );

    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 1, 23),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 2, 23),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 3, 23),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 4, 23),
      ).preferredStyle,
      3,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 5, 23),
      ).preferredStyle,
      4,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 6, 23),
      ).preferredStyle,
      28,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 7, 23),
      ).preferredStyle,
      28,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 8, 23),
      ).preferredStyle,
      0,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 9, 23),
      ).preferredStyle,
      1,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 10, 23),
      ).preferredStyle,
      2,
    );
    expect(
      AnsiTerminal(
        stdio: stdio,
        platform: const LocalPlatform(),
        now: DateTime(2018, 1, 11, 23),
      ).preferredStyle,
      3,
    );
  });

  test('set singleCharMode resilient to StdinException', () async {
    final stdio = FakeStdio();
    final terminal = AnsiTerminal(stdio: stdio, platform: const LocalPlatform());
    stdio.stdinHasTerminal = true;
    stdio._stdin = FakeStdin()
      ..echoModeCallback = (bool _) => throw const StdinException(
        'Error setting terminal echo mode, OS Error: The handle is invalid.',
      );
    terminal.singleCharMode = true;
  });

  test('singleCharMode is reset by shutdown hook', () {
    final shutdownHooks = ShutdownHooks();
    final stdio = FakeStdio();
    final terminal = AnsiTerminal(
      stdio: stdio,
      platform: const LocalPlatform(),
      shutdownHooks: shutdownHooks,
    );
    stdio.stdinHasTerminal = true;
    stdio._stdin = FakeStdin();

    terminal.singleCharMode = true;
    shutdownHooks.runShutdownHooks(BufferLogger.test());
    expect(terminal.singleCharMode, false);
  });
}

late Stream<String> mockStdInStream;

class TestTerminal extends AnsiTerminal {
  TestTerminal({Stdio? stdio, super.platform = const LocalPlatform(), DateTime? now})
    : super(stdio: stdio ?? Stdio(), now: now ?? DateTime(2018));

  @override
  Stream<String> get keystrokes {
    return mockStdInStream;
  }

  var _singleCharMode = false;

  @override
  bool get singleCharMode => _singleCharMode;

  void Function(bool newMode)? _singleCharModeCallback;

  @override
  set singleCharMode(bool newMode) {
    _singleCharMode = newMode;
    if (_singleCharModeCallback != null) {
      _singleCharModeCallback!(newMode);
    }
  }

  @override
  int get preferredStyle => 0;
}

class FakeStdio extends Fake implements Stdio {
  Stream<List<int>>? _stdin;

  @override
  Stream<List<int>> get stdin {
    if (_stdin != null) {
      return _stdin!;
    }
    throw UnimplementedError('stdin');
  }

  @override
  bool stdinHasTerminal = false;
}
