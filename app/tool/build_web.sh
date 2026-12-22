#!/bin/sh
# Compila la web de producción con un identificador único de compilación.
#
#   cd app && sh tool/build_web.sh [-o carpeta] [más opciones de flutter]
#
# 1. Lee `version:` de pubspec.yaml (p. ej. 1.0.7+48 -> versión 1.0.7, build 48).
# 2. Crea el id `<versión>+<build>-<sha corto de git>[-dirty]-<UTC aaaammddhhmmss>-<azar>`.
# 3. Compila con `flutter build web --release --wasm --no-web-resources-cdn
#    --pwa-strategy=none` y los `--dart-define` WEB_BUILD_ID, WEB_VERSION y
#    WEB_BUILD_NUMBER (los que lee `lib/features/web_device/application/
#    web_build_info.dart`); el resto de argumentos se pasan tal cual a flutter.
# 4. Escribe `build.json` con `{"id": "<id>"}` en la carpeta de salida
#    (`build/web`, o la de `-o` / `--output`). La web abierta lo pide para saber
#    si ya hay otra versión publicada.
# 5. Llama a `node tool/sw_manifest.mjs`: escribe `sw-manifest.json` (lista y
#    SHA-256 de la carcasa que guarda el service worker, ADR 0014) y pone el id
#    en `sw.js`. Con `GH_SW_KILL=1` prepara la retirada de emergencia del
#    service worker (ver docs/adr/0014-bloqueos-laliga.md).
#
# El script llama a flutter directamente.
set -eu

version_line="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | head -n 1 | tr -d '\r' | tr -d '[:space:]')"
case "$version_line" in
  *+*) version="${version_line%%+*}"; build="${version_line#*+}" ;;
  *) version="$version_line"; build="" ;;
esac
if [ -z "$version" ]; then
  echo "build_web.sh: no encuentro 'version:' en pubspec.yaml (¿estás en app/?)" >&2
  exit 1
fi

sha="$(git rev-parse --short HEAD 2>/dev/null || echo nogit)"
dirty=""
if [ -n "$(git status --porcelain 2>/dev/null)" ]; then dirty="-dirty"; fi
stamp="$(date -u +%Y%m%d%H%M%S)"
# Un trozo al azar por ejecución: dos compilaciones del mismo commit en el mismo
# segundo (con otras opciones) no comparten id. `od` y /dev/urandom existen en
# Git Bash y en macOS; si no, el PID y los nanosegundos si el `date` los da.
rand="$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d '[:space:]')"
if [ -z "$rand" ]; then
  rand="$$$(date +%N 2>/dev/null | tr -cd '[:digit:]')"
fi
id="${version}+${build}-${sha}${dirty}-${stamp}-${rand}"

# La carpeta de salida: la de -o/--output si se pasa; si no, build/web.
out="build/web"
prev=""
for arg in "$@"; do
  case "$prev" in
    -o|--output) out="$arg" ;;
  esac
  case "$arg" in
    --output=*) out="${arg#--output=}" ;;
  esac
  prev="$arg"
done

flutter build web --release --wasm --no-web-resources-cdn --pwa-strategy=none \
  --dart-define=WEB_BUILD_ID="$id" \
  --dart-define=WEB_VERSION="$version" \
  --dart-define=WEB_BUILD_NUMBER="$build" \
  "$@"

printf '{"id": "%s"}\n' "$id" > "$out/build.json"
echo "build_web.sh: $out/build.json -> $id"

if [ "${GH_SW_KILL:-}" = "1" ]; then
  node tool/sw_manifest.mjs "$out" "$id" --kill
else
  node tool/sw_manifest.mjs "$out" "$id"
fi
