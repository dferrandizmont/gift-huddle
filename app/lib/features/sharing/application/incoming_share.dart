import 'dart:async';

import '../../../core/platform/link_source.dart';
import '../../../core/platform/document_exchange.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/sync/envelope.dart';
import '../../../core/sync/exchange_file.dart';
import '../../../core/sync/recovery_file.dart' show isRecoveryFile;
import '../../family/domain/family_errors.dart';
import '../../groups/application/groups_view_provider.dart'
    show hasSeveralGroupsProvider;
import '../../sync/application/family_snapshot.dart';
import '../../sync/application/recovery_file_flow.dart';
import 'share_service.dart';

export '../../../core/platform/document_exchange.dart' show kIncomingChannel;

/// Lo que pasó al recibir un sobre desde fuera de la app.
sealed class IncomingShareEvent {
  const IncomingShareEvent();
}

/// Se importó un sobre.
final class IncomingImported extends IncomingShareEvent {
  /// Crea el evento.
  const IncomingImported(this.summary);

  /// Qué cambió.
  final ImportSummary summary;
}

/// No se pudo importar. [error] es una excepción tipada: `EnvelopeException`,
/// `NoFamilyException`, `ImportClockDriftException`...
final class IncomingFailed extends IncomingShareEvent {
  /// Crea el evento.
  const IncomingFailed(this.error);

  /// El error.
  final Object error;
}

/// Una copia que espera a la persona antes de combinarse, porque puede borrar:
/// confirma, y con varios grupos en el móvil dice además a cuál va. Todavía no
/// se ha abierto ni ha tocado nada.
final class IncomingNeedsGroup extends IncomingShareEvent {
  /// Crea el evento.
  const IncomingNeedsGroup({required this.copy, required this.listId});

  /// Los bytes.
  final Uint8List copy;

  /// La lista que dice ser, sin comprobar.
  final String listId;
}

/// La lista que dice llevar una copia o un fichero de intercambio, sin
/// comprobar nada más. Lanza una `EnvelopeException` si no es ni una cosa ni
/// la otra.
String listIdOfCopy(Uint8List copy) => detectExchangeFileFormat(copy).isSimple
    ? peekHeader(copy, acceptFileVersion: true).listId
    : ExchangeFile.parse(copy).listId;

/// El texto del sobre de un enlace `https://<host>/s#...`, o `null` si el
/// enlace no es de Gift Huddle.
String? shareTextFromUri(Uri uri) {
  if (uri.scheme != 'https' || uri.host != kShareHost || uri.path != '/s') {
    return null;
  }
  return uri.fragment.isEmpty ? null : uri.fragment;
}

/// Recibe sobres que llegan de fuera (fichero `.gifthuddle` o `.regalos`
/// abierto desde otra app, o enlace) y los importa decidiendo el formato por
/// los bytes, nunca por la extensión. El último resultado queda en el estado
/// hasta que la interfaz lo consume con [consume].
///
/// Antes del importador, un distribuidor por la magia «GHK» manda los ficheros
/// de recuperación (ADR 0008) a `recoveryFileProvider`, sin derivar ni ir a
/// la red; no generan [IncomingShareEvent]. El resto pasa por
/// `ShareService.importEnvelopeBytes`, que acepta `RG 1`, `RG 3` y `RX 1/2`
/// según el modo de la familia y rechaza `RG 4` y formatos inválidos sin
/// modificar la lista local.
class IncomingShareController extends Notifier<IncomingShareEvent?> {
  StreamSubscription<String>? _links;

  /// What has not been told yet, in order; the state is the first one. A copy
  /// that waits for its group is never replaced by what comes after it. As
  /// many as the phone keeps outside at most (`ExternalInbox`).
  final _untold = <IncomingShareEvent>[];
  static const _maxCopies = 4;

  @override
  IncomingShareEvent? build() {
    _untold.clear();
    final exchange = ref.read(documentExchangeProvider);
    ref.onDispose(() {
      exchange.stopReceiving();
      _links?.cancel();
    });
    unawaited(_start());
    return null;
  }

