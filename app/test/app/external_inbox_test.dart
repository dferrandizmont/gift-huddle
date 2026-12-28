// ADR 0012, phase C: what opens the app from outside waits for the unlock.
import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/external_inbox.dart';

import '../helpers/phone_harness.dart' show OutsideExchange;
import '../platform/link_source_test.dart' show FakeLinks;

void main() {
  late FakeLinks links;
  late OutsideExchange exchange;
  late ExternalInbox inbox;
  late List<Object> got;

  setUp(() {
    links = FakeLinks(null);
    exchange = OutsideExchange();
    inbox = ExternalInbox(links: links, exchange: exchange);
    got = [];
  });
  tearDown(() async {
    inbox.dispose();
    await links.controller.close();
  });

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 5));

  /// Both receivers of a family, as its container has them.
  Future<FamilyInbox> family({String name = ''}) async {
    final outside = inbox.forFamily();
    inbox.giveTo(outside);
    outside.links.links.listen((link) => got.add('$name$link'));
    await outside.exchange.startReceiving((bytes) async => got.add(bytes));
    return outside;
  }

  test('waits closed, delivers once and in order', () async {
    links.initial = 'first';
    inbox.start();
    await family();
    links.controller.add('second');
    await settle();
    await exchange.receive!(Uint8List.fromList([3]));
    await settle();
    expect(got, isEmpty);
    inbox.isOpen = true;
    await settle();
    expect(got, [
      'first',
      'second',
      [3],
    ]);
    inbox
      ..isOpen = false
      ..isOpen = true;
    await settle();
    expect(got, hasLength(3));
  });

  test('without a family it waits for the next one, and never goes to the '
      'previous one', () async {
    inbox.start();
    final outside = await family(name: 'old ');
    inbox
      ..isOpen = true
      ..release(outside);
    links.controller.add('link');
    await settle();
    expect(got, isEmpty);
    await family(name: 'new ');
    await settle();
    expect(got, ['new link']);
  });

  test('the launch link comes twice and counts once; a later tap '
      'works', () async {
    for (final initialFirst in [true, false]) {
      got.clear();
      final late = Completer<String?>();
      final source = FakeLinks(late.future);
      final box = ExternalInbox(links: source, exchange: OutsideExchange())
        ..start();
      final outside = box.forFamily();
      box.giveTo(outside);
      outside.links.links.listen(got.add);
      await outside.exchange.startReceiving((_) async {});
      box.isOpen = true;
      if (initialFirst) {
        late.complete('link');
        await settle();
        source.controller.add('link');
      } else {
        source.controller.add('link');
        await settle();
        late.complete('link');
      }
      await settle();
      expect(got, ['link'], reason: 'initial first: $initialFirst');
      source.controller.add('link');
      await settle();
      expect(got, ['link', 'link'], reason: 'initial first: $initialFirst');
      box.dispose();
      await source.controller.close();
    }
  });

  test('what waits too long or does not fit is dropped', () async {
    var now = DateTime(2026);
    await withClock(Clock(() => now), () async {
      inbox.start();
      links.controller.add('old');
      await settle();
      now = now.add(kExternalEntryLife * 2);
      await family();
      inbox.isOpen = true;
      await settle();
      expect(got, isEmpty);
      inbox.isOpen = false;
      for (var i = 0; i < kExternalEntries + 1; i++) {
        links.controller.add('$i');
      }
      await settle();
      await exchange.receive!(Uint8List(kExternalBytes + 1));
      inbox.isOpen = true;
      await settle();
      expect(got, ['1', '2', '3', '4']);
    });
  });
}
