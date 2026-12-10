Migración de financiación a Buy Me a Coffee en los README

## Ficheros cambiados

- `README.md`: actualicé el badge inglés en su posición original, con formato y texto de la plantilla fuente.
- `README.es.md`: actualicé el badge en español, conservando el texto localizado definido en `i18n.json`.
- `README.ca.md`: actualicé el badge en catalán, conservando el texto localizado definido en `i18n.json`.
- `report.md`: documenté cambios, coincidencias residuales y verificaciones.

Los tres badges enlazan a `https://buymeacoffee.com/danielmf.dev`. No alteré otros badges, sus posiciones, las declaraciones de gratuidad, privacidad o los iconos de la aplicación. No añadí enlaces de financiación donde no existían.

## Coincidencias restantes

La búsqueda inicial halló los tres badges migrados y las siguientes seis coincidencias, que también aparecen en la búsqueda final:

- `app/test/platform/external_link_test.dart:51` — FASE 2; URL usada por un test.
- `app/test/screens/settings_test.dart:194` — FASE 2, TEST NEGATIVO; comprueba que la etiqueta anterior no aparece.
- `app/test/web_device/presentation/web_app_ui_test.dart:283` — FASE 2, TEST NEGATIVO; comentario del test de ausencia.
- `app/test/web_device/presentation/web_app_ui_test.dart:284` — FASE 2, TEST NEGATIVO; comprobación de ausencia en la interfaz web.
- `app/test/widgets/coherence_f1_test.dart:215` — FASE 2; URL larga de ejemplo para un test de disposición.
- `app/test/widgets/coherence_f1_test.dart:220` — FASE 2; etiqueta y URL de ejemplo para el mismo test de disposición.

No quedan coincidencias en README, documentación, financiación ni webs de FASE 1. No hubo coincidencias LEGAL/HISTÓRICO ni enlaces de terceros en la búsqueda. No modifiqué código, tests, traducciones de la app ni históricos.

## Gemelo

No comparé el gemelo: la instrucción aplicable limita el trabajo a este worktree y no permite salir a otros repositorios. No sincronicé ficheros.

## Comprobaciones

- Leí `AGENTS.md`; `CLAUDE.md` no existe en la raíz.
- Leí la plantilla y `i18n.json`. La plantilla ya contenía el formato BMC esperado y los textos de badge por idioma.
- Consulté la ayuda del validador y ejecuté `python C:\Users\dferr\wt-bmc-agents\skills\readme-app\scripts\check_readme.py F:\Users\dferrandizmont\Documents\Projects\mobile\wt-bmc-gift-huddle-public`: OK. Emitió una advertencia de longitud para `README.md` (1166 palabras; objetivo indicado 450–650).
- Auditoría inicial y final con `git grep` insensible a mayúsculas/minúsculas para los términos auditados; resultados clasificados arriba.
- Comprobé los tres enlaces nuevos y que la URL coincide literalmente con la indicada en el encargo.
- `git diff --check`: correcto.
- `git diff --stat`: ejecutado; incluye los tres README y este informe.
- No ejecuté tests, analyze ni builds; los cambios son documentación y badges de README.

## Dudas

- No pude confirmar diferencias respecto al gemelo sin salir de este worktree.
