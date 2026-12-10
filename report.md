Migración Ko-fi a BMC bloqueada por la plantilla fuente

## Estado

No se hicieron cambios de migración. La plantilla indicada en `C:/Users/dferr/wt-bmc-agents/skills/readme-app/template.md` todavía contiene el badge Ko-fi y `https://ko-fi.com/danielmfdev`. Según el brief, esto obliga a parar; no se inventó un formato BMC ni se modificaron los README.

## Ficheros cambiados

- `report.md`: informe de bloqueo y clasificación de la auditoría.

## Coincidencias restantes

Salida de `git grep -n -i -E 'ko[-_ ]?fi|ko--fi|danielmfdev'` tras la revisión:

- `README.ca.md:11` — FASE 1 pendiente, bloqueada por la plantilla; badge y URL propios por migrar.
- `README.es.md:11` — FASE 1 pendiente, bloqueada por la plantilla; badge y URL propios por migrar.
- `README.md:11` — FASE 1 pendiente, bloqueada por la plantilla; badge y URL propios por migrar.
- `app/test/platform/external_link_test.dart:51` — FASE 2 (test/código); referencia de URL de prueba.
- `app/test/screens/settings_test.dart:194` — FASE 2, TEST NEGATIVO; comprueba que la etiqueta Ko-fi no aparece.
- `app/test/web_device/presentation/web_app_ui_test.dart:283` — FASE 2 (comentario de test).
- `app/test/web_device/presentation/web_app_ui_test.dart:284` — FASE 2, TEST NEGATIVO; comprueba que el texto Ko-fi no aparece.
- `app/test/widgets/coherence_f1_test.dart:215` — FASE 2 (fixture de test).
- `app/test/widgets/coherence_f1_test.dart:220` — FASE 2 (fixture de test de disposición con etiqueta/URL largas).

No se encontraron coincidencias en las categorías LEGAL/HISTÓRICO o TERCERO. No se editaron archivos de esas categorías.

## Gemelo

No se comparó el gemelo: la migración se detuvo al detectar Ko-fi en la plantilla fuente y no se realizaron cambios que sincronizar.

## Comprobaciones

- Lectura de `AGENTS.md`; `CLAUDE.md` no existe en la raíz.
- Revisadas `template.md`, `i18n.json` y la ayuda de `check_readme.py`. La plantilla aún usa Ko-fi; por la condición explícita de parada, no se ejecutó el validador de README.
- Auditoría `git grep` inicial y repetida: resultados listados arriba.
- `git diff --check`: correcto (sin errores).
- `git diff --stat`: sin cambios de migración (antes de crear este informe).
- No se verificaron enlaces BMC nuevos: la migración no pudo empezar sin el formato fuente autorizado.

## Dudas y bloqueo

Actualizar primero la plantilla fuente indicada para que contenga el formato exacto del badge BMC y sus textos por idioma. Después podrá continuarse esta migración acotada.
