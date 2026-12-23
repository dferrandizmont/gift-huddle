// SOLO PARA DESARROLLO. Punto de entrada de las capturas de tienda y de la
// web: la app MÓVIL con una familia de muestra en memoria, sin red y sin
// asistente inicial. No lo importa nada de la app: se compila con
// `-t lib/dev/main_store_demo.dart` (ver README.md).
//
// `--dart-define=DEMO_LOCALE=es|ca|en` fija el idioma (y el de los datos); el
// tema sigue al del sistema (`adb shell cmd uimode night yes|no`).
import 'dart:io' show File;
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart'
    show SystemChrome, SystemUiMode, SystemUiOverlay;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:path_provider/path_provider.dart';
import 'package:regalos/app/app.dart';
import 'package:regalos/app/licenses.dart';
import 'package:regalos/core/platform/mobile_cryptography.dart';
import 'package:regalos/core/prefs/shared_preferences_provider.dart';
import 'package:regalos/core/sync/access_policy.dart';
import 'package:regalos/core/sync/common_envelope_v4.dart' show CommonKeyMode;
import 'package:regalos/core/sync/envelope.dart' show kCommonEnvelopeV4Version;
import 'package:regalos/core/sync/family_doc.dart';
import 'package:regalos/core/sync/hlc.dart';
import 'package:regalos/core/sync/model.dart';
import 'package:regalos/core/sync/pairing_v2.dart';
import 'package:regalos/core/sync/protected_doc.dart';
import 'package:regalos/core/sync/wish.dart';
import 'package:regalos/core/sync/wish_author.dart';
import 'package:regalos/core/sync/wish_plan.dart';
import 'package:regalos/features/family/application/authorized_projection_task.dart';
import 'package:regalos/features/family/application/family_controller.dart';
import 'package:regalos/features/family/application/protection_providers.dart';
import 'package:regalos/features/family/application/wish_providers.dart';
import 'package:regalos/features/family/data/device_keys_store.dart';
import 'package:regalos/features/family/data/family_store.dart';
import 'package:regalos/features/family/data/storage_memory.dart';
import 'package:regalos/features/family/data/storage_providers.dart';
import 'package:regalos/features/lock/application/lock_controller.dart';
import 'package:regalos/features/settings/application/appearance_provider.dart';
import 'package:regalos/features/sync/application/sync_controller.dart'
    show localRegistryReadProvider, localRegistryViewProvider;
import 'package:regalos/features/sync/data/sync_config.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'perf_probe.dart';

const String _defineLang = String.fromEnvironment(
  'DEMO_LOCALE',
  defaultValue: 'es',
);

/// Con un solo binario para todos los idiomas (capturas de iOS): el simulador
/// lee dos ficheros sueltos de la carpeta Documents de la app (`demo_locale`,
/// con `es`, `ca` o `en`, y `demo_lock`, con `true`), que el script de capturas
/// escribe antes de lanzarla (`Platform.environment` llega vacío en iOS). El
/// `--dart-define` manda si se da.
final Map<String, String> _flags = {};

Future<void> _loadFlags() async {
  if (kIsWeb) return;
  final dir = await getApplicationDocumentsDirectory();
  for (final name in const ['demo_locale', 'demo_lock']) {
    final file = File('${dir.path}/$name');
    if (file.existsSync()) _flags[name] = file.readAsStringSync().trim();
  }
}

String get _lang {
  if (_defineLang != 'es') return _defineLang;
  final value = _flags['demo_locale'];
  return value == 'ca' || value == 'en' ? value! : _defineLang;
}

/// `--dart-define=DEMO_LOCK=true` (o el fichero `demo_lock`): la app arranca
/// bloqueada con un PIN de muestra (para la captura de privacidad: la pantalla
/// de bloqueo no enseña ningún dato de la familia).
const bool _defineLock = bool.fromEnvironment('DEMO_LOCK');
bool get _lock => _defineLock || _flags['demo_lock'] == 'true';

int get _i => _lang == 'ca' ? 1 : (_lang == 'en' ? 2 : 0);

