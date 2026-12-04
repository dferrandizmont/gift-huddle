import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/gift_delete_store.dart';
import 'package:regalos/features/family/domain/delete_impact.dart';

import '../helpers/memory_stores.dart';

class _DeleteFileStore extends MemoryFileStore {
  String? failWriting;
  String? failReading;
  String? failDeleting;
  void Function()? beforeFailedWrite;

  @override
  Future<Uint8List?> read(String name) async {
    if (failReading case final prefix? when name.startsWith(prefix)) {
      throw StateError('diario inaccesible');
    }
    return super.read(name);
  }

  @override
  Future<void> writeAtomic(String name, Uint8List bytes) async {
    final target = failWriting;
    if (target != null && name.startsWith(target)) {
      beforeFailedWrite?.call();
      throw StateError('disco lleno');
    }
    await super.writeAtomic(name, bytes);
  }

  @override
  Future<void> delete(String name) async {
    if (name == failDeleting) throw StateError('no se puede purgar el ámbito');
    await super.delete(name);
  }
}

const _aritz = Recipient(
  id: 'aritz',
  name: 'Aritz',
  colorIndex: 0,
  birthMonth: 3,
  birthDay: 14,
  archived: false,
);
const _nora = Recipient(
  id: 'nora',
  name: 'Nora',
  colorIndex: 1,
  archived: false,
);
const _us = Giver(
  id: 'us',
  name: 'Nosotros',
  colorIndex: 0,
  householdPays: true,
  archived: false,
);
const _tio = Occasion(
  id: 'seed-tio',
  kind: OccasionKind.tio,
  rawKind: 'tio',
  name: 'Tió',
  month: 12,
  day: 24,
  recurring: true,
  archived: false,
);

Gift _gift(
  String id,
  String recipient,
  String title, {
  String? giver,
  String? occasion,
  RequestedBy? by,
  int year = 2026,
}) => Gift(
  id: id,
  recipientId: recipient,
  title: title,
  giverId: giver,
  occasionId: occasion,
  status: GiftStatus.idea,
  rawStatus: 'idea',
  plannedCents: 1500,
  note: 'Nota de $title',
  url: 'https://example.com/$id',
  requestedBy: by,
  surprise: false,
  year: year,
);

