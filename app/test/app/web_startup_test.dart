import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/main.dart' as app;
import 'package:shared_preferences/shared_preferences.dart';
// The legacy API has no hook for simulating a browser storage failure.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _BlockedPreferences extends InMemorySharedPreferencesStore {
  _BlockedPreferences() : super.empty();

  var reads = 0;

  @override
  Future<Map<String, Object>> getAll() async {
    reads++;
    throw StateError('Browser preferences unavailable');
  }
}

void main() {
  testWidgets('web entry point mounts a retry when preferences fail', (
    tester,
  ) async {
    tester.platformDispatcher.localeTestValue = const Locale('en');
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final previous = SharedPreferencesStorePlatform.instance;
    SharedPreferences.resetStatic();
    final blocked = _BlockedPreferences();
    SharedPreferencesStorePlatform.instance = blocked;
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previous;
    });

    app.runWebApp();
    await tester.pumpAndSettle();
    expect(blocked.reads, 1);
    expect(
      find.text('This browser’s storage couldn’t be opened.'),
      findsOneWidget,
    );
    final retry = find.widgetWithText(FilledButton, 'Try again');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(blocked.reads, 2);
    expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