/// Quien regala: [es, ca, en].
const Map<String, List<String>> _giverNames = {
  'us': ['Nosotros', 'Nosaltres', 'Us'],
  'grand': ['Abuelos', 'Avis', 'Grandma'],
  'giver-aritz': ['Aritz', 'Aritz', 'Aritz'],
  'giver-leo': ['Leo', 'Leo', 'Leo'],
};

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Capturas de tienda sin la barra de gestos de Android, que cruzaba la
  // última fila en tablet; la barra de estado (hora y batería) se queda.
  if (!kIsWeb) {
    await SystemChrome.setEnabledSystemUIMode(
      SystemUiMode.manual,
      overlays: const [SystemUiOverlay.top],
    );
  }
  enableMobileCryptography();
  await _loadFlags();
  registerAppLicenses();
  if (!_perfPersist) {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({
      'locale': _lang,
      AppearanceNotifier.themeModeKey: ThemeMode.system.name,
    });
  }
  final prefs = await SharedPreferences.getInstance();
  final observer = PerfObserver();
  final ProviderContainer container;
  if (_perfPersist && prefs.getBool(_seededKey) == true) {
    // Arranque de verdad: nada se siembra, todo se lee del móvil.
    container = _memoryPhone(prefs, persist: true, observers: [observer]);
  } else {
    if (_perfPersist) {
      await prefs.setString('locale', _lang);
      await prefs.setBool('tour_seen', true);
    }
    container = await createStoreDemo(
      prefs,
      lock: _lock,
      persist: _perfPersist,
      observers: [observer],
    );
    if (_perfPersist) await prefs.setBool(_seededKey, true);
  }
  PerfProbe(observer, onSync: () => _syncTouch(container)).install();
  // Perfilado (30-11): `DEMO_SYNC_ON_UNLOCK=true` imita una sincronización
  // que trae un cambio justo al desbloquear: 60 ms después, toca un regalo.
  if (const bool.fromEnvironment('DEMO_SYNC_ON_UNLOCK')) {
    container.listen(lockControllerProvider, (prev, next) {
      final was = prev?.value?.locked ?? true;
      final now = next.value?.locked ?? true;
      if (was && !now) {
        Future<void>.delayed(const Duration(milliseconds: 60), () async {
          final took = await _syncTouch(container);
          debugPrint('PERF sync-touch: ${took.inMilliseconds} ms');
        });
      }
    });
  }
  runApp(
    UncontrolledProviderScope(container: container, child: const RegalosApp()),
  );
}

var _syncTouches = 0;

/// Imita una sincronización que trae un regalo cambiado de Nora.
Future<Duration> _syncTouch(ProviderContainer container) async {
  final sw = Stopwatch()..start();
  final c = container.read(familyControllerProvider.notifier);
  final FamilyState current =
      container.read(familyControllerProvider).value ??
      await container.read(familyControllerProvider.future);
  final node = current.identity!.node;
  const id = 'perf-sync-touch';
  await c.mergeRemote(
    FamilyDoc.empty(current.doc.listId).set(
      HlcClock(node: node, last: current.doc.maxStamp),
      Collections.gifts,
      id,
      Gift(
        id: id,
        recipientId: 'nora',
        title: 'Cambio de sincronización ${_syncTouches++}',
        status: GiftStatus.idea,
        rawStatus: GiftStatus.idea.name,
        surprise: false,
        year: 2026,
      ).toFields(),
    ),
    fromNode: node,
  );
  return sw.elapsed;
}

ProviderContainer _memoryPhone(
  SharedPreferences prefs, {
  List<Override> overrides = const [],
  bool persist = false,
  List<ProviderObserver> observers = const [],
}) => ProviderContainer(
  retry: familyRetry,
  observers: observers,
  overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    // Sin servidor de sincronización: ninguna petición de red.
    syncHostProvider.overrideWithValue(''),
    if (!persist) secretStoreProvider.overrideWithValue(MemorySecretStore()),
    if (kIsWeb)
      deviceKeysStoreProvider.overrideWith((ref) {
        return DeviceKeysStore(ref.watch(secretStoreProvider), enabled: true);
      }),
    if (!persist) fileStoreProvider.overrideWithValue(MemoryFileStore()),
    ...overrides,
  ],
);

