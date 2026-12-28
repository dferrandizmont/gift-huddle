import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/platform/task_runner.dart';
import '../../../core/platform/document_exchange.dart';
import '../../../core/sync/access_policy.dart';
import '../../../core/sync/envelope.dart';
import '../../../core/sync/exchange_file.dart';
import '../../../core/sync/family_doc.dart';
import '../../../core/sync/pairing_v2.dart' show syncProtocolOf;
import '../../../core/sync/wish_boundary.dart';
import '../../../l10n/app_localizations.dart';
import '../../family/application/family_controller.dart';
import '../../family/data/family_store.dart';
import '../../family/domain/family_errors.dart';
import '../../sync/application/app_sync_v2_local.dart';
import '../../sync/application/exchange_v2.dart';
import '../../sync/application/family_snapshot.dart';
import '../../sync/application/sync_controller.dart' show syncServiceRevoked;

export '../../../core/platform/document_exchange.dart'
    show tempDirectoryProvider;

/// Intercambiar cambios entre móviles con sobres cifrados.
class ShareService {
  /// Crea el servicio.
  ShareService(this._ref);

  final Ref _ref;

  FamilyController get _controller =>
      _ref.read(familyControllerProvider.notifier);

  Future<int> _readSupportedFloor() async => requireSupportedCommonFormatFloor(
    await _ref.read(familyStoreProvider).readCommonFormatFloor(),
  );

  /// Si la familia usa clave común por época (RG 2 o RG 4 en modo 1, ADR 0005
  /// y ADR 0011). En modo por época las copias simples (`RG 0x01`/`RG 0x03`)
  /// quedan cerradas en ambos sentidos y se usa el fichero firmado RX
  /// ([ExchangeV2]). En modo simple (RG 1 o RG 4 en modo 0) se exporta `RG 3`
  /// y se importan `RG 1` y `RG 3`. En RG 4 exige el modo autenticado y
  /// persistido para la generación; si se desconoce, bloquea el intercambio.
  Future<bool> _usesEpochExchange(int floor) async => usesEpochExchangeForMode(
    floor: floor,
    keyMode: floor == kCommonEnvelopeV4Version
        ? await _ref.read(familyStoreProvider).readCommonKeyMode()
        : null,
  );

  /// Lo de [run] sobre lo local v2, dentro de la cola de la familia.
  Future<T> _v2<T>(Future<T> Function(AppSyncV2Local local) run) =>
      _ref.read(v2FamilyLockProvider).run(() async {
        final local = await AppSyncV2Local.load(_ref);
        if (local == null) {
          throw const ExchangeNotReadyException(
            'la familia aún no está lista para el formato nuevo',
          );
        }
        return run(local);
      });

  /// Crea la copia ordinaria proyectada desde el documento íntegro con la
  /// frontera de intercambio (`FamilyDocPurpose.exchange`): en modo simple
  /// (`RG 1` o `RG 4` modo 0), un sobre `RG 3` cifrado con la clave familiar;
  /// en modo por época (`RG 2` o `RG 4` modo 1), un fichero `RX 2` firmado con
  /// sus paquetes ([ExchangeV2]).
  ///
  /// Lanza [NoFamilyException] si todavía no hay familia,
  /// [ExchangeNotAllowedException] si este móvil aún no puede repartir la
  /// clave común (pendiente de aprobar o revocado) y [EnvelopeFormatException]
  /// si el suelo de formato local es posterior al soportado.
  Future<Uint8List> buildEnvelope() async {
    // La carga inicial puede necesitar la cola para terminar una recuperación.
    await familySnapshot(_ref);
    return _ref.read(v2FamilyLockProvider).run(_buildEnvelopeWithinLock);
  }

