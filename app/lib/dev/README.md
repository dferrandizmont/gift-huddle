# lib/dev: solo para desarrollo

`main_demo.dart` monta la web (`RegalosApp(webSession: true)`) con una familia
de muestra en memoria: Aritz, Nora y Leo, más 12 personas de relleno con
regalos inventados. Sin red, sin puerta y sin PIN. No lo importa nada de la
app: no entra en la compilación normal.

Desde `app/`:

```sh
flutter build web --release --no-pub --no-web-resources-cdn --pwa-strategy=none -t lib/dev/main_demo.dart -o build/web_demo
flutter build web --release --no-pub --no-web-resources-cdn --pwa-strategy=none --wasm -t lib/dev/main_demo.dart -o build/web_demo_wasm
node tool/serve_web.mjs --dir build/web_demo        # http://localhost:8790/
node tool/serve_web.mjs --dir build/web_demo_wasm
```

Un servidor a la vez (puerto 8790); al acabar, parar su PID.

## Capturas de la app móvil (`main_store_demo.dart`)

Arranca la app móvil con Aritz, Nora y Leo y regalos de muestra en memoria, sin red, sin PIN ni asistente. El
idioma (y el de los datos) con `--dart-define=DEMO_LOCALE=es|ca|en`; el tema sigue al del sistema
(`adb shell cmd uimode night yes|no`). Se instala en un emulador (`GiftHuddle_Phone`, Pixel 7, 1080×2400, o
`GiftHuddle_Tablet`, 1800×3200 a 320 dpi), se lanza con `--ez enable-impeller false` y los AVD con `hw.gpu.mode=swiftshader_indirect` y 4 GB (con la
configuración por defecto el emulador de Windows se cayó varias veces) y se captura con `adb exec-out screencap -p`. Los datos se calculan respecto a hoy: repetir las
capturas si pasa tiempo.

```sh
flutter build apk --debug -t lib/dev/main_store_demo.dart --dart-define=DEMO_LOCALE=es
```

Con `--dart-define=DEMO_LOCK=true` arranca bloqueada con un PIN de muestra (2468): es la captura `04-bloqueo` de las tiendas. Las capturas
de tienda de Android (móvil y tablet) las hace `tool/store_capture_android.py` (cabecera con el uso); las de iOS, el Mac, con los mismos
nombres (`01-navidad`, `02-deseos`, `03-reparto`, `04-bloqueo`, `05-personas`, `06-lista`, `07-oscuro`).

**iOS (simulador, un solo binario).** `flutter build ios --simulator --debug --no-codesign -t lib/dev/main_store_demo.dart` y se instala
en el simulador (iPhone 17 Pro Max e iPad Pro 13). En iOS `Platform.environment` llega vacío, así que el idioma y el bloqueo se eligen con
dos ficheros en la carpeta Documents de la app, que se escriben antes de lanzarla: `demo_locale` (`es`, `ca` o `en`) y `demo_lock` (`true`)
(`xcrun simctl get_app_container <udid> es.gifthuddle.app data`). Un `--dart-define` manda sobre ellos. Barra de estado con
`xcrun simctl status_bar <udid> override --time 9:41 ...`; el tema oscuro, con `xcrun simctl ui <udid> appearance dark`. El iPad se captura en
horizontal (2752 × 2064). Para `02-deseos` en el iPhone, la lista de Nora se desplaza un poco para plegar la cabecera y esconder el «+».

**Deseos (1.0.7).** La demo apunta seis deseos de Nora (ADR 0010) con el atajo de un solo teléfono (`setSelfRecipient('nora')` +
`createOwnWish`) y quita su «Yo» al acabar, y sustituye `wishPlanRowsProvider` para que la lista de Nora se vea como la ve el móvil de
otra persona: deseos libres con «Lo regalo yo» y uno cogido por Aritz (su plan es un regalo más de la lista). Un regalo de Nora lleva la
etiqueta «Sorpresa». La captura `02-deseos` es esa lista (Personas › Nora, sin definir nada más). La sección fija «Sorpresas» solo la ve la
propia persona en su móvil (ADR 0010, decisión 5): la demo no es el móvil de nadie, así que no sale.

## Medir la fluidez (22-12)