/// Siembra la misma demo que arranca [main], también para pruebas sin pantalla.
Future<ProviderContainer> createStoreDemo(
  SharedPreferences prefs, {
  int people = _perfPeople,
  int scale = _perfScale,
  int protect = _perfProtect,
  bool lock = false,
  bool persist = false,
  List<ProviderObserver> observers = const [],
}) async {
  final extra = max(people - 3, protect);
  final container = _memoryPhone(
    prefs,
    persist: persist,
    observers: observers,
    overrides: [
      // La lista de Nora vista desde otro móvil, con un deseo cogido por Aritz.
      if (!persist) wishPlanRowsProvider.overrideWith(_wishRows),
      // `DEMO_SECRET=N` simula la pantalla en una demo sin protección real.
      if (protect <= 0 && _perfSecret > 0)
        secretBlocksProvider.overrideWithValue([
          for (var i = 0; i < _perfSecret && i < extra; i++)
            SecretBlock(_perfPersonId(i)),
        ]),
    ],
  );
  try {
    await _seed(container, extra: extra, scale: scale, protect: protect);
    final controller = container.read(lockControllerProvider.notifier);
    if (lock) {
      await controller.setPin('2468');
      await controller.lockNow();
    } else {
      await controller.skipSetup();
    }
    if (protect > 0) await _measureUnlockPath(container);
    return container;
  } catch (_) {
    container.dispose();
    rethrow;
  }
}