  Future<void> _start() async {
    final exchange = ref.read(documentExchangeProvider);
    await exchange.startReceiving(_importBytes);
    if (!ref.mounted) return;
    try {
      _links = ref
          .read(linkSourceProvider)
          .links
          .listen(_onLink, onError: (Object _) {});
    } on MissingPluginException {
      // Sin plugin de enlaces.
    }
  }

  void _onLink(String link) {
    final uri = Uri.tryParse(link);
    if (uri == null) {
      return;
    }
    final text = shareTextFromUri(uri);
    if (text != null) {
      unawaited(_receive(() => parseShared(text)));
    }
  }

  Future<void> _importBytes(Uint8List bytes) async {
    if (!ref.mounted) return;
    if (isRecoveryFile(bytes)) {
      return ref.read(recoveryFileProvider.notifier).receive(bytes);
    }
    return _receive(() => bytes);
  }

  /// A copy can delete, so the person is asked before it is merged; with
  /// several groups, also where it goes. With a single group, one from another
  /// list is refused at once, without asking.
  Future<void> _receive(Uint8List Function() read) async {
    try {
      final copy = read();
      if (!ref.read(hasSeveralGroupsProvider)) {
        String? listId;
        try {
          listId = listIdOfCopy(copy);
        } on Exception {
          // Lo que no se lee lo rechaza el importador, con su motivo.
        }
        final own = listId == null
            ? null
            : (await familySnapshot(ref)).identity?.listId;
        if (!ref.mounted) return;
        if (listId == null || own != listId) return await importConfirmed(copy);
        _tell(IncomingNeedsGroup(copy: copy, listId: listId));
        return;
      }
      _tell(IncomingNeedsGroup(copy: copy, listId: listIdOfCopy(copy)));
    } on Object catch (error) {
      if (ref.mounted) _tell(IncomingFailed(error));
    }
  }

  void _tell(IncomingShareEvent event) {
    if (event is IncomingNeedsGroup) {
      final copies = _untold.whereType<IncomingNeedsGroup>();
      if (copies.length >= _maxCopies) {
        _untold.remove(copies.first);
        ref.read(onIncomingCopyRejectedProvider)?.call();
      }
    } else if (_untold.lastOrNull case IncomingImported() || IncomingFailed()) {
      // Of what has already happened, the last one is enough.
      _untold.removeLast();
    }
    _untold.add(event);
    state = _untold.first;
  }

  /// The group is no longer the open one: the copies that nobody has been
  /// asked about go on waiting, in order, for the one that is.
  List<Uint8List> takeWaiting() {
    final copies = [
      for (final event in _untold)
        if (event is IncomingNeedsGroup) event.copy,
    ];
    if (copies.isNotEmpty) {
      _untold.removeWhere((event) => event is IncomingNeedsGroup);
      state = _untold.firstOrNull;
    }
    return copies;
  }

  /// A copy whose group the person has just confirmed. It is still checked
  /// against the list of this family before anything is merged.
  Future<void> importConfirmed(Uint8List copy) =>
      _run(() => ref.read(shareServiceProvider).importEnvelopeBytes(copy));

  Future<void> _run(Future<ImportSummary> Function() import) async {
    try {
      final summary = await import();
      if (!ref.mounted) return;
      _tell(IncomingImported(summary));
    } on Object catch (error) {
      if (!ref.mounted) return;
      _tell(IncomingFailed(error));
    }
  }

  /// La interfaz ya mostró el resultado: pasa al siguiente, si lo hay.
  void consume() {
    if (_untold.isNotEmpty) _untold.removeAt(0);
    state = _untold.firstOrNull;
  }
}

final onIncomingCopyRejectedProvider = Provider<void Function()?>((_) => null);

/// Receptor de sobres externos. Se lee una vez al arrancar (`main.dart`).
final incomingShareProvider =
    NotifierProvider<IncomingShareController, IncomingShareEvent?>(
      IncomingShareController.new,
    );