`tool/perf/recorrido.mjs` conduce la demo en un móvil de pruebas como una persona (PIN, Personas, una lista larga, marcar, editor,
Reparto, Ocasiones, Presupuesto y cambios que llegan por sincronización) y da build y raster (p90 y p99), el peor fotograma, los lentos
(más de 8,3 ms, 120 Hz) y lo que tarda un toque en verse. Usa la sonda `perf_probe.dart`. Con `DEMO_PERSIST=true` la familia se guarda de
verdad en el móvil: el primer arranque la siembra y los demás leen y descifran como la app.

```sh
flutter build apk --profile --target-platform android-arm64 -t lib/dev/main_store_demo.dart --android-project-arg=perfAppId=true \
  --dart-define=DEMO_PERSIST=true --dart-define=DEMO_LOCK=true --dart-define=DEMO_PEOPLE=13 --dart-define=DEMO_SCALE=30 --dart-define=DEMO_PROTECT=3 --dart-define=DEMO_WISHES=8
node tool/perf/recorrido.mjs <serial> antes.json 3
node tool/perf/recorrido.mjs --tabla antes.json despues.json
```

Al comparar versiones, a cada una lo mismo: `adb shell pm clear es.gifthuddle.android.perf` (el recorrido marca un regalo por vuelta),
`adb shell cmd package compile -m speed -f es.gifthuddle.android.perf` y un arranque para que siembre. `CPU=<paso>` guarda las funciones
más caras del hilo de la interfaz y `RASTER=<paso>` suma lo que hace el de pintura (`Canvas::saveLayer` es lo primero que hay que mirar).

Se instala aparte («GH Perf», `es.gifthuddle.android.perf`): no toca la app de verdad. Al acabar, `adb uninstall es.gifthuddle.android.perf`.

## Medir la fluidez de la web (23-12)

`tool/perf/web.mjs` conduce la demo en el Chromium de Playwright sin ventana, con un perfil nuevo en la carpeta temporal (nunca el
navegador del usuario). `DEMO_PERF=true` carga una familia de 300 regalos, 8 personas y 6 ocasiones y pone la sonda
`web_perf_probe.dart`. Se niega a medir con el PC por encima del 70 % de CPU (`MAX_CPU`) y apunta la carga de antes y de después. El
arranque se mide con la compilación de producción; la red se simula (`NET=<rtt ms>,<Mbps>`, 40 y 50) y el servidor comprime con brotli.

```sh
sh tool/build_web.sh -o build/web_perf -t lib/dev/main_demo.dart --dart-define=DEMO_PERF=true --no-strip-wasm
node tool/perf/web.mjs pasos <ruta absoluta de build/web_perf> antes.json 3               # 3440x1300
VIEW=390x844 node tool/perf/web.mjs pasos <ruta absoluta de build/web_perf> antes-movil.json 3
sh tool/build_web.sh -o build/web_prod
node tool/perf/web.mjs arranque <ruta absoluta de build/web_prod> arranque.json 3
node tool/perf/web.mjs tabla antes.json despues.json
```

`CPU=<paso,paso…>` guarda qué funciones ocupan el hilo en esos pasos (por eso `--no-strip-wasm`) y `SHOTS=<carpeta>` hace capturas para
comparar el aspecto.

## Grupos (`main_groups_demo.dart`)

Las pantallas de grupos (ADR 0012) con datos de muestra («Casa» y «Familia de Girona»; Aritz, Nora y Leo), antes de conectarlas a la
capa de datos: sin familia, sin almacén, sin PIN y sin red. Hace de capa de datos en memoria: cambiar, crear, renombrar y quitar
funcionan hasta que se cierra. El botón «Demo: 1 / 2 / 4» cambia cuántos grupos hay; los demás abren lo que aún no tiene entrada propia
(importar, sin destino, quitar sin red). El idioma con `--dart-define=DEMO_LOCALE=es|ca|en`; el tema sigue al del sistema. Es solo Dart y
Flutter, así que vale cualquier destino:

```sh
flutter run -t lib/dev/main_groups_demo.dart -d chrome
flutter build apk --debug -t lib/dev/main_groups_demo.dart --dart-define=DEMO_LOCALE=es
```

Sus capturas salen de las pruebas, sin dispositivo (van a `qa/grupos/`):

```sh
flutter test test/groups/group_capture_test.dart --dart-define=CAPTURE=true
```