Future<void> _seed(
  ProviderContainer container, {
  required int extra,
  required int scale,
  required int protect,
}) async {
  final c = container.read(familyControllerProvider.notifier);
  await c.createFamily(deviceName: 'Demo');
  const people = <Recipient>[
    Recipient(
      id: 'aritz',
      name: 'Aritz',
      colorIndex: 0,
      birthMonth: 3,
      birthDay: 14,
      birthYear: 2019,
      archived: false,
    ),
    Recipient(
      id: 'nora',
      name: 'Nora',
      colorIndex: 4,
      birthMonth: 12,
      birthDay: 2,
      birthYear: 2022,
      archived: false,
    ),
    Recipient(
      id: 'leo',
      name: 'Leo',
      colorIndex: 3,
      birthMonth: 2,
      birthDay: 9,
      birthYear: 2024,
      archived: false,
    ),
  ];
  for (final p in people) {
    await c.upsertRecipient(p);
  }
  // Perfilado (30-11): `DEMO_PEOPLE=N` completa hasta N personas con nombres
  // de relleno, cada una con unos regalos, para parecerse a una familia real.
  for (var i = 0; i < extra; i++) {
    await c.upsertRecipient(
      Recipient(
        id: _perfPersonId(i),
        name: 'Persona ${i + 4}',
        colorIndex: i % 6,
        birthMonth: 1 + i % 12,
        birthDay: 1 + (i * 3) % 28,
        birthYear: 1960 + i * 4,
        archived: false,
      ),
    );
  }
  var color = 0;
  for (final e in _giverNames.entries) {
    await c.upsertGiver(
      Giver(
        id: e.key,
        name: e.value[_i],
        colorIndex: const [0, 4, 3, 1][color++],
        householdPays: e.key == 'us',
        archived: false,
      ),
    );
  }
  await c.seedDefaultOccasions('ES-CT');

  Gift gift(
    String id,
    String recipient,
    List<String> title, {
    String? giver,
    String? occasion,
    GiftStatus status = GiftStatus.idea,
    int? planned,
    int? actual,
    List<String>? store,
    bool surprise = false,
    RequestedBy? requestedBy,
  }) => Gift(
    id: id,
    recipientId: recipient,
    title: title[_i],
    giverId: giver,
    occasionId: occasion,
    status: status,
    rawStatus: status.name,
    plannedCents: planned,
    actualCents: actual,
    store: store?[_i],
    requestedBy: requestedBy,
    surprise: surprise,
    year: 2026,
  );

  const shop = ['Juguetería del barrio', 'Joguina del barri', 'Local toy shop'];
  const books = ['Librería', 'Llibreria', 'Bookshop'];

  final gifts = <Gift>[
    // Aritz
    gift(
      'g1',
      'aritz',
      ['Pijama de astronautas', 'Pijama d\'astronautes', 'Astronaut pyjamas'],
      giver: 'us',
      occasion: 'seed-tio',
      status: GiftStatus.arrived,
      planned: 2400,
      actual: 2250,
    ),
    gift(
      'g2',
      'aritz',
      [
        'Libro de dinosaurios con solapas',
        'Llibre de dinosaures amb solapes',
        'Dinosaur lift-the-flap book',
      ],
      giver: 'giver-aritz',
      occasion: 'seed-tio',
      status: GiftStatus.decided,
      planned: 1800,
      store: books,
    ),
    gift(
      'g3',
      'aritz',
      [
        'Kit para montar un robot',
        'Kit per muntar un robot',
        'Build-your-own robot kit',
      ],
      giver: 'us',
      occasion: 'seed-santa',
      status: GiftStatus.bought,
      planned: 5500,
      actual: 4999,
      requestedBy: const RequestedByRecipient('aritz'),
    ),
    gift(
      'g4',
      'aritz',
      ['Telescopio infantil', 'Telescopi infantil', 'Children\'s telescope'],
      giver: 'grand',
      occasion: 'seed-kings',
      status: GiftStatus.decided,
      planned: 18000,
      store: shop,
      surprise: true,
    ),
    gift(
      'g5',
      'aritz',
      ['Patinete plegable', 'Patinet plegable', 'Folding scooter'],
      occasion: 'seed-kings',
      planned: 4500,
      store: shop,
    ),
    // Nora
    gift(
      'g6',
      'nora',
      ['Puzle de 48 piezas', 'Puzle de 48 peces', '48-piece puzzle'],
      giver: 'grand',
      occasion: 'seed-santa',
      status: GiftStatus.decided,
      planned: 1900,
      store: shop,
    ),
    gift(
      'g7',
      'nora',
      ['Puzle de 48 piezas', 'Puzle de 48 peces', '48-piece puzzle'],
      giver: 'giver-leo',
      occasion: 'seed-santa',
      planned: 2200,
    ),
    gift(
      'g8',
      'nora',
      ['El Principito', 'El petit príncep', 'The Little Prince'],
      giver: 'us',
      occasion: 'seed-santa',
      status: GiftStatus.wrapped,
      planned: 1299,
      actual: 6450,
    ),
    gift(
      'g9',
      'nora',
      ['Bloques magnéticos', 'Blocs magnètics', 'Magnetic building tiles'],
      giver: 'giver-aritz',
      occasion: 'birthday-nora',
      status: GiftStatus.bought,
      planned: 2800,
      actual: 2650,
    ),
    gift(
      'g10',
      'nora',
      ['Libro de cuentos', 'Llibre de contes', 'Storybook'],
      giver: 'giver-leo',
      occasion: 'seed-kings',
      status: GiftStatus.delivered,
      planned: 2500,
      actual: 2500,
      store: books,
    ),
    // Leo
    gift(
      'g11',
      'leo',
      ['Tren de madera', 'Tren de fusta', 'Wooden train set'],
      giver: 'us',
      occasion: 'seed-santa',
      status: GiftStatus.bought,
      planned: 3100,
      actual: 2990,
    ),
    gift(
      'g12',
      'leo',
      ['Bloques de goma', 'Blocs de goma', 'Soft foam blocks'],
      giver: 'grand',
      occasion: 'seed-santa',
      planned: 2400,
    ),
    gift(
      'g13',
      'leo',
      ['Pelota con luces', 'Pilota amb llums', 'Light-up ball'],
      giver: 'giver-aritz',
      occasion: 'seed-kings',
      status: GiftStatus.decided,
      planned: 1500,
    ),
    // Más regalos para que los paneles de detalle de la tablet se vean llenos.
    gift(
      'g14',
      'aritz',
      [
        'Kit de experimentos de ciencia',
        'Kit d\'experiments de ciència',
        'Science experiment kit',
      ],
      giver: 'giver-leo',
      occasion: 'seed-kings',
      status: GiftStatus.decided,
      planned: 3200,
      store: shop,
    ),
    gift(
      'g15',
      'aritz',
      ['Circuito de canicas', 'Circuit de bales', 'Marble run'],
      giver: 'giver-aritz',
      occasion: 'birthday-aritz',
      status: GiftStatus.bought,
      planned: 3900,
      actual: 3590,
      store: shop,
    ),
    gift(
      'g16',
      'aritz',
      [
        'Atlas ilustrado del mundo',
        'Atles il·lustrat del món',
        'Illustrated world atlas',
      ],
      giver: 'us',
      occasion: 'seed-kings',
      status: GiftStatus.wrapped,
      planned: 3500,
      actual: 3500,
      store: books,
    ),
    gift(
      'g17',
      'aritz',
      [
        'Juego de mesa cooperativo',
        'Joc de taula cooperatiu',
        'Cooperative board game',
      ],
      giver: 'grand',
      occasion: 'seed-tio',
      status: GiftStatus.arrived,
      planned: 2900,
      actual: 2750,
    ),
    gift(
      'g18',
      'nora',
      [
        'Caballete con pizarra',
        'Cavallet amb pissarra',
        'Easel with chalkboard',
      ],
      giver: 'us',
      occasion: 'birthday-nora',
      status: GiftStatus.decided,
      planned: 3600,
      surprise: true,
    ),
    gift(
      'g19',
      'nora',
      ['Microscopio infantil', 'Microscopi infantil', 'Children\'s microscope'],
      giver: 'grand',
      occasion: 'seed-kings',
      status: GiftStatus.decided,
      planned: 4200,
      store: shop,
    ),
    gift(
      'g20',
      'nora',
      ['Pinturas de dedos', 'Pintures de dits', 'Finger paints'],
      giver: 'giver-leo',
      occasion: 'seed-tio',
      status: GiftStatus.arrived,
      planned: 1200,
      actual: 1090,
    ),
    gift(
      'g21',
      'nora',
      ['Plastilina y moldes', 'Plastilina i motlles', 'Modelling clay set'],
      giver: 'giver-aritz',
      occasion: 'seed-kings',
      planned: 2600,
    ),
    gift(
      'g22',
      'leo',
      [
        'Libro de tela con texturas',
        'Llibre de tela amb textures',
        'Textured cloth book',
      ],
      giver: 'giver-aritz',
      occasion: 'birthday-leo',
      status: GiftStatus.bought,
      planned: 1400,
      actual: 1350,
      store: books,
    ),
    gift(
      'g23',
      'leo',
      ['Cubo de actividades', 'Cub d\'activitats', 'Activity cube'],
      giver: 'us',
      occasion: 'seed-kings',
      status: GiftStatus.decided,
      planned: 3400,
      store: shop,
    ),
    gift(
      'g24',
      'leo',
      [
        'Arcoíris de madera apilable',
        'Arc de Sant Martí de fusta',
        'Wooden stacking rainbow',
      ],
      giver: 'giver-leo',
      occasion: 'seed-santa',
      status: GiftStatus.arrived,
      planned: 2200,
      actual: 2050,
    ),
    gift(
      'g25',
      'leo',
      ['Xilófono de colores', 'Xilòfon de colors', 'Colourful xylophone'],
      giver: 'grand',
      occasion: 'seed-tio',
      status: GiftStatus.wrapped,
      planned: 1800,
      actual: 1800,
    ),
    gift(
      'g26',
      'leo',
      ['Pijama de dinosaurios', 'Pijama de dinosaures', 'Dinosaur pyjamas'],
      giver: 'us',
      occasion: 'birthday-leo',
      status: GiftStatus.delivered,
      planned: 2100,
      actual: 1950,
    ),
  ];
  for (final g in gifts) {
    await c.upsertGift(g);
  }
  // Perfilado (27-11): `--dart-define=DEMO_SCALE=N` añade N regalos de relleno
  // por persona, con tienda, enlace y nota larga, y mide cuánto tarda cada
  // guardado.
  if (scale > 0 || protect > 0) {
    const occasions = ['seed-tio', 'seed-kings', 'seed-santa'];
    const statuses = GiftStatus.values;
    final sw = Stopwatch()..start();
    var last = 0;
    var n = 0;
    for (final who in [
      if (scale > 0) ...const ['aritz', 'nora', 'leo'],
      for (var i = 0; i < (scale > 0 ? extra : protect); i++) _perfPersonId(i),
    ]) {
      for (var i = 0; i < max(scale, 1); i++) {
        n++;
        final t0 = sw.elapsedMicroseconds;
        final status = statuses[i % statuses.length];
        await c.upsertGift(
          Gift(
            id: 'perf-$who-$i',
            recipientId: who,
            title:
                '${_perfNouns[i % _perfNouns.length]} ${_perfAdj[(i ~/ _perfNouns.length) % _perfAdj.length]} $i',
            giverId: i.isEven ? 'us' : 'grand',
            occasionId: occasions[i % occasions.length],
            status: status,
            rawStatus: status.name,
            plannedCents: 1000 + i * 37,
            actualCents: i.isOdd ? 900 + i * 31 : null,
            store: 'Tienda $i',
            url: 'https://example.com/producto/$who/$i',
            note: List.filled(6, 'Nota con talla, color y dónde. ').join(),
            surprise: false,
            year: 2026,
          ),
        );
        last = sw.elapsedMicroseconds - t0;
      }
    }
    debugPrint(
      'PERF seed: $n regalos en ${sw.elapsedMilliseconds} ms; '
      'último guardado ${(last / 1000).toStringAsFixed(1)} ms',
    );
  }
  await _seedWishes(c, await container.read(familyControllerProvider.future));
  if (protect > 0) {
    final sw = Stopwatch()..start();
    await _seedProtection(container, protect);
    debugPrint('PERF protect: $protect en ${sw.elapsedMilliseconds} ms');
  } else if (c.usesCommon4IdentityRules) {
    await c.changeSelfPerson('leo');
  }
}

