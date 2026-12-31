import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/features/family/application/occasion_names.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';

import 'memory_stores.dart' show FakePhone;
import 'screens.dart';

/// Una ocasión de cada tipo y dos «Otra».
Future<void> seedEveryKind(
  WidgetTester tester,
  FakePhone phone, {
  List<String> names = const ['Aritz', 'Nora', 'Leo'],
}) async {
  await tester.runAsync(() async {
    final family = familyOf(phone);
    await family.createFamily(deviceName: 'Móvil de prueba');
    for (final (i, name) in names.indexed) {
      await family.upsertRecipient(
        Recipient(
          id: 'p$i',
          name: name,
          colorIndex: i,
          birthMonth: 11,
          birthDay: 12 + i,
          archived: false,
        ),
      );
    }
    await family.seedDefaultOccasions(
      'ES-CT',
      kinds: {OccasionKind.tio, OccasionKind.santa, OccasionKind.kings},
    );
    var day = 1;
    for (final kind in const [
      OccasionKind.chineseNewYear,
      OccasionKind.wedding,
      OccasionKind.anniversary,
      OccasionKind.santJordi,
      OccasionKind.valentine,
      OccasionKind.baptism,
      OccasionKind.communion,
      OccasionKind.graduation,
    ]) {
      await family.upsertOccasion(
        Occasion(
          id: 'o-${kind.name}',
          kind: kind,
          rawKind: kind.name,
          name: kSeedOccasionName,
          month: 12,
          day: day++,
          year: 2027,
          recurring: false,
          archived: false,
        ),
      );
    }
    for (final (color, icon) in const [('teal', 'pets'), ('butter', 'music')]) {
      await family.upsertOccasion(
        Occasion(
          id: 'o-$color',
          kind: OccasionKind.custom,
          rawKind: OccasionKind.custom.name,
          name: 'Fiesta $color',
          month: 12,
          day: day++,
          recurring: true,
          color: color,
          icon: icon,
          archived: false,
        ),
      );
    }
    await phone.container.read(lockControllerProvider.notifier).skipSetup();
  });
}
