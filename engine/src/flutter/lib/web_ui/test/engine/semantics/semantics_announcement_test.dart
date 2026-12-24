// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:test/bootstrap/browser.dart';
import 'package:test/test.dart';
import 'package:ui/src/engine.dart';

const StandardMessageCodec codec = StandardMessageCodec();

void main() {
  internalBootstrapBrowserTest(() => testMain);
}

void testMain() {
  late DomElement announcementsHost;
  late AccessibilityAnnouncements accessibilityAnnouncements;

  setUp(() {
    announcementsHost = createDomElement('flt-announcement-host');
    domDocument.body!.append(announcementsHost);
    accessibilityAnnouncements = AccessibilityAnnouncements(hostElement: announcementsHost);
    setLiveMessageDurationForTest(const Duration(milliseconds: 10));
    expect(
      announcementsHost.querySelector('flt-announcement-polite'),
      accessibilityAnnouncements.ariaLiveElementFor(Assertiveness.polite),
    );
    expect(
      announcementsHost.querySelector('flt-announcement-assertive'),
      accessibilityAnnouncements.ariaLiveElementFor(Assertiveness.assertive),
    );
  });

  tearDown(() async {
    await Future<void>.delayed(liveMessageDuration * 2);
    announcementsHost.remove();
  });

  group('$AccessibilityAnnouncements', () {
    ByteData? encodeMessageOnly({required String message}) {
      return codec.encodeMessage(<dynamic, dynamic>{
        'data': <dynamic, dynamic>{'message': message},
      });
    }

    void sendAnnouncementMessage({required String message, int? assertiveness}) {
      accessibilityAnnouncements.handleMessage(
        codec,
        codec.encodeMessage(<dynamic, dynamic>{
          'data': <dynamic, dynamic>{'message': message, 'assertiveness': assertiveness},
        }),
      );
    }

    void expectMessages({String polite = '', String assertive = ''}) {
      expect(accessibilityAnnouncements.ariaLiveElementFor(Assertiveness.polite).text, polite);
      expect(
        accessibilityAnnouncements.ariaLiveElementFor(Assertiveness.assertive).text,
        assertive,
      );
    }

    void expectNoMessages() => expectMessages();

    // Small delay to allow Timer(Duration.zero) callbacks to execute
    Future<void> waitForNextEventLoop() => Future<void>.delayed(Duration.zero);

    DomElement createModalDialog() {
      final DomElement modalDialog = createDomElement('div');
      modalDialog.setAttribute('aria-modal', 'true');
      domDocument.body!.append(modalDialog);
      // Removed even if the test fails, so a leftover dialog can't affect later tests.
      addTearDown(() => modalDialog.remove());
      return modalDialog;
    }

    test('Default value of aria-live is polite when assertiveness is not specified', () async {
      accessibilityAnnouncements.handleMessage(codec, encodeMessageOnly(message: 'polite message'));
      await waitForNextEventLoop();
      expectMessages(polite: 'polite message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('aria-live is assertive when assertiveness is set to 1', () async {
      sendAnnouncementMessage(message: 'assertive message', assertiveness: 1);
      await waitForNextEventLoop();
      expectMessages(assertive: 'assertive message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('aria-live is polite when assertiveness is null', () async {
      sendAnnouncementMessage(message: 'polite message');
      await waitForNextEventLoop();
      expectMessages(polite: 'polite message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('aria-live is polite when assertiveness is set to 0', () async {
      sendAnnouncementMessage(message: 'polite message', assertiveness: 0);
      await waitForNextEventLoop();
      expectMessages(polite: 'polite message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('Rapid-fire messages are each announced', () async {
      // Send first message
      sendAnnouncementMessage(message: 'Hello');
      await waitForNextEventLoop();
      expectMessages(polite: 'Hello');

      // Wait for first message to clear
      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();

      // Send second message
      sendAnnouncementMessage(message: 'There');
      await waitForNextEventLoop();
      expectMessages(polite: 'There\u00A0');

      // Wait for second message to clear
      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('Repeated announcements are modified to ensure screen readers announce them', () async {
      sendAnnouncementMessage(message: 'Hello');
      await waitForNextEventLoop();
      expectMessages(polite: 'Hello');
      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();

      sendAnnouncementMessage(message: 'Hello');
      await waitForNextEventLoop();
      expectMessages(polite: 'Hello\u00A0');
      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();

      sendAnnouncementMessage(message: 'Hello');
      await waitForNextEventLoop();
      expectMessages(polite: 'Hello');
      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('announce() polite', () async {
      accessibilityAnnouncements.announce('polite message', Assertiveness.polite);
      await waitForNextEventLoop();
      expectMessages(polite: 'polite message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('announce() assertive', () async {
      accessibilityAnnouncements.announce('assertive message', Assertiveness.assertive);
      await waitForNextEventLoop();
      expectMessages(assertive: 'assertive message');

      await Future<void>.delayed(liveMessageDuration);
      expectNoMessages();
    });

    test('announcement is moved into modal dialog and back', () async {
      final DomElement modalDialog = createDomElement('div');
      modalDialog.setAttribute('aria-modal', 'true');
      domDocument.body!.append(modalDialog);

      final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.polite,
      );
      final DomElement? originalParent = politeElement.parentElement;
      expect(originalParent, isNotNull);

      accessibilityAnnouncements.announce('modal message', Assertiveness.polite);

      // Element should be moved to modal immediately
      expect(politeElement.parentElement, modalDialog);

      await waitForNextEventLoop();
      expect(politeElement.text, 'modal message');

      await Future<void>.delayed(liveMessageDuration);
      expect(politeElement.text, '');
      expect(politeElement.parentElement, announcementsHost);

      modalDialog.remove();
    });

    // Regression test for https://github.com/flutter/flutter/issues/198430
    test(
      'overlapping announcements in a modal dialog restore the live element to the host',
      () async {
        final DomElement modalDialog = createModalDialog();
        final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
          Assertiveness.polite,
        );

        accessibilityAnnouncements.announce('First', Assertiveness.polite);
        accessibilityAnnouncements.announce('Second', Assertiveness.polite);
        expect(politeElement.parentElement, modalDialog);

        await waitForNextEventLoop();
        expect(politeElement.text, 'Second\u00A0');

        await Future<void>.delayed(liveMessageDuration * 2);
        expect(politeElement.text, '');
        expect(politeElement.parentElement, announcementsHost);

        // Closing the dialog must not take the live element with it.
        modalDialog.remove();
        expect(politeElement.isConnected, isTrue);

        accessibilityAnnouncements.announce('After dialog', Assertiveness.polite);
        expect(politeElement.parentElement, announcementsHost);
        await waitForNextEventLoop();
        expect(politeElement.isConnected, isTrue);
        expect(politeElement.text, 'After dialog');
      },
    );

    test('a later announcement keeps the live element in the dialog until its own deadline', () {
      FakeAsync().run((FakeAsync async) {
        final DomElement modalDialog = createModalDialog();
        final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
          Assertiveness.polite,
        );
        final Duration halfWindow = liveMessageDuration ~/ 2;

        accessibilityAnnouncements.announce('First', Assertiveness.polite);
        async.elapse(halfWindow);
        accessibilityAnnouncements.announce('Second', Assertiveness.polite);

        // Past the first announcement's deadline, before the second one's.
        async.elapse(halfWindow + const Duration(milliseconds: 1));
        expect(politeElement.text, 'Second\u00A0');
        expect(politeElement.parentElement, modalDialog);

        // Past the second announcement's deadline.
        async.elapse(halfWindow);
        expect(politeElement.text, '');
        expect(politeElement.parentElement, announcementsHost);
      });
    });

    // Regression test for https://github.com/flutter/flutter/issues/198430
    test('announcement after a modal dialog closes mid-announcement goes to the host', () async {
      final DomElement modalDialog = createModalDialog();
      final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.polite,
      );

      accessibilityAnnouncements.announce('In dialog', Assertiveness.polite);
      expect(politeElement.parentElement, modalDialog);

      // The dialog closes before the pending restore fires.
      modalDialog.remove();
      expect(politeElement.isConnected, isFalse);

      accessibilityAnnouncements.announce('Saved', Assertiveness.polite);
      expect(politeElement.parentElement, announcementsHost);
      expect(politeElement.isConnected, isTrue);

      await waitForNextEventLoop();
      expect(politeElement.text, 'Saved\u00A0');

      await Future<void>.delayed(liveMessageDuration * 2);
      expect(politeElement.text, '');
      expect(politeElement.parentElement, announcementsHost);
    });

    test('polite and assertive live elements are restored independently', () async {
      final DomElement modalDialog = createModalDialog();
      final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.polite,
      );
      final DomHTMLElement assertiveElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.assertive,
      );

      accessibilityAnnouncements.announce('Assertive', Assertiveness.assertive);
      accessibilityAnnouncements.announce('Polite 1', Assertiveness.polite);
      // A new polite announcement replaces the polite pending restore only.
      accessibilityAnnouncements.announce('Polite 2', Assertiveness.polite);
      expect(politeElement.parentElement, modalDialog);
      expect(assertiveElement.parentElement, modalDialog);

      await Future<void>.delayed(liveMessageDuration * 2);
      expect(politeElement.text, '');
      expect(assertiveElement.text, '');
      expect(politeElement.parentElement, announcementsHost);
      expect(assertiveElement.parentElement, announcementsHost);
    });

    test('announcement works without modal dialog present', () async {
      final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.polite,
      );
      final DomElement? originalParent = politeElement.parentElement;
      expect(originalParent, isNotNull);

      accessibilityAnnouncements.announce('normal message', Assertiveness.polite);

      expect(politeElement.parentElement, originalParent);

      await waitForNextEventLoop();
      expect(politeElement.text, 'normal message');

      await Future<void>.delayed(liveMessageDuration);
      expect(politeElement.text, '');
      expect(politeElement.parentElement, originalParent);
    });

    test('uses topmost modal dialog when multiple modals exist', () async {
      final DomElement modalDialog1 = createDomElement('div');
      modalDialog1.setAttribute('aria-modal', 'true');
      modalDialog1.id = 'modal1';
      domDocument.body!.append(modalDialog1);

      final DomElement modalDialog2 = createDomElement('div');
      modalDialog2.setAttribute('aria-modal', 'true');
      modalDialog2.id = 'modal2';
      domDocument.body!.append(modalDialog2);

      final DomHTMLElement politeElement = accessibilityAnnouncements.ariaLiveElementFor(
        Assertiveness.polite,
      );

      accessibilityAnnouncements.announce('nested modal message', Assertiveness.polite);

      expect(politeElement.parentElement, modalDialog2);

      await Future<void>.delayed(liveMessageDuration);

      modalDialog1.remove();
      modalDialog2.remove();
    });
  });
}