/// `DEMO_PROTECT=N` protege las primeras N personas de relleno. El anfitrión
/// protege los regalos de quien usa la demo antes de entregar el común.
Future<void> _seedProtection(ProviderContainer demo, int protect) async {
  // Con una sola persona de relleno protegida, Leo aporta el bloque cerrado
  // para que la demo pueda abrir el de la persona de relleno.
  final self = protect == 1 ? 'leo' : _perfPersonId(0);
  const hostPerson = 'aritz';
  final host = _memoryPhone(demo.read(sharedPreferencesProvider));
  try {
    final original = await demo.read(familyControllerProvider.future);
    final node = original.identity!.node;
    final hostNode = HlcClock.newNode();
    final hostKeys = await host.read(deviceKeysStoreProvider).create();
    final demoKeys = await demo.read(deviceKeysStoreProvider).create();
    final v2 = await migrateToV2(
      v1Doc: original.doc,
      clock: HlcClock(node: hostNode, last: original.doc.maxStamp),
      keys: hostKeys,
      deviceId: hostNode,
      personId: hostPerson,
    );
    final hostView = await v2.registry.viewFor(
      me: hostNode,
      mySigningKey: hostKeys.publicKeys.signing,
      livePeople: livePeopleOf(v2.common),
    );
    final pairing = PairingHost.start(
      v2.registry,
      hostView,
      guestPerson: self,
      hostPicksPerson: true,
    );
    await pairing.signOffer(hostKeys);
    final join = await joinPairing(
      offer: pairing.offer,
      keys: demoKeys,
      deviceId: node,
      personId: self,
    );
    await pairing.receive(join.answer);
    final paired = await acceptPairing(
      registry: v2.registry,
      view: hostView,
      myKeys: hostKeys,
      session: pairing,
      confirmedPersonId: self,
    );

    final hostController = host.read(familyControllerProvider.notifier);
    await hostController.installV2(
      listId: v2.identity.listId,
      node: hostNode,
      key: v2.familyKey,
      doc: v2.common,
      deviceName: 'Aritz',
      peerName: 'Demo',
      paired: true,
      setSelfRecipient: true,
      selfRecipientId: hostPerson,
    );
    final hostStore = host.read(familyStoreProvider);
    final store = demo.read(familyStoreProvider);
    final format = await store.readCommonFormatFloor();
    if (format >= kCommonEnvelopeV4Version) {
      await hostStore.saveCommonKeyMode(CommonKeyMode.simple);
      await hostStore.raiseCommonFormatFloor(format);
    }
    await hostStore.saveRegistry(paired.registry);
    await hostStore.saveSyncV2(v2.identity);
    await hostController.activateProtection(self);

    final controller = demo.read(familyControllerProvider.notifier);
    final common = (await host.read(familyControllerProvider.future)).doc;
    await controller.installV2(
      listId: common.listId,
      node: node,
      key: v2.familyKey,
      doc: common,
      peerName: 'Aritz',
      paired: true,
      setSelfRecipient: true,
      selfRecipientId: self,
    );
    await store.saveRegistry(paired.registry);
    await store.saveSyncV2(
      SyncIdentityV2(
        listId: common.listId,
        deviceId: node,
        syncId: v2.identity.syncId,
      ),
    );
    await store.saveSlots(await hostStore.readSlots());
    await controller.reloadStoredCandidate();
    for (var i = 0; i < protect; i++) {
      final person = _perfPersonId(i);
      if (person != self) await controller.activateProtection(person);
    }
  } finally {
    host.dispose();
  }
}