  Future<Uint8List> _buildEnvelopeWithinLock() async {
    final state = await familySnapshot(_ref);
    final identity = state.identity;
    final key = _controller.familyKey;
    if (identity == null || key == null) {
      throw const NoFamilyException();
    }
    final floor = await _readSupportedFloor();
    final epoch = await _usesEpochExchange(floor);
    final local = await AppSyncV2Local.load(_ref);
    if (await syncServiceRevoked(
      _ref,
      inheritedSharedList: identity.inheritedSharedList,
    )) {
      throw const ExchangeNotAllowedException(
        'este móvil ya no es de la familia',
      );
    }
    if (epoch && local != null) return ExchangeV2(local).export();
    if (local == null &&
        (epoch || await _ref.read(familyStoreProvider).readSyncV2() != null)) {
      throw const ExchangeNotReadyException(
        'la familia v2 aún no está lista para exportar',
      );
    }
    final (doc, pendingGiftTransfers) = local != null
        ? await exchangeSourceFor(local)
        : _localSimpleExchangeSource(state.doc, floor: floor);
    return seal(
      doc: doc.toJson(),
      listId: identity.listId,
      fromNode: identity.node,
      at: '',
      key: key,
      // 1.0.7: versión exterior que 1.0.6 rechaza antes de fusionar.
      version: kFileEnvelopeVersion,
      pendingGiftTransfers: pendingGiftTransfers,
    );
  }

  (FamilyDoc, Set<String>) _localSimpleExchangeSource(
    FamilyDoc full, {
    required int floor,
  }) {
    final pending = pendingGiftTransfersFor(
      full,
      (person) => floor == kCommonEnvelopeV4Version
          ? hidesGiftsInCommonV4(full, person)
          : effectivePolicy(published: publishedPolicy(full, person))
                .hideOwnGifts,
    );
    final projected = full.commonBoundary(
      format: floor == kCommonEnvelopeV4Version
          ? kCommonEnvelopeV4Version
          : kFileEnvelopeVersion,
      purpose: FamilyDocPurpose.exchange,
      pendingGiftTransfers: pending,
    );
    return (projected, pending);
  }

  /// Escribe el sobre como fichero `.gifthuddle` en el directorio temporal.
  Future<XFile> exportEnvelope() async => _ref
      .read(documentExchangeProvider)
      .exportBytes(await buildEnvelope(), envelopeFileName(clock.now()));

  /// Comparte el sobre con la hoja de compartir del sistema.
  Future<ShareResult> shareEnvelope(BuildContext context) async {
    final text = AppLocalizations.of(context).shareEnvelopeText;
    final box = context.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : null;
    return _ref
        .read(documentExchangeProvider)
        .shareBytes(
          await buildEnvelope(),
          envelopeFileName(clock.now()),
          text: text,
          origin: origin,
        );
  }

