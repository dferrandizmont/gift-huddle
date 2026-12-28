import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'family_session.dart';

/// The open family of this container: the root of every family provider.
///
/// The phone gives each family container its own (`FamilySessions`), and the
/// installation container throws here. The web and the tests hold one family
/// per container, so they get one that lives as long as the container.
final familySessionProvider = Provider<FamilySession>((ref) {
  final session = FamilySession();
  ref.onDispose(() => unawaited(session.close()));
  return session;
});