/// Repite las lecturas y la llamada de `authorizedProjectionProvider` con
/// una verificación del registro nueva en cada vuelta.
Future<void> _measureUnlockPath(ProviderContainer container) async {
  final family = await container.read(familyControllerProvider.future);
  final store = container.read(familyStoreProvider);
  final identity = family.identity!;
  for (var run = 1; run <= 3; run++) {
    container.invalidate(localRegistryReadProvider);
    final timings = <(String, int)>[];
    final sw = Stopwatch()..start();
    var previous = 0;
    void mark(String step) {
      final now = sw.elapsedMicroseconds;
      timings.add((step, now - previous));
      previous = now;
    }

    final view = (await container.read(localRegistryViewProvider.future))!;
    mark('localRegistryViewProvider');
    final slots = await store.readSlots();
    mark('readSlots');
    final keyring = await container
        .read(deviceKeysStoreProvider)
        .readKeyring(family.doc.listId);
    mark('readKeyring');
    final local = <String, FamilyDoc>{};
    for (final person in keyring.people) {
      if (!view.selfEntitled(person)) continue;
      final scope = await store.readScope(person);
      mark('readScope($person)');
      if (scope != null) local[person] = scope;
    }
    final projectionStart = sw.elapsedMicroseconds;
    await store.runFamilyTask(
      authorizedProjectionTask(
        common: family.doc,
        slots: slots,
        keyring: keyring,
        view: view,
        includeArchived: true,
        hiddenGiftIds: family.hiddenGiftIds,
        localScopes: local,
        ownPeople: ownHiddenPeople(
          view: view,
          selfRecipientId: identity.selfRecipientId,
          paired: identity.paired,
          formerSelf: identity.formerSelf,
        ),
        alone: ownProtectionLifted(view: view, paired: identity.paired),
      ),
    );
    sw.stop();
    timings.add((
      'projectAuthorized',
      sw.elapsedMicroseconds - projectionStart,
    ));
    timings.add(('total', sw.elapsedMicroseconds));
    final steps = timings
        .map((step) {
          return '${step.$1}=${(step.$2 / 1000).toStringAsFixed(2)} ms';
        })
        .join(', ');
    debugPrint('PERF unlock-path: $run/3 $steps');
  }
  container.invalidate(localRegistryReadProvider);
}

