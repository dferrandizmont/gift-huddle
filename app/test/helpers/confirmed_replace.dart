import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:regalos/core/sync/device_keys.dart' show secureRandomBytes;
import 'package:regalos/core/sync/envelope.dart';
import 'package:regalos/core/sync/recovery.dart';
import 'package:regalos/core/sync/recovery_locator.dart';
import 'package:regalos/features/family/data/recovery_store.dart';
import 'package:regalos/features/sync/application/recovery_providers.dart';

/// 1.0.16 could restore over the family that was on the phone. Leaves the
/// journal of that confirmation exactly as it was after its first write, as if
/// the phone had been updated right then, and resumes it with this version.
Future<void> resumeConfirmedReplace(
  ProviderContainer container,
  RecoveryCode code,
) async {
  final controller = container.read(recoveryControllerProvider)!;
  final locator = await deriveRecoveryLocator(code);
  await controller.store.saveRestore(
    RecoveryJournal(
      operationId: encodeBase64Url(secureRandomBytes(16)),
      phase: RecoveryPhase.locating,
      data: {
        'entropy': encodeBase64Url(code.entropy),
        'recoveryId': locator.recoveryId,
        'source': await controller.generations.recoverySource(
          replaceExisting: true,
        ),
        'replaceExisting': true,
      },
    ),
  );
  await container.read(recoveryApplicationProvider.notifier).retry();
}
