import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('en català, «la web» és femenina a tots els textos', () {
    final texts = jsonDecode(
      File('lib/l10n/app_ca.arb').readAsStringSync(),
    ) as Map<String, dynamic>;
    // «ni la web connectats» concuerda con «mòbil ni la web», no con «web».
    final masculine = RegExp(
      r'(^|[\s«])(el|al|del|pel|un|aquest|els|als|dels|uns) web(?![\w.-])',
      caseSensitive: false,
    );
    expect([
      for (final MapEntry(:key, :value) in texts.entries)
        if (!key.startsWith('@') && masculine.hasMatch('$value')) key,
    ], isEmpty);
  });
}