/// `DEMO_PERSIST=true`: la familia de muestra se guarda de verdad en el móvil
/// (llavero y ficheros). El segundo arranque es como el de la app: lee,
/// descifra y pinta, sin sembrar nada.
const bool _perfPersist = bool.fromEnvironment('DEMO_PERSIST');
const _seededKey = 'perf.seeded';
const int _perfPeople = int.fromEnvironment('DEMO_PEOPLE');
const int _perfScale = int.fromEnvironment('DEMO_SCALE');

/// `DEMO_WISHES=N`: N deseos sin coger más para el cumpleaños de Nora.
const int _perfWishes = int.fromEnvironment('DEMO_WISHES');
const int _perfSecret = int.fromEnvironment('DEMO_SECRET');
const int _perfProtect = int.fromEnvironment('DEMO_PROTECT');
String _perfPersonId(int i) => 'perf-person-$i';

const _perfNouns = [
  'Puzle',
  'Bicicleta',
  'Cuento',
  'Mochila',
  'Zapatillas',
  'Robot',
  'Lego',
  'Pijama',
  'Peluche',
  'Tablero',
  'Juego de mesa',
  'Gorro',
  'Abrigo',
  'Linterna',
  'Xilófono',
  'Muñeca',
  'Coche teledirigido',
  'Acuarelas',
  'Enciclopedia',
  'Patinete',
  'Casco',
  'Reloj',
  'Auriculares',
  'Tienda de campaña',
  'Kit de ciencia',
  'Disfraz',
  'Balón',
  'Raqueta',
  'Cometa',
  'Telescopio',
];
const _perfAdj = ['azul', 'de madera', 'grande', 'de viaje', 'con luces'];