  /// Abre una copia o fichero de intercambio recibido, decidiendo su formato
  /// por los bytes (no por la extensión), aplica la frontera de copia y mezcla
  /// con la lista local. Un fichero rechazado no modifica la lista local.
  ///
  /// Lanza una [EnvelopeException] si no es un sobre válido (incluidos `RG 2`
  /// y `RG 4` fuera del canal de sincronización), es de otra lista o no se
  /// puede descifrar; [ImportClockDriftException] si el otro móvil tiene la
  /// hora mal, y [NoFamilyException] si todavía no hay familia.
  ///
  /// En modo por época (`RG 2` o `RG 4` modo 1) solo entra `RX 1/2`: una copia
  /// simple (`RG 1`/`RG 3`) da [ExchangeLegacyFileException] sin tocar nada;
  /// además puede lanzar [ExchangeGenerationException],
  /// [ExchangeRevokedWriterException] y [ExchangeMissingKeyException]. En modo
  /// simple (`RG 1` o `RG 4` modo 0), un `RX` da [ExchangeNotReadyException].
  Future<ImportSummary> importEnvelopeBytes(Uint8List bytes) async {
    // Rechazar basura y sobres fuera del canal de fichero (incluidos RG 2 y
    // RG 4) por sus bytes antes de esperar al almacenamiento o comprobar si
    // hay familia: cargar la familia puede terminar una operación pendiente, y
    // un fichero rechazado no puede tocar lo local.
    final format = detectExchangeFileFormat(bytes);
    final state = await familySnapshot(_ref);
    final identity = state.identity;
    final key = _controller.familyKey;
    if (identity == null || key == null) {
      throw const NoFamilyException();
    }
    final floor = await _readSupportedFloor();
    if (await _usesEpochExchange(floor)) {
      if (format.isSimple) {
        throw const ExchangeLegacyFileException(
          'la familia ya no usa sobres sin firma: hay que volver a guardarlo '
          'desde un móvil actualizado',
        );
      }
      final file = ExchangeFile.parse(bytes);
      if (file.listId != identity.listId) {
        throw const EnvelopeWrongListException('el fichero es de otra lista');
      }
      final v2 = await _ref.read(familyStoreProvider).readSyncV2();
      if (v2 == null) {
        throw const ExchangeNotReadyException(
          'la familia aún no está lista para el formato nuevo',
        );
      }
      if (file.syncId != v2.syncId) {
        throw const ExchangeGenerationException(
          'el fichero es de otra generación de la lista',
        );
      }
      return _v2((local) async {
        final opened = await ExchangeV2(
          local,
        ).receive(bytes, nowMillis: clock.now().millisecondsSinceEpoch);
        return _controller.mergeRemoteWithinLock(
          opened.doc,
          fromNode: opened.fromNode,
        );
      });
    }
    if (!format.isSimple) {
      throw const ExchangeNotReadyException(
        'este móvil aún no ha pasado al formato nuevo: hay que sincronizar',
      );
    }
    final header = peekHeader(bytes, acceptFileVersion: true);
    if (header.listId != identity.listId) {
      throw const EnvelopeWrongListException('el sobre es de otra lista');
    }
    final opened = await _openOffThread(bytes, key.bytes, identity.listId);
    final FamilyDoc remote;
    try {
      remote = FamilyDoc.fromJson(opened.doc);
    } on FormatException {
      throw const EnvelopeFormatException('documento no válido');
    }
    if (remote.listId != identity.listId) {
      throw const EnvelopeWrongListException('el sobre es de otra lista');
    }
    if (syncProtocolOf(remote) == null) {
      throw const EnvelopeFormatException('documento de otro protocolo');
    }
    return _ref.read(v2FamilyLockProvider).run(() async {
      final lockedFloor = await _readSupportedFloor();
      if (await _usesEpochExchange(lockedFloor)) {
        throw const ExchangeLegacyFileException(
          'la familia ya no usa sobres sin firma: hay que volver a guardarlo '
          'desde un móvil actualizado',
        );
      }
      final latest = await familySnapshot(_ref);
      final latestIdentity = latest.identity;
      if (latestIdentity == null) {
        throw const NoFamilyException();
      }
      if (latestIdentity.listId != identity.listId) {
        throw const EnvelopeWrongListException('el sobre es de otra lista');
      }
      final local = await AppSyncV2Local.load(_ref);
      if (local == null &&
          await _ref.read(familyStoreProvider).readSyncV2() != null) {
        throw const ExchangeNotReadyException(
          'la familia v2 aún no está lista para importar',
        );
      }
      final sanitized = local != null
          ? await sanitizeExchangeDocFor(local, remote, floor: lockedFloor)
          : sanitizeSimpleExchangeDoc(
              localDoc: latest.doc,
              remote: remote,
              floor: lockedFloor,
            );
      return _controller.mergeRemoteWithinLock(
        sanitized,
        fromNode: opened.fromNode,
      );
    });
  }

  /// Importa un fichero `.gifthuddle` o `.regalos` decidiendo el formato por
  /// sus bytes (no por la extensión).
  Future<ImportSummary> importEnvelopeFile(XFile file) async {
    final size = await file.length();
    if (size > kMaxEnvelopeBytes) {
      throw const EnvelopeTooLargeException('sobre demasiado grande');
    }
    return importEnvelopeBytes(await file.readAsBytes());
  }

  /// Importa un sobre pegado como texto (enlace, fragmento o base64url).
  Future<ImportSummary> importFromText(String text) =>
      importEnvelopeBytes(parseShared(text));
}

class _Opened {
  const _Opened(this.fromNode, this.doc);

  final String fromNode;
  final Map<String, Object?> doc;
}

/// Descifra y descomprime fuera del hilo de la interfaz.
Future<_Opened> _openOffThread(
  Uint8List bytes,
  Uint8List keyBytes,
  String listId,
) => runTask(() async {
  final opened = await open(
    bytes,
    key: FamilyKey(keyBytes),
    expectedListId: listId,
    acceptFileVersion: true,
  );
  return _Opened(opened.header.fromNode, opened.doc);
});

/// El servicio de compartir.
final shareServiceProvider = Provider<ShareService>(ShareService.new);
