import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/envelope.dart';

/// Simulates a family created by a client from before ADR 0011.
void useLegacyFamilyFormat() {
  final previous = newFamiliesStartInCommonV4;
  newFamiliesStartInCommonV4 = false;
  addTearDown(() => newFamiliesStartInCommonV4 = previous);
}