/// Deseos de Nora (ADR 0010, 1.0.7), en [es, ca, en].
const _kiteTitle = ['Cometa de colores', 'Estel de colors', 'Colourful kite'];

const _planGiftId = 'gwish-kite';

/// Los apunta Nora en el documento de muestra. El deseo [_kiteTitle] lo ha
/// cogido Aritz: su plan es un regalo más de la lista.
Future<void> _seedWishes(FamilyController c, FamilyState family) async {
  var doc = family.doc;
  final node = family.identity!.node;
  final clock = HlcClock(node: node, last: doc.maxStamp);
  final author = WishContext.singlePhone(
    identity: () => LocalWishIdentity(
      listId: doc.listId,
      selfRecipientId: 'nora',
      paired: false,
    ),
    registry: () => null,
    livePeople: () => livePeopleOf(doc),
  );

  void wish(
    List<String> title, {
    String? occasion,
    List<String>? size,
    List<String>? description,
  }) {
    final write = doc.createOwnWish(
      clock,
      author,
      VisibleWishPatch(
        title: title[_i],
        year: 2026,
        occasionId: occasion,
        size: size?[_i],
        description: description?[_i],
      ),
    );
    if (!write.ok) throw StateError('wish not saved: ${write.error}');
    doc = write.doc;
  }

  wish(
    [
      'Bicicleta con ruedines',
      'Bicicleta amb rodetes',
      'Bike with training wheels',
    ],
    occasion: 'birthday-nora',
    description: [
      'Rueda de 14 pulgadas',
      'Roda de 14 polzades',
      '14-inch wheels',
    ],
  );
  wish(
    ['Botas de agua amarillas', 'Botes d\'aigua grogues', 'Yellow rain boots'],
    occasion: 'seed-santa',
    size: const ['28', '28', '28'],
  );
  wish([
    'Set de instrumentos musicales',
    'Joc d\'instruments musicals',
    'Musical instrument set',
  ], occasion: 'birthday-nora');
  wish([
    'Prismáticos de explorador',
    'Prismàtics d\'explorador',
    'Explorer binoculars',
  ], occasion: 'birthday-nora');
  wish(_kiteTitle, occasion: 'birthday-nora');
  wish([
    'Libro «El monstruo de colores»',
    'Llibre «El monstre de colors»',
    'Book «The Colour Monster»',
  ]);
  // Perfilado (22-12): el bloque «Deseos sin coger» sale desde seis.
  for (var i = 0; i < _perfWishes; i++) {
    final title =
        'Deseo ${i + 1}: ${_perfNouns[i % _perfNouns.length]} '
        '${_perfAdj[i % _perfAdj.length]}';
    wish([title, title, title], occasion: 'birthday-nora');
  }
  await c.mergeCommon(doc, fromNode: node);

  await c.upsertGift(
    Gift(
      id: _planGiftId,
      recipientId: 'nora',
      title: _kiteTitle[_i],
      giverId: 'us',
      occasionId: 'birthday-nora',
      status: GiftStatus.bought,
      rawStatus: GiftStatus.bought.name,
      plannedCents: 1400,
      actualCents: 1290,
      store: const [
        'Juguetería del barrio',
        'Joguina del barri',
        'Local toy shop',
      ][_i],
      surprise: false,
      year: 2026,
    ),
  );
}

/// La fila de cada deseo de [person]: el de la cometa, cogido por Aritz; los
/// demás, libres.
List<WishPlanRow> _wishRows(Ref ref, String person) {
  final rows = <WishPlanRow>[];
  for (final wish in ref.watch(visibleWishesForProvider(person))) {
    final taken = wish.title == _kiteTitle[_i];
    rows.add(
      WishPlanRow(
        recipientId: person,
        sourceWishId: wish.id,
        state: taken ? WishPlanState.claimed : WishPlanState.available,
        wish: wish,
        plans: taken
            ? [
                WishPlan(
                  planId: _planGiftId,
                  recipientId: person,
                  sourceWishId: wish.id,
                  claimantPersonId: 'aritz',
                  title: wish.title,
                  giverId: 'us',
                  status: GiftStatus.bought,
                  plannedCents: 1400,
                  actualCents: 1290,
                ),
              ]
            : const <WishPlan>[],
      ),
    );
  }
  return rows;
}