void main() {
  late FakePhone phone;
  late FamilyController controller;
  late _DeleteFileStore files;

  Future<FamilyState> state() =>
      phone.container.read(familyControllerProvider.future);

  Future<FamilyState> reopen() async {
    phone.restart();
    controller = phone.container.read(familyControllerProvider.notifier);
    return state();
  }

  setUp(() async {
    files = _DeleteFileStore();
    phone = FakePhone(files: files);
    controller = phone.container.read(familyControllerProvider.notifier);
    await controller.createFamily(deviceName: 'Móvil');
    await controller.upsertRecipient(_aritz);
    await controller.upsertRecipient(_nora);
    await controller.upsertGiver(_us);
    await controller.upsertOccasion(_tio);
    await controller.ensureBirthdayOccasions();
    await controller.upsertGift(_gift('g1', 'aritz', 'Bici', giver: 'us'));
    await controller.upsertGift(
      _gift('g2', 'aritz', 'Libro', giver: 'us', occasion: 'seed-tio'),
    );
    await controller.upsertGift(
      _gift('g3', 'aritz', 'Puzle', year: 2025, giver: 'us'),
    );
    await controller.upsertGift(
      _gift(
        'g4',
        'nora',
        'Muñeca',
        giver: 'us',
        occasion: 'seed-tio',
        by: const RequestedByRecipient('aritz'),
      ),
    );
  });
  tearDown(() => phone.dispose());

  test(
    'borrar a una persona vacía sus deseos y conserva los que sugirió',
    () async {
      final initial = (await state()).doc;
      final remoteClock = HlcClock(node: 'remoto', last: initial.maxStamp);
      FamilyDoc withWish(
        FamilyDoc doc,
        String id,
        String recipient,
        String author,
      ) => doc.set(remoteClock, Collections.wishes, id, {
        'recipientId': recipient,
        'authorPersonId': author,
        'suggested': recipient != author,
        'title': id,
        'url': 'https://example.com/$id',
        'description': 'Descripción de $id',
        'year': 2026,
      });
      final before = withWish(
        withWish(
          withWish(initial, 'propio', 'aritz', 'aritz'),
          'sugerido',
          'aritz',
          'nora',
        ),
        'conservado',
        'nora',
        'aritz',
      );
      await controller.mergeRemote(before, fromNode: 'remoto');
      await controller.deleteRecipient('aritz');

      void expectDeletedWishes(FamilyDoc doc) {
        for (final id in ['propio', 'sugerido']) {
          final wish = doc.record(Collections.wishes, id)!;
          expect(wish.isDeleted, isTrue);
          expect(wish.hasTombstoneContent, isFalse);
          expect(validateWishRecord(wish), isNull);
        }
        expect(doc.wishesFor('nora').single.authorPersonId, 'aritz');
      }

      final deleted = (await state()).doc;
      expectDeletedWishes(deleted);
      final late = before.set(
        HlcClock(node: 'remoto', last: deleted.maxStamp),
        Collections.wishes,
        'propio',
        {'title': 'Bici roja', 'description': 'Con luces'},
      );
      await controller.mergeRemote(late, fromNode: 'remoto');
      expectDeletedWishes((await state()).doc);
      phone.restart();
      expectDeletedWishes((await state()).doc);
    },
  );

  test('el impacto cuenta regalos de todos los años y el cumpleaños', () async {
    final full = (await state()).fullView;
    final aritz = DeleteImpact.ofRecipient(full, 'aritz');
    expect(aritz.gifts, 3);
    expect(aritz.hasBirthday, isTrue);
    expect(DeleteImpact.ofRecipient(full, 'nora').hasBirthday, isFalse);
    expect(DeleteImpact.ofGiverAlias(full, 'us').gifts, 4);
    expect(DeleteImpact.ofOccasion(full, 'seed-tio').gifts, 2);
  });

  test('un deseo visible nuevo exige volver a confirmar el borrado', () async {
    final before = (await state()).doc;
    final clock = HlcClock(node: 'remoto', last: before.maxStamp);
    FamilyDoc addWish(FamilyDoc doc, String id, int year) =>
        doc.set(clock, Collections.wishes, id, {
          'recipientId': 'nora',
          'authorPersonId': 'nora',
          'suggested': false,
          'title': 'Patinete',
          'year': year,
        });
    final first = addWish(before, 'primero', 2025);
    await controller.mergeRemote(first, fromNode: 'remoto');
    final impact = await controller.recipientDeleteImpact('nora');
    expect(impact.wishes, 1);
    expect(impact.affectedWishIds, ['primero']);

    await controller.mergeRemote(
      addWish(first, 'segundo', 2026),
      fromNode: 'remoto',
    );
    await expectLater(
      controller.deleteRecipient('nora', expectedImpact: impact),
      throwsA(
        isA<DeleteImpactChanged>().having(
          (error) => error.current.affectedWishIds,
          'affectedWishIds',
          unorderedEquals(['primero', 'segundo']),
        ),
      ),
    );
    final doc = (await state()).doc;
    expect(doc.record(Collections.recipients, 'nora')!.isDeleted, isFalse);
    expect(doc.wishesFor('nora'), hasLength(2));
    await controller.deleteRecipient(
      'nora',
      expectedImpact: await controller.recipientDeleteImpact('nora'),
    );
    expect((await state()).doc.wishesFor('nora'), isEmpty);
  });

  test(
    'eliminar a una persona: lápida vacía, sus regalos y su cumpleaños',
    () async {
      await controller.deleteRecipient('aritz');
      final s = await state();
      final doc = s.doc;
      expect(s.fullView.recipients.map((r) => r.id), ['nora']);
      expect(s.fullView.allGifts.map((g) => g.id), ['g4']);
      expect(s.fullView.occasions.map((o) => o.id), ['seed-tio']);
      // Ninguna lápida conserva texto legible.
      for (final text in [
        'Aritz',
        'Bici',
        'Libro',
        'Puzle',
        'Nota de Bici',
        'Nota de Libro',
        'Nota de Puzle',
        'example.com/g1',
      ]) {
        expect(doc.canonicalJson(), isNot(contains(text)), reason: text);
      }
      for (final records in doc.collections.values) {
        for (final record in records.values) {
          expect(record.hasTombstoneContent, isFalse, reason: record.id);
        }
      }
      // El regalo de otra persona que había pedido Aritz pierde ese dato.
      expect(s.fullView.allGifts.single.requestedBy, isNull);
      expect(s.fullView.allGifts.single.title, 'Muñeca');
    },
  );

  test('eliminar a quien regala: sus regalos se quedan sin él', () async {
    await controller.deleteGiver('us');
    final s = await state();
    expect(s.fullView.givers, isEmpty);
    expect(s.fullView.allGifts, hasLength(4));
    expect(s.fullView.allGifts.every((g) => g.giverId == null), isTrue);
    expect(s.doc.canonicalJson(), isNot(contains('Nosotros')));
  });

  test('eliminar una ocasión: sus regalos se quedan sin ocasión', () async {
    await controller.deleteOccasion('seed-tio');
    final s = await state();
    expect(s.fullView.occasions.map((o) => o.id), ['birthday-aritz']);
    expect(s.fullView.allGifts, hasLength(4));
    expect(s.fullView.allGifts.every((g) => g.occasionId == null), isTrue);
    expect(s.doc.canonicalJson(), isNot(contains('Tió')));
  });

  test('eliminar dos veces o algo que no existe no escribe nada', () async {
    await controller.deleteGiver('us');
    final before = (await state()).doc.canonicalJson();
    await controller.deleteGiver('us');
    await controller.deleteGiver('nadie');
    await controller.deleteRecipient('nadie');
    await controller.deleteOccasion('nadie');
    expect((await state()).doc.canonicalJson(), before);
  });

  test(
    'una edición concurrente en otro móvil no resucita lo eliminado',
    () async {
      final original = (await state()).doc;
      await controller.deleteRecipient('aritz');
      // Otro móvil, sin haber recibido el borrado, edita a Aritz más tarde.
      final remote = original.set(
        HlcClock(node: 'remoto', last: (await state()).doc.maxStamp),
        Collections.recipients,
        'aritz',
        {'name': 'Aritz Martí', 'relation': 'Hijo'},
      );
      await controller.mergeRemote(remote, fromNode: 'remoto');
      final s = await state();
      expect(s.fullView.recipients.map((r) => r.id), ['nora']);
      expect(s.doc.record(Collections.recipients, 'aritz')!.isDeleted, isTrue);
      expect(s.doc.canonicalJson(), isNot(contains('Aritz Martí')));
      expect(s.doc.canonicalJson(), isNot(contains('Hijo')));
    },
  );

  test(
    'al cargar, las lápidas antiguas con contenido se vacían y se guardan',
    () async {
      // Un guardado de la versión anterior: lápida con su contenido.
      final stored = (await state()).doc;
      final legacy = FamilyDoc.fromJson({
        ...stored.toJson(),
        'c': {
          ...(stored.toJson()['c'] as Map<String, Object?>),
          Collections.givers: {
            ...((stored.toJson()['c']
                    as Map<String, Object?>)[Collections.givers]
                as Map<String, Object?>),
            'us': {
              'name': [
                'Nosotros',
                Hlc(millis: 1, counter: 0, node: 'x').pack(),
              ],
              'deleted': [true, Hlc(millis: 2, counter: 0, node: 'x').pack()],
            },
          },
        },
      });
      expect(
        legacy.record(Collections.givers, 'us')!.hasTombstoneContent,
        isTrue,
      );
      await phone.container.read(familyStoreProvider).saveDoc(legacy);
      phone.restart();
      final s = await state();
      expect(s.doc.canonicalJson(), isNot(contains('Nosotros')));
      expect(s.fullView.givers, isEmpty);
      phone.restart();
      expect((await state()).doc.canonicalJson(), s.doc.canonicalJson());
    },
  );

  test('al cargar, el vaciado de una lápida antigua gana por marca', () async {
    final stored = (await state()).doc;
    final old = Hlc(millis: 5, counter: 0, node: 'x').pack();
    final json = stored.toJson();
    final collections = json['c'] as Map<String, Object?>;
    final legacy = FamilyDoc.fromJson({
      ...json,
      'c': {
        ...collections,
        Collections.gifts: {
          ...(collections[Collections.gifts] as Map<String, Object?>),
          'g1': {
            'surprise': [true, old],
            'requestedBy': [
              {'recipientId': 'nora'},
              old,
            ],
            'deleted': [true, old],
          },
        },
      },
    });
    await phone.container.read(familyStoreProvider).saveDoc(legacy);
    phone.restart();
    final record = (await state()).doc.record(Collections.gifts, 'g1')!;
    expect(record.hasTombstoneContent, isFalse);
    // Marcas nuevas: más recientes que las del contenido que traía la lápida.
    expect(record.field('surprise')!.stamp.millis, greaterThan(5));
    expect(record.field('requestedBy')!.stamp.millis, greaterThan(5));
  });

  test('un regalo creado después del borrado de su persona no se ve', () async {
    final original = (await state()).doc;
    await controller.deleteRecipient('aritz');
    final stamp = (await state()).doc.maxStamp;
    // Otro móvil, sin haber recibido el borrado, crea un regalo para Aritz y
    // un cumpleaños suyo con otro id.
    final remote = original
        .set(HlcClock(node: 'remoto', last: stamp), Collections.gifts, 'g9', {
          'recipientId': 'aritz',
          'title': 'Cohete',
          'status': 'idea',
          'surprise': false,
          'year': 2026,
        })
        .set(
          HlcClock(node: 'remoto', last: stamp),
          Collections.occasions,
          'b-extra',
          {
            'kind': 'birthday',
            'name': '',
            'month': 3,
            'day': 14,
            'recurring': true,
            'recipientId': 'aritz',
            'archived': false,
          },
        );
    await controller.mergeRemote(remote, fromNode: 'remoto');
    final s = await state();
    expect(s.fullView.allGifts.map((g) => g.id), ['g4']);
    expect(s.view.gifts.map((g) => g.id), ['g4']);
    expect(s.fullView.occasions.map((o) => o.id), ['seed-tio']);
  });

  test('guardar un regalo de una persona eliminada no escribe nada', () async {
    await controller.deleteRecipient('aritz');
    final before = (await state()).doc.canonicalJson();
    expect(
      await controller.upsertGift(_gift('g9', 'aritz', 'Cohete')),
      isFalse,
    );
    expect(await controller.upsertGift(_gift('g1', 'aritz', 'Otra')), isFalse);
    expect(await controller.setGiftStatus('g1', GiftStatus.bought), isFalse);
    expect(await controller.upsertGift(_gift('g8', 'nora', 'Tren')), isTrue);
    final after = (await state()).doc;
    expect(after.record(Collections.gifts, 'g9'), isNull);
    expect(after.canonicalJson(), isNot(equals(before)));
    expect(after.canonicalJson(), isNot(contains('Otra')));
  });

  test('guardar sin cambios sigue contando como guardado', () async {
    final s = await state();
    final g4 = s.fullView.allGifts.firstWhere((g) => g.id == 'g4');
    expect(await controller.upsertGift(g4, original: g4), isTrue);
  });

  test('personas y ocasiones archivadas cuentan igual en el impacto', () async {
    await controller.archiveRecipient('nora');
    await controller.archiveOccasion('seed-tio');
    final full = (await state()).fullView;
    expect(DeleteImpact.ofRecipient(full, 'nora').gifts, 1);
    expect(DeleteImpact.ofOccasion(full, 'seed-tio').gifts, 2);
    expect(DeleteImpact.ofRecipient(full, 'aritz').hasRequests, isTrue);
    expect(DeleteImpact.ofRecipient(full, 'nora').hasRequests, isFalse);
    expect(DeleteImpact.ofGiverAlias(full, 'us').paysFromHousehold, isTrue);
    await controller.deleteRecipient('nora');
    await controller.deleteOccasion('seed-tio');
    final after = (await state()).fullView;
    expect(after.allGifts.where((g) => g.recipientId == 'nora'), isEmpty);
    expect(after.allGifts.every((g) => g.occasionId != 'seed-tio'), isTrue);
  });

  group('borrar un regalo con Deshacer', () {
    test('las ediciones de un regalo común esperan a Deshacer', () async {
      final gift = (await state()).fullView.allGifts.firstWhere(
        (g) => g.id == 'g1',
      );
      expect(await controller.deleteGiftWithUndo(gift.id), isTrue);
      expect(
        await controller.setGiftStatus(gift.id, GiftStatus.bought),
        isFalse,
      );
      expect(
        await controller.setGiftGiver(gift.id, null),
        GiftWriteResult.giftUnavailable,
      );
      expect(await controller.upsertGift(gift, original: gift), isFalse);
      expect(await controller.undoDeleteGift(gift.id), isTrue);
      expect(
        await controller.setGiftStatus(gift.id, GiftStatus.bought),
        isTrue,
      );
      await controller.flushPendingDeletes();
      expect(
        (await reopen()).doc.record(Collections.gifts, gift.id)!['status'],
        'bought',
      );
    });

    test('la familia abre y descarta un diario dañado', () async {
      expect(await controller.deleteGiftWithUndo('g1'), isTrue);
      final journal = files.files.keys.singleWhere(
        (name) => name.startsWith('family.giftDeletes.'),
      );
      files.files[journal] = Uint8List.fromList([0]);
      expect(
        (await reopen()).doc.record(Collections.gifts, 'g1')!.isDeleted,
        isFalse,
      );
      expect(files.files, isNot(contains(journal)));
      expect(await controller.undoDeleteGift('g1'), isFalse);
      expect(await controller.deleteGiftWithUndo('g1'), isTrue);
    });

    test('la familia abre y conserva un diario inaccesible', () async {
      var now = clock.now();
      await withClock(Clock(() => now), () async {
        expect(await controller.deleteGiftWithUndo('g1'), isTrue);
        final journal = files.files.keys.singleWhere(
          (name) => name.startsWith('family.giftDeletes.'),
        );
        final bytes = Uint8List.fromList(files.files[journal]!);
        files.failReading = journal;
        expect(
          (await reopen()).doc.record(Collections.gifts, 'g1')!.isDeleted,
          isFalse,
        );
        await expectLater(
          controller.deleteGiftWithUndo('g2'),
          throwsA(isA<GiftDeleteJournalUnavailable>()),
        );
        expect(
          await controller.setGiftStatus('g1', GiftStatus.bought),
          isFalse,
        );
        expect(files.files[journal], bytes);

        files.failReading = null;
        now = now.add(FamilyController.undoWindow);
        await controller.flushPendingDeletes(expiredOnly: true);
        final saved = (await reopen()).doc;
        expect(saved.record(Collections.gifts, 'g1')!.isDeleted, isTrue);
        expect(saved.record(Collections.gifts, 'g2')!.isDeleted, isFalse);
      });
    });

    test('al reabrir se acota el plazo si se atrasó el reloj', () async {
      var now = DateTime(2026, 11, 9);
      await withClock(Clock(() => now), () async {
        expect(await controller.deleteGiftWithUndo('g1'), isTrue);
        now = now.subtract(const Duration(hours: 1));
        await reopen();
        final shortened = now.add(FamilyController.undoWindow);
        expect(
          (await controller.visiblePendingGiftDeletes(reopenedOnly: true))['g1'],
          shortened,
        );
        now = now.add(const Duration(seconds: 3));
        await reopen();
        expect((await controller.visiblePendingGiftDeletes(reopenedOnly: true))['g1'], shortened);
        now = shortened;
        expect(await controller.undoDeleteGift('g1'), isFalse);
        await controller.flushPendingDeletes(expiredOnly: true);
        expect(
          (await state()).doc.record(Collections.gifts, 'g1')!.isDeleted,
          isTrue,
        );
      });
    });

    test(
      'un guardado de intención fallido y lento intenta escribir la lápida',
      () async {
        var now = DateTime(2026, 11, 9);
        await withClock(Clock(() => now), () async {
          files.failWriting = 'family.giftDeletes.';
          files.beforeFailedWrite = () =>
              now = now.add(FamilyController.undoWindow);
          expect(await controller.deleteGiftWithUndo('g1'), isTrue);
          expect(await controller.visibleGiftDeleteDeadline('g1'), isNull);
          expect(
            (await reopen()).doc.record(Collections.gifts, 'g1')!.isDeleted,
            isTrue,
          );
        });
      },
    );

    test('sigue visible y se puede deshacer al reabrir', () async {
      final before = (await state()).doc.canonicalJson();
      expect(await controller.deleteGiftWithUndo('g1'), isTrue);
      final s = await state();
      expect(s.view.gifts.map((g) => g.id), contains('g1'));
      expect(s.fullView.allGifts.map((g) => g.id), contains('g1'));
      expect(s.doc.canonicalJson(), before);
      expect((await reopen()).doc.canonicalJson(), before);
      expect(await controller.deleteGiftWithUndo('g1'), isFalse);
      expect(await controller.undoDeleteGift('g1'), isTrue);
      final back = await reopen();
      expect(back.view.gifts.map((g) => g.id), contains('g1'));
      expect(back.doc.canonicalJson(), before);
      expect(await controller.undoDeleteGift('g1'), isFalse);
    });

    test('al confirmar se escribe la lápida vacía', () async {
      await controller.deleteGiftWithUndo('g1');
      await controller.flushPendingDeletes();
      final s = await state();
      expect(s.hiddenGiftIds, isEmpty);
      final record = s.doc.record(Collections.gifts, 'g1')!;
      expect(record.isDeleted, isTrue);
      expect(record.hasTombstoneContent, isFalse);
      expect(s.doc.canonicalJson(), isNot(contains('Bici')));
      expect(await controller.undoDeleteGift('g1'), isFalse);
      phone.restart();
      expect(
        (await state()).doc.record(Collections.gifts, 'g1')!.isDeleted,
        isTrue,
      );
    });

    test('Deshacer conserva una lápida recibida mientras esperaba', () async {
      expect(await controller.deleteGiftWithUndo('g1'), isTrue);
      final before = (await state()).doc;
      final remote = before.delete(
        HlcClock(node: 'remoto', last: before.maxStamp),
        Collections.gifts,
        'g1',
      );
      await controller.mergeRemote(remote, fromNode: 'remoto');
      expect(await controller.undoDeleteGift('g1'), isFalse);
      final saved = (await reopen()).doc;
      expect(saved.record(Collections.gifts, 'g1')!.isDeleted, isTrue);
      expect(await controller.visibleGiftDeleteDeadline('g1'), isNull);
    });

    test('un regalo que no existe o ya está borrado no se aplaza', () async {
      expect(await controller.deleteGiftWithUndo('nadie'), isFalse);
      await controller.deleteGift('g1');
      expect(await controller.deleteGiftWithUndo('g1'), isFalse);
    });

    test(
      'una fusión mientras espera no escribe ni pierde el borrado',
      () async {
        await controller.deleteGiftWithUndo('g1');
        final remote = (await state()).doc.set(
          HlcClock(node: 'remoto', last: (await state()).doc.maxStamp),
          Collections.gifts,
          'g2',
          {'note': 'Nueva nota'},
        );
        await controller.mergeRemote(remote, fromNode: 'remoto');
        var s = await state();
        expect(s.view.gifts.map((g) => g.id), contains('g1'));
        await controller.flushPendingDeletes();
        s = await state();
        expect(s.doc.record(Collections.gifts, 'g1')!.isDeleted, isTrue);
        expect(s.doc.record(Collections.gifts, 'g2')!['note'], 'Nueva nota');
      },
    );

    test(
      'un fallo del registro conserva la última intención confirmada',
      () async {
        files.failWriting = 'family.giftDeletes.';
        await expectLater(
          controller.deleteGiftWithUndo('g1'),
          throwsStateError,
        );
        expect((await reopen()).view.gifts.map((g) => g.id), contains('g1'));
        expect(await controller.undoDeleteGift('g1'), isFalse);

        files.failWriting = null;
        expect(await controller.deleteGiftWithUndo('g2'), isTrue);
        expect(await controller.deleteGiftWithUndo('g1'), isTrue);
        files.failWriting = 'family.giftDeletes.';
        await expectLater(controller.undoDeleteGift('g1'), throwsStateError);
        expect(await controller.visibleGiftDeleteDeadline('g1'), isNotNull);
        // The failed save is reported, but the live timer may no longer delete.
        await expectLater(
          controller.flushPendingDeletes(expiredOnly: true),
          throwsStateError,
        );
        expect((await state()).view.gifts.map((g) => g.id), contains('g1'));
        files.failWriting = null;
        await controller.flushPendingDeletes();
        final saved = (await reopen()).doc;
        expect(saved.record(Collections.gifts, 'g1')!.isDeleted, isFalse);
        expect(saved.record(Collections.gifts, 'g2')!.isDeleted, isTrue);
        expect(await controller.undoDeleteGift('g1'), isFalse);
      },
    );

    test(
      'una edición no se confirma si Deshacer falla y la app se cierra',
      () async {
        var now = clock.now();
        await withClock(Clock(() => now), () async {
          final original = (await state()).fullView.allGifts.singleWhere(
            (gift) => gift.id == 'g1',
          );
          expect(await controller.deleteGiftWithUndo('g1'), isTrue);
          files.failWriting = 'family.giftDeletes.';
          await expectLater(controller.undoDeleteGift('g1'), throwsStateError);
          final edited = _gift('g1', 'aritz', 'Patinete', giver: 'us');
          expect(
            await controller.upsertGift(edited, original: original),
            isFalse,
          );
          expect(
            await controller.setGiftGiver('g1', null),
            GiftWriteResult.giftUnavailable,
          );
          expect(
            (await state()).doc.record(Collections.gifts, 'g1')!['title'],
            original.title,
          );

          files.failWriting = null;
          now = now.add(FamilyController.undoWindow);
          await reopen();
          await controller.flushPendingDeletes(expiredOnly: true);
          expect(
            (await state()).doc.record(Collections.gifts, 'g1')!.isDeleted,
            isTrue,
          );
        });
      },
    );

    test(
      'Deshacer se guarda aunque una purga pendiente siga fallando',
      () async {
        var now = clock.now();
        await withClock(Clock(() => now), () async {
          expect(await controller.deleteGiftWithUndo('g1'), isTrue);
          final store = phone.container.read(familyStoreProvider);
          final before = (await state()).doc;
          await store.saveScope('nora', FamilyDoc.empty(before.listId));
          files.failDeleting = 'family.scope.nora';
          final remote = before.delete(
            HlcClock(node: 'remote', last: before.maxStamp),
            Collections.recipients,
            'nora',
          );
          await expectLater(
            controller.mergeRemote(remote, fromNode: 'remote'),
            throwsStateError,
          );
          expect(
            (await state()).doc
                .record(Collections.recipients, 'nora')!
                .isDeleted,
            isTrue,
          );
          expect(await controller.undoDeleteGift('g1'), isTrue);
          expect(files.files, contains('family.scope.nora'));

          files.failDeleting = null;
          now = now.add(FamilyController.undoWindow);
          await reopen();
          await controller.flushPendingDeletes(expiredOnly: true);
          expect(
            (await state()).doc.record(Collections.gifts, 'g1')!.isDeleted,
            isFalse,
          );
          expect(files.files, isNot(contains('family.scope.nora')));
        });
      },
    );

    test('un guardado fallido se reintenta al reabrir pasado el plazo', () async {
      var now = clock.now();
      await withClock(Clock(() => now), () async {
        expect(await controller.deleteGiftWithUndo('g1'), isTrue);
        files.failWriting = 'family.doc';
        await expectLater(controller.flushPendingDeletes(), throwsStateError);
        expect((await state()).view.gifts.map((g) => g.id), contains('g1'));
        now = now.add(FamilyController.undoWindow);
        files.failWriting = null;

        await reopen();
        expect(await controller.undoDeleteGift('g1'), isFalse);
        await controller.flushPendingDeletes(expiredOnly: true);
        final saved = (await reopen()).doc.record(Collections.gifts, 'g1')!;
        expect(saved.isDeleted, isTrue);
        expect(saved.hasTombstoneContent, isFalse);
      });
    });

    test('reabrir tras fallar la limpieza no vuelve a escribir la lápida', () async {
      expect(await controller.deleteGiftWithUndo('g1'), isTrue);
      files.failWriting = 'family.giftDeletes.';
      await expectLater(controller.flushPendingDeletes(), throwsStateError);
      final before = (await state()).doc.canonicalJson();
      expect((await reopen()).view.gifts.map((g) => g.id), isNot(contains('g1')));
      files.failWriting = null;
      expect(await controller.undoDeleteGift('g1'), isFalse);
      await controller.flushPendingDeletes();
      expect((await reopen()).doc.canonicalJson(), before);
    });
  });
}
