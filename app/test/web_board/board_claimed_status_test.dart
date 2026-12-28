// El círculo de estado de una tarjeta del tablero web: el plan de un deseo que
// cogió otra persona se ve y no se toca (ADR 0010).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:regalos/app/app.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/core/widgets/choice_grid.dart';
import 'package:regalos/core/widgets/status_checkbox.dart';
import 'package:regalos/features/family/application/family_providers.dart';
import 'package:regalos/features/web_device/application/web_app_provider.dart';
import 'package:regalos/features/web_device/application/web_device_providers.dart';
import 'package:regalos/features/web_device/application/web_sync_engine.dart'
    show WebSyncStatus;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../helpers/fonts.dart';
import '../helpers/screens.dart';
import '../web_device/presentation/gate_test_support.dart';

const _plan = WishPlan(
  planId: 'p1',
  recipientId: 'nora',
  sourceWishId: 'wbike',
  claimantPersonId: 'aritz',
  title: 'Bicicleta roja',
  status: GiftStatus.decided,
  giverId: 'us',
);

List<Override> _web(String reader) => [
  webAppProvider.overrideWithValue(true),
  webGateActionsProvider.overrideWithValue(FakeGateActions()),
  webDeviceStateProvider.overrideWithValue(
    const WebDeviceState(
      status: WebSyncStatus.confirmed,
      hasRoots: true,
      setAsideChanges: 0,
      persistenceDenied: false,
    ),
  ),
  wishReaderProvider.overrideWithValue(reader),
  projectedPlansByWishProvider.overrideWithValue(const {
    'wbike': [_plan],
  }),
];

void main() {
  setUpAll(loadInter);

  for (final (reader, mine) in [('leo', false), ('aritz', true)]) {
    screenTest(
      'en el tablero web, el círculo de un deseo cogido '
      '${mine ? 'lo toca quien lo cogió' : 'no lo toca otra persona'}',
      (tester, phone) async {
        await seedSample(tester, phone);
        await tester.runAsync(
          () => familyOf(phone).upsertGift(
            const Gift(
              id: 'p1',
              recipientId: 'nora',
              title: 'Bicicleta roja',
              giverId: 'us',
              occasionId: 'seed-tio',
              status: GiftStatus.decided,
              rawStatus: 'decided',
              surprise: false,
              year: 2026,
            ),
          ),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: phone.container,
            child: const RegalosApp(webSession: true),
          ),
        );
        await settle(tester);

        final circle = find.byWidgetPredicate(
          (w) => w is StatusCheckbox && w.itemName == 'Bicicleta roja',
        );
        expect(circle, findsOneWidget);
        final box = tester.widget<StatusCheckbox>(circle);
        expect(box.onTap, mine ? isNotNull : isNull);
        expect(box.onLongPress, mine ? isNotNull : isNull);

        if (!mine) {
          // Ni el toque ni la pulsación larga hacen nada.
          await tester.tap(circle);
          await settle(tester);
          await tester.longPress(circle);
          await settle(tester);
          expect(find.byType(ChoiceGrid), findsNothing);
          final state = await familyState(tester, phone);
          expect(
            state.view.gifts.singleWhere((g) => g.id == 'p1').status,
            GiftStatus.decided,
          );
        }
        expect(tester.takeException(), isNull);
      },
      size: const Size(1280, 2000),
      overrides: _web(reader),
    );
  }
}
