# ADR 0012 · Varias familias en el mismo móvil

**Estado** — aceptada con cambios (por delegación de Daniel, 22-12-2026); sin puntos de producto pendientes.

Propuesta del 17-12-2026. Base de la revisión 1.0.16, rama `release/1.0.16` (`517dcfb5`).

## Decisión y alcance

Un móvil podrá tener «Casa» y «Familia grande». Compartir la segunda lista mantendrá privada la de Casa. Cada familia tiene sus propias claves, personas, móviles, deseos, sorpresas, Reparto y presupuesto. Compartir solo ciertas personas exigiría cifrar y fusionar listas parciales.

**Decidido por Daniel (22-12-2026): las listas no se conectan.** Los deseos que se quieran en las dos se apuntan en las dos, y un regalo comprado en Casa no se ve en Familia grande. «Copiar deseos a otra familia», manual y sin enlace, queda como idea para más adelante.

### Primera versión (A–E)

- **Hasta cuatro familias.** Un solo PIN y una configuración de biometría. Tras desbloquear se abre la última familia o el selector si no está disponible. El PIN se conserva incluso al quitar la última. Solo «Borrar todo el móvil» restablece el bloqueo.
- **Selector** en Personas y Ajustes. Muestra el alias privado y editable de cada familia, la selección, «pendiente de enviar» y el estado del código de recuperación. Con varias familias, mostrar también el alias en las pantallas principales y al compartir. «Yo», los avisos y la protección de sorpresas son por familia (ADR 0011).
- **Crear** empieza con una lista local vacía. **Unirse** por QR o enlace v2 añade una familia tras las seis cifras y la aprobación. Se retiran las invitaciones v1. Solo se instala una copia por lista. «Dejar de sincronizar» conserva la copia y su `listId`. En v2 estrena una generación local. Si vuelve la invitación, «Ya la tienes aquí, ábrela». No se ofrece reconectarla ni sustituirla.
- **Un código de recuperación por familia en este móvil.** El selector indica si falta, está preparado, pendiente de confirmación o actualización, requiere atención o se transfirió la identidad. Recuperar por 24 palabras, QR o fichero GHK exige un móvil vacío hasta F. Una copia de intercambio se importa en una familia existente, con destino confirmado.
- **Solo sincroniza la abierta**, con un único WebSocket en primer plano. Al cambiar, resolver borradores, guardar e intentar enviar lo pendiente antes de cerrar el socket y cancelar los reintentos. Si falta confirmación, persistir los pendientes y su aviso hasta enviarlos al volver, incluso tras reiniciar. Abrir la elegida en Personas sin pedir otro PIN. Las inactivas no hacen rondas HTTP. Se mantiene la cola de `_TaskWorker` sin añadir prioridades.
- **Una familia por perfil de navegador.** Al vincular, indicar familia y persona. Cambiar en el móvil deja intacta la web. Para cambiar en la web se usa «Olvidar este ordenador» y se vuelve a emparejar. Queda fuera «Enviar pendientes antes de olvidar».

## Contrato técnico

### Índice, manifiestos y raíces

La instalación publica atómicamente un índice local cifrado y versionado. Guarda la última selección y, por entrada, `localFamilyId` aleatorio y estable, raíz, `listId`, alias, identidad esperada y estado de la operación. `listId` identifica la lista entre generaciones. `syncId`, cuando existe, selecciona la generación dentro de la familia.

Cada raíz, incluida la heredada, guarda un **manifiesto cifrado y versionado** con `localFamilyId`, `listId` y alias. Se puede abrir sin el índice ni su clave. Escribir primero el manifiesto de forma atómica y luego el índice, también al cambiar el alias. Registrar aparte las intenciones de alta y borrado hasta completar la publicación. Así, perder el índice no convierte una operación a medias en una familia utilizable.

- Las familias nuevas usan el prefijo plano `families.<id>.` (`id` es `localFamilyId`) en el **mismo directorio y llavero**, sin subdirectorios. Por ejemplo, `families.<id>.generation.<syncId>.family.doc`. La raíz heredada conserva sus nombres sin prefijo.
- `FamilyScopedSecretStore` y `FamilyScopedFileStore` validan nombres y limitan lecturas, escrituras, revisiones, enumeración y borrado al prefijo exacto. Devuelven nombres relativos. El adaptador heredado admite solo nombres conocidos y espacios acreditados de esa familia. Ningún adaptador, incluido el heredado, implementa `ErasableSecretStore`.
- En la raíz estable se crean `GenerationStore`, `RenewalJournalStore` y `RecoveryStore`. Los dos diarios rechazan almacenes de generación. Dentro de la generación se crean `FamilyStore`, `DeviceKeysStore` y `GiftDeleteStore`. Cada familia tiene identidad de dispositivo, credencial de servicio, claves locales y compartidas y nodo HLC propios.
- `GenerationStorageQueue` agrupa por objeto raíz y nombre. Reutilizar la misma raíz en todas las instancias de una familia. Fijar familia, prefijo de generación e identidad al iniciar cada operación y revalidarlos bajo su cerrojo tras cada espera antes de escribir. Nunca redirigir una respuesta a la selección actual.
- En `FlutterSecretStore` adaptar el filtro de `_reads`. Mantener la caché acotada por nombre físico completo e invalidarla al mutar o quitar. Pasar `listKeys()` y su `readAll()` de `listable_storage_native.dart` por la misma cola física `_serial`. Filtrar antes de devolver nombres.

### Contenedores y estado

**Un `ProviderContainer` de instalación y otro independiente por familia, sin `parent` ni ámbitos anidados.** En Riverpod 3.5.0 (`pubspec.lock`), un `ProviderScope` anidado hereda el contenedor padre. Un proveedor sin sustitución ni dependencias declaradas que lo sitúen en el hijo puede resolverse en la raíz y compartir estado entre familias.

Crear el contenedor de cada familia como en `web_bootstrap.dart::_createContainer`. Inyectar sus almacenes con `overrideWithValue`, pasar explícitamente los servicios compartidos y montar su árbol con `UncontrolledProviderScope`. En el contenedor de instalación, los proveedores de familia **lanzan un error** si se leen. La web conserva su contenedor actual.

| Ámbito | Estado y responsables |
|---|---|
| Instalación | Índice, PIN, intentos, biometría, idioma, apariencia, `tour_seen`, historial `review.json`, `SyncRoutes`, recepción externa, coordinador de red y pausas compartidas. |
| Familia | `FamilyController`, `SyncController`, `RecoveryApplication`, `V2FamilyLock`, motores, temporizadores, errores, diarios, Deshacer y cachés. También `surpriseMigrationStatusProvider`, `changesUnconfirmedProvider` y `_syncProjectionStateProvider`. |
| Familia, hoy global en memoria | `_pendingSlotDownloads` en `sync_v2_engine.dart` y `_confirming` en `pairing_v2_flow.dart`. Aislar ambos por familia y descartar el estado de la sesión anterior. |
| Familia, persistente | Filtros, Reparto, `ownGiftsHiddenNoticeSeen`, `ownGiftsWasHidden`, secreto `sync.neverShared` y preferencias `sync.offLists`, `sync.peerWait`, `sync.sharedQr`, `sync.activeInvite`, `sync.inviteCopy`, `sync.v2InviteCopy` y `sync.rateLimit.*`. Validar también la generación cuando corresponda. |
| Interfaz efímera | Contenedor y árbol nuevos por sesión de la familia abierta. `_paintedFamily`, `_retainedProjection`, `recentlyDeletedProvider`, `paneSelectionProvider`, `peerConnectedProvider`, `giftDeleteFailureProvider`, `ReopenedGiftDeleteNotice._offered` y `reviewOpportunityProvider`. |

- Al cambiar, desmontar el árbol anterior y cerrar su contenedor, incluidas búsquedas, formularios, paneles de tablet, foco, accesibilidad y avisos. Invalidar respuestas tardías. Recrear `rootNavigatorKey`, `rootNavigatorObserver` y `peopleNavigatorObserver`. Retirar las escuchas de interfaz de copias, GHK, invitaciones y `ReviewOnPeopleReturn` antes de montar las nuevas. Descartar la oportunidad de valoración y el aviso de Deshacer. El diario de Deshacer mantiene sus plazos.
- Mostrar solo la `PersonView` de destino desde el primer fotograma, también en avisos. En RG 4 cada miembro recibe el común completo cifrado. Un cliente modificado con la clave común podría leer sus sorpresas. Entre familias hay claves distintas.
- Sin miniaturas sensibles en el selector de apps. En Android, `FLAG_SECURE` protege la recuperación también en versiones de prueba y las pantallas con regalos en tienda (`GiftsSecureScope`). Equilibrar `_sensitiveDepth` de instalación durante las transiciones, sin exponer un fotograma sensible. En iOS se cubre la vista al perder el primer plano.
- Portapapeles solo por acción explícita. Atribuir los temporales de exportación y recuperación a su familia y limpiarlos al cambiar o borrar. Textos nuevos en ARB es/ca/en.

### Arranque y migración desde 1.0.15 y 1.0.16

En `517dcfb5`, `main.dart` separa la web, configura `SyncRoutes` y, tras `clearKeychainOnFreshInstall`, activa enlaces, copias, invitaciones y sincronización antes de `runApp`. `FamilyController.build()` llama después a `resumeRecoveryBeforeFamily`. A partir de C, el móvil arranca en este orden.

1. **Reconocer la instalación.** Antes de leer secretos, respetar `install.started` y migrar su preferencia antigua. En iOS, si faltan ambas marcas, buscar también índice, manifiestos, prefijos `families.`, documentos de raíz y generación, diarios, provisionales y marcas de borrado. Solo la ausencia comprobada de huellas locales permite limpiar el llavero de una reinstalación. Los secretos solos pueden sobrevivir a la desinstalación.
2. **Resolver el borrado global confirmado** antes de leer el bloqueo, migrar o abrir raíces. La instalación reanuda el barrido local indicado por `family.confirmedErase`, aunque se haya cerrado mientras salía de los grupos.
3. **Proteger el acceso.** Hoy `lockGateContent()` puede devolver `none` si falta una familia legible. Decidir por el bloqueo de instalación, aunque la última familia falte, esté dañada, transferida o en borrado. Fallo cerrado durante la carga y ante errores. Si el bloqueo no se lee, mantener la pantalla protegida y permitir reintentar. Solo un móvil vacío comprobado sin bloqueo configurado entra directamente al primer uso.
4. **Validar tras desbloquear.** Leer el índice y contrastarlo con las raíces. Al actualizar directamente o desde A/B, validar de nuevo la raíz heredada y publicar la migración si corresponde. Distinguir el índice en sombra del definitivo con una marca de activación duradera. Reanudar publicaciones interrumpidas. Ante un índice activo ausente o ilegible, raíces nuevas sin índice o discrepancias sin explicar, abrir reparación. Nunca publicar por defecto un índice vacío.
5. **Reanudar antes de editar.** Atender primero los borrados individuales. En las demás raíces, resolver el diario de renovación, releer el directorio y localizar la restauración antes de podar. Conservar fase, petición y recibos. Limitar `pruneRecoveryWorkspaces()` a `generation.*` y `recovery.read.*` de su raíz, excluyendo espacios registrados, heredados, retenidos, en uso o sin dueño seguro. Un `restore` sin familia publicada sigue como alta pendiente. `family.recoveryRestoring` bloquea solo su destino y `family.transferred` mantiene la copia en solo lectura.
6. **Abrir y entregar.** Validar lista, claves, generación y dispositivo. Si un diario necesita red, reanudarlo al abrir esa familia antes de editar o sincronizar normalmente. Entregar una sola vez las entradas retenidas. La migración no hace peticiones de red ni crea credenciales de servicio.

| Disposición heredada, por orden de consulta | Qué se conserva |
|---|---|
| `family.generations` | `GenerationDirectory.active` y su `prefixFor`, incluido el prefijo vacío o `generation.<syncId>.` o `generation.<opId>.`. Conservar `recoveryArchives` y `recoveryRetained` fuera del selector. Una generación gestionada necesita documento. |
| Sin directorio, con `family.legacyNamespace` | Resolver `generation.<id>.` para identidad, claves y documento. |
| Sin ambos | Leer `family.identity`, `family.key` y `family.doc` de raíz. |

Sin directorio, una identidad y clave válidas permiten una lista vacía si falta el documento. Si existe, autenticar el original y comparar su `listId` antes de `FamilyStore.load()`, que puede completar una operación de «Yo» e ignorar un documento discordante sin directorio. Un directorio o marcador dañado impide pasar a la siguiente fila. Asociar solo preferencias verificadas de esa lista.

### Reparación

**Un error de lectura, descifrado o enumeración nunca equivale a ausencia.** Conservar datos y claves, como exige la política de `AndroidOptions(resetOnError: false)` en `storage_native.dart`. Hoy `RecoveryStore._read()` borra diario, clave y `family.recoveryRestoring` ante cualquier excepción dentro de su `try`, incluida la lectura de la clave. En B propagar el error y conservar los tres.

Tras el PIN, la pantalla de reparación ofrece cuatro acciones. Con índice válido permite además abrir otra familia sana.

- **Reintentar** la lectura sin borrar ni generar claves de sustitución.
- **Reconstruir el índice.** Enumerar ficheros y nombres del llavero, incluida la raíz heredada. Agrupar por prefijo exacto, verificar cada manifiesto con su raíz, identidad, documento y diarios. Respetar altas y borrados pendientes. Si hay duplicados, raíces sin identificar o lecturas fallidas, conservar los datos sin publicar un índice parcial. Si todo concuerda, publicar atómicamente y dejar elegir familia si se perdió la selección.
- **Recuperar con el código** solo en un móvil vacío comprobado. Si quedan datos o no se sabe, explicar cómo recuperar en otro móvil vacío. No sustituir ni borrar desde esta acción.
- **Borrar todo** con aviso de pérdidas y confirmación explícita independiente. Aplicar el borrado global incluso si hay que enumerar sin índice.

### Entradas, altas y copias

- **Recepción única.** `IncomingShareController` deja de llamar al importador al recibir los bytes o el enlace `/s#…`. Junto con `incomingInviteProvider` y la recepción de GHK conserva la entrada inicial y las posteriores sin duplicarlas. Hasta desbloquear, solo una cola acotada en memoria, sin descifrar, consultar la red, escribir ni navegar. Al cancelar, caducar o cerrar el proceso se descarta la entrada. Un nuevo bloqueo suspende la entrega e invalida diálogos y resultados pendientes. Las operaciones ya confirmadas se reanudan desde su diario.
- **Copias.** Tras desbloquear, detectar el formato por los bytes. Leer `listId` en la cabecera y `syncId` cuando corresponda. Sin destino único y válido, detenerse. Mostrar el alias y pedir confirmación antes de fusionar, también si es otra familia. La cabecera solo orienta. Verificar lista, modo, generación, claves, firma y audiencia según formato. Mantener `.gifthuddle` (RG 3 simple o RX 2 por época, sin sorpresas ni planes, ADR 0011) y la importación heredada de `.regalos` (RG 1 y RX 1 incluidos).
- **Altas.** Serializar la reserva de `listId` y de una de las cuatro plazas. Contar también reservas y familias desconectadas, transferidas, en reparación o en borrado. Volver a comprobar al publicar. Crear las locales en RG 4 simple. Para unirse, validar `PairingOffer` antes de responder, comprobar `listId` y confirmar la generación al recibir el paquete si falta `syncId`. Verificar aprobación, capacidades, identidad, claves e instantánea en la raíz provisional antes de publicar. Reanudar con la misma reserva. Al añadir, nunca llamar a `_leaveOldFamily()`.
- **Invitaciones v1.** Retirar `invite_host.dart` e `invite_guest.dart` de las altas y pedir una invitación v2 ante QR o enlace antiguo. Cerrar también la vía `joinFamily(replace: true)`. Mantener la migración de familias v1 instaladas.
- **Recuperación.** Hasta F, exigir móvil vacío en todos los canales, también antes de `/claim`. GHK ya la exige. Palabras y QR tienen hoy rutas con `replaceExisting` que hay que cerrar para altas nuevas. Respetar las operaciones ya confirmadas. Abrir GHK solo a petición del usuario tras desbloquear y descartar contraseña y contenido al salir o bloquear.

En un 429, persistir `Retry-After` por familia y generación. Ante un cupo compartido o ambiguo, guardar también la pausa por categoría de ruta en la instalación, incluidas las altas sin familia. Respetar el mayor plazo al cambiar o reiniciar. Sin cabecera, aplicar espera progresiva. Nunca cambiar `syncId` para eludir un límite.

Para la sincronización del móvil, el servicio actual usa el mismo código para cupos de lista, red y presupuesto global. Una respuesta ambigua pausa la categoría solicitada en toda la instalación. Las lecturas, escrituras, invitaciones, recuperación, retirada y borrado tienen plazos independientes. Las comprobaciones imprescindibles de salida respetan el plazo de su operación. Los cupos que identifican el recurso concreto siguen siendo locales.

Si la escucha falla con la app delante, se comprueba la versión por HTTP tras 45, 90 y 180 segundos y se mantiene el último intervalo. Cada espera añade entre 0 y 20 % de variación y se alarga con la pausa vigente del servicio. Con una lista estable añade entre 16 y 20 peticiones por hora y móvil en régimen, hasta 21 en la primera hora. Una versión nueva abre la vuelta habitual. El sondeo se cancela al recuperar la escucha, perder la conexión, pasar a segundo plano o cerrar el grupo.

El móvil usa el reloj local para fechar las ediciones y publicar cuando carece de una referencia válida del servicio. Una respuesta sin una fecha utilizable conserva la muestra anterior mientras se puede estimar el tiempo transcurrido. Si la referencia demuestra un adelanto mayor que el margen, se usa la hora estimada para nuevas ediciones y se retiene la subida hasta corregir el reloj. La descarga de una versión autorizada decide qué cambios concurrentes ganan por campo.

Si una versión publicada ya contiene marcas adelantadas, la familia espera a que la hora real alcance la mayor marca pertinente menos el margen de un día. Al corregir los relojes de los dispositivos, el reintento conserva el orden por campo y las lápidas. Rebajar marcas permitiría que una copia de una versión anterior las repusiera. Sustituirlas con marcas mayores prolongaría el bloqueo. Se conserva el formato y se espera también cuando una marca anterior quedó en disco y pudo haberse enviado.


### Quitar una familia de forma reanudable

1. Verificar al dueño, avisar de los pendientes y de la pérdida de acceso y confirmar. Registrar la intención cifrada de instalación con destino, generación, fase y decisión remota. Marcar `deleting` en el índice. La retirada normal conserva la sincronización habilitada durante un corte. Espera las escrituras locales, respeta el plazo de «Deshacer», aplica los borrados vencidos y confirma el envío. Si la sincronización quedó apagada por una salida anterior interrumpida, un nuevo intento vuelve a comprobar los cambios. Durante la comprobación final y hasta guardar la decisión se pausan las ediciones.
2. Dejar de sincronizar, quitar un grupo y reconectar usan la misma salida remota v2. Si van a quedar otros móviles, en RG 4 se traspasa la última escritura de la web a un documento que ellos puedan abrir. Si se va a retirar la última credencial, se verifica, fusiona y guarda la última copia remota antes de retirar nada. El cálculo de quién conserva acceso parte de las credenciales que seguirán activas tras retirar las webs vinculadas. Las revocaciones y el borrado se condicionan a la versión comprobada. Si cambia, se vuelve a leer. Tras las webs se revoca el móvil, lo que también retira sus cápsulas de recuperación. Si es el último y está solo, se puede retirar la lista directamente.
3. Sin red o con respuesta incierta, conservar intención y claves para reintentar. Una retirada normal guarda qué contenido local cubría la petición. Si se perdió la respuesta y hubo más ediciones tras abrir el grupo de nuevo, solo se permite quitarlo normalmente si se pueden enviar esas ediciones. Borrar solo en local requiere segunda confirmación. Avisar de los cambios que se perderán y de que el móvil, sus webs y el código podrían seguir activos. Una familia transferida solo admite limpieza local desde el móvil antiguo.
4. Guardar con la intención un inventario cifrado de nombres conocidos y huérfanos. Usar `ListableSecretStore.listKeys()` y `ListableFileStore.listNames()` restringidos a la raíz. En la heredada, respetar `lock.*`, `install.started`, índice, otras familias y temporales de dueño incierto. Ante dudas o fallos de enumeración conservar la intención para reparación.
5. Borrar solo sus claves, documentos, generaciones activas, archivadas y retenidas, diarios, provisionales, preferencias, avisos, cachés, temporales y manifiesto. Volver a enumerar antes de retirar la entrada y actualizar la selección atómicamente. Cerrar la intención al final. Tras un corte repetir sin depender de la selección ni repetir una salida confirmada.

El borrado individual nunca usa `runEraseAll`, `GenerationStore.eraseAllConfirmed()`, `eraseAllSecrets()`, el vaciado de preferencias ni `clearExports()`. `TransferredGate` ofrece elegir otra familia o quitar la copia transferida.

La retirada normal conserva la generación si aún hay regalos protegidos guardados solo en el móvil. Antes de revocar, el común autenticado de la versión comprobada debe cubrir lo publicable del común local y la publicación debe poder terminar. El borrado autenticado de una persona en esa versión da por resuelto su buzón web heredado. Una revocación recuperada de 1.1.0 solo autoriza la retirada local si existe una comprobación positiva del contenido actual. El estado `deleting` del índice mantiene la generación disponible durante los arranques aunque el recibo sea de una versión que todavía carecía de la marca de cobertura. Si falla el guardado de la decisión y la intención sigue pendiente, se reanudan las ediciones. Una comprobación explícita de una copia apagada mantiene su preferencia al cerrar y conserva el acceso local para reintentar la retirada de la copia v1.

En RG 1/2, antes de revocar una web propia, se comprueba que un slot confirmado recoge o rechaza su buzón conforme al ADR 0009. Si la publicación cambia la versión, se vuelve a leer antes de decidir quién queda y de continuar con las revocaciones.

Al reconectar, el espacio provisional se marca antes de escribir las credenciales para que el barrido pueda identificarlo tras un cierre. También se archiva la salida al sustituir la identidad dentro del mismo `syncId`. El plazo de un 429 sigue ligado al móvil y a la generación aunque cambie el nombre del archivo. Una revocación ajena confirmada, o un rechazo autenticado por revocación sin recibo ni petición previa, cierra los reintentos de esa credencial y permite desconectar la copia actual. La incertidumbre sobre los cambios y las webs del archivo se conserva hasta que la persona decida borrar en local.

**Borrado global.** La instalación coordina las salidas de todas las familias, el barrido físico y el restablecimiento del bloqueo. El intento remoto incluye las copias archivadas pendientes dentro del mismo plazo y omite las peticiones cuyo plazo de un 429 sigue vigente. Las webs conocidas de las copias activas y archivadas de cada grupo se tienen en cuenta al guardar el aviso de cierre y al informar del resultado. Hoy `_eraseByListing` y la enumeración de `_eraseInventoried` solo reconocen `generation.`, `family.`, `recovery.read.` y `device.`. Ampliar ambas rutas y la validación del inventario para `families.` y los nuevos metadatos. Conservar la marca de consentimiento hasta verificar el barrido, incluso si ya se vació el llavero.

## Fases y pruebas de salida

Cada fase se fusiona y prueba sola. Debe admitir actualización directa desde datos de 1.0.15 (`097dfe99`) y de la rama 1.0.16 (`517dcfb5`), sin instalar fases intermedias. En cada fase, cortar y repetir cada paso persistente y comparar byte a byte todo lo ajeno a la operación. Probar con dos familias con los mismos identificadores de persona y regalo, pero claves y contenido distintos. En A usar juegos de datos separados y desde B dos raíces, aunque solo se vea una.

**Orden con el ADR 0013.** Primero A y B. En paralelo solo el trabajo de 0013 en `core/sync` (Dart puro). El resto se integra sobre B. Hoy `FamilyDoc` solo admite v1. Al integrar 0013, probar una familia en v1 y otra en v2, alternarlas y reiniciar. Rechazar antes de fusionar una copia con documento v2 para una familia sin activar, aunque la otra ya esté activada. Verificar los bytes originales. La versión del documento es independiente de RG y de la API v2.

### A. Índice y migración en sombra, invisible

- **Ficheros** — `main.dart`, `fresh_install.dart`, `generation_storage.dart`, `family_store.dart`, `erase_all.dart` y nuevos `family_manifest.dart`, `family_index.dart` y `family_index_migration.dart`.
- **Contrato** — Tras reconocer la instalación y antes de arrancar entradas y motores, inspeccionar en solo lectura las tres disposiciones, sin llamar a `load()` ni reanudar diarios. Si hay borrado, transición sin resolver o lectura incierta, aplazar la migración. Escribir solo metadatos nuevos, primero el manifiesto y luego el índice en sombra. Incluirlos en «Borrar todo» también en la ruta de `resetLocalData()`. En cada arranque, reutilizar el identificador del manifiesto si coincide la lista. Nadie lee el índice en sombra. Un fallo de la sombra no bloquea el arranque. La web sigue con su contenedor actual.
- **Pruebas** — Ambas versiones, tres disposiciones, marcas iOS presentes y ausentes, lista vacía, restauración, transferencia, renovación y borrado a medias. Inyectar fallos de disco y llavero y cortes entre escrituras. Repetir con índice ausente o corrupto y comprobar que el manifiesto mantiene el mismo `localFamilyId`.
- **Salida** — Mismo arranque visible, cero red de migración y nombres y datos previos idénticos byte a byte.

### B. Raíces y contenedores con una sola familia, invisible

- **Ficheros** — `main.dart`, `storage_providers.dart`, `storage_native.dart`, `listable_storage_native.dart`, `generation_storage.dart`, `generation_store.dart`, `recovery_store.dart`, `erase_all.dart`, `sync_v2_engine.dart` y `pairing_v2_flow.dart`.
- **Pruebas** — Leer un proveedor de familia desde la instalación debe fallar. Cruzar las dos raíces y probar colas, cachés, diarios y respuestas tardías. Forzar error al abrir el diario de recuperación y conservarlo con su clave y marca. Probar la poda a los 30 días sin tocar espacios vivos, heredados, retenidos o de dueño incierto. Interrumpir el borrado global por inventario y por enumeración, también tras vaciar el llavero.
- **Diario de recuperación ilegible** — Se conserva con su clave y su marca, la familia se abre y se edita, y solo se detiene la recuperación hasta que la fase C traiga la reparación.
- **Salida** — Una familia visible con el mismo comportamiento. Solo la instalación reanuda el borrado global. Ninguna operación de familia alcanza la otra raíz.

**Estado (22-12-2026).** (Los cuatro primeros puntos los cierra C.) A y B hechas en `feat/familias-b2`, con dos rondas de seguridad en PASS. Sin publicar. Antes de publicar B:

- **No sacar B sin la reparación de C.** Un móvil sin familia con una restauración a medias y el diario ilegible no puede empezar de nuevo.
- Con el diario ilegible, cambiar «Yo» teniendo código de recuperación deja `family.recoveryPersonInvalidation` pendiente y la sincronización parada sin aviso (en 1.0.15 también). La reparación de C tiene que cerrarla. Un «quitar código» pendiente se olvida en ese estado.
- Hace falta un texto propio (es, ca y en) para un «Borrar todo» sin terminar: hoy sale «No se ha podido comprobar el bloqueo».
- Antes de D: preferencias `sync.*` por familia, `rootNavigatorKey` por sesión y vaciar los cambios pendientes al cerrar.
- Suite de pruebas: pasada entera al cerrar C (23-12-2026), menos las tres de navegador de `test/web_device`.

### C. Índice con autoridad, fase de mayor riesgo

- **Ficheros** — `main.dart`, `fresh_install.dart`, `family_index.dart`, `lock_gate_state.dart`, `lock_gate.dart`, `incoming_share.dart`, `incoming_invite.dart`, `recovery_providers.dart`, `recovery_file_listener.dart`, `transferred_gate.dart` y `erase_all.dart`.
- **Pruebas** — Actualizar con y sin A/B. Perder el índice o su clave, reconstruir tras PIN y detectar manifiestos duplicados o dañados. Probar bloqueo ilegible, última familia dañada, entrada en frío y nuevo bloqueo. Cortar cada fase de «Quitar esta familia» con y sin red, respuesta perdida e inventario dañado. Retirar la última, reiniciar y verificar el PIN. Rechazar sustituciones e invitaciones v1. Recuperar en vacío por los tres canales.
- **Salida** — Sin acceso ni entrega externa antes de desbloquear. Una avería lleva a reparación y ningún borrado individual alcanza el bloqueo ni otra raíz.

**Estado (23-12-2026).** Hecha en `feat/familias-b2`. La revisión de seguridad pidió cinco arreglos, ya hechos y a la espera de su segunda vuelta (abajo). Cierra también los cuatro primeros puntos del estado de B: reparación del diario ilegible, anulación de «Yo» y «quitar código» pendientes, texto de «Borrar todo» sin terminar, preferencias por familia, navegador por sesión y vaciado al cerrar.

Piezas: `PhoneController` (`app/phone.dart`) decide qué se abre. `PhoneApp` pone fuera el bloqueo, el tema y el idioma, y dentro la familia o la reparación. `ExternalInbox` retiene lo que llega de fuera. `FamilyIndexStore` guarda el índice y las operaciones. `FamilyRemover` quita una familia.

Decisiones donde el código y este ADR no decían lo mismo:

- **La familia se carga tapada, a la vez que se leen el bloqueo y el índice**, y no después del PIN (punto 4 del arranque). El PIN es una puerta y no cifra nada, así que cargar detrás protege lo mismo que en la 1.0.16 y el desbloqueo sigue siendo inmediato. Hasta que se abre la puerta no se enseña nada ni se entrega nada de fuera.
- **El índice solo manda con `family.index.active`**, que se escribe la última. Con la marca, un índice ausente o ilegible lleva a la reparación. Sin ella, y sin raíces `families.`, se abre la heredada y se publica tras el primer fotograma.
- **Los cambios de lista que la app ya sabía hacer** (crear, vaciar, instalar otra lista, recuperar) apuntan antes su raíz en `family.operations`. Si el índice y la raíz difieren, solo eso lo explica. Sin apunte, reparación.
- **Un índice ilegible nunca se sobrescribe solo.** Lo sustituye la reparación, a petición del usuario. Con raíces `families.` comprueba todas y no publica nada parcial.
- **El manifiesto de la raíz heredada se puede volver a escribir** si se perdió o quedó de otra lista. Su raíz no se confunde con ninguna, porque no lleva prefijo. Conserva el identificador del índice.
- **La primera familia de un móvil vacío usa la raíz sin prefijo**, como hasta ahora.
- **Quitar una familia tiene dos marcas en el índice:** `deleting` (falta confirmar la salida, la familia sigue entera) y `erasing` (ya solo queda borrar). Así un inventario perdido o dañado no deja media familia sin salida: se vuelve a hacer. Los nombres que dicen de quién es cada generación se borran los últimos.
- **Los ficheros exportados que ya estén en la carpeta temporal se quedan** al quitar una familia: van cifrados y no dicen de quién son, y `clearExports()` está prohibido aquí.
- **«Sustituir y unirte» de v2 se mantiene hasta E.** Apunta su cambio como los demás. Las invitaciones y el QR de v1 se han retirado. `joinFamily` queda solo para preparar familias v1 en las pruebas de migración.
- **Recuperar exige un móvil vacío por los tres canales**, con el código `has_family`, antes de cualquier petición. Una restauración ya apuntada sigue desde su diario, también con una familia presente.
- **El diario ilegible se aparta con su clave** (`family.recoveryJournalKept.*`) y no se borra. En una familia lo repara «Reintentar», o la sincronización si hay una anulación o una retirada pendiente. Sin familia, «Empezar de nuevo».

- **«Borrar todo» sin terminar va antes que el bloqueo.** Un borrado confirmado se acaba antes de leer ningún secreto. Mientras no pueda, se enseña su propio texto con «Reintentar» y sin PIN, que puede haberse borrado ya. No se ve nada de la familia.

Coste del arranque con una familia ya publicada, comparado con `main` (`10e1986a`): una lectura más del llavero (la clave del índice, de 25 a 26) y tres de fichero (índice, marca y borrado pendiente, de 11 a 14 contando los inventarios que ya había). Ninguna escritura ni ningún manifiesto. `test/app/phone_cost_test.dart` lo vigila.

Tras la revisión de seguridad (23-12-2026):

- **Al volver de segundo plano, el sistema entrega el enlace antes de avisar de la vuelta**, y el bloqueo aún no ha decidido. Desde `hidden`/`paused` hasta después de `resumed` no se entrega nada: se queda en memoria y sale cuando el bloqueo ha decidido, o tras el PIN.
- **Barrer espacios temporales exige saber cuál es la familia instalada.** La recuperada con un código vive en lo que fue uno de ellos. No se borra nada si un selector (`family.generations`, `family.legacyNamespace`) está en el inventario y se lee como ausente, si no hay una familia con identidad y documento, o si el índice nombra otra lista. La edad se quita al activar, y en el siguiente arranque a las que ya estaban activas. Esa comprobación solo lee algo cuando hay algo que borrar.
- **Un documento de cualquier generación cuenta como datos** al decidir si el móvil está vacío, salvo los espacios con edad. Con el llavero vacío, «Reconstruir» ya no acaba en un primer uso en ninguna de las cinco disposiciones. Con un índice válido y sin familias manda el índice.
- **La clave del diario de recuperación no se sustituye si el inventario la nombra** y la lectura no la devuelve.
- **«Reintentar», «Reconstruir» y «Empezar de nuevo» vuelven a leer el llavero.** Antes repetían la respuesta que ya tenía la app, también los vacíos.
- **Salir de la familia tiene tres respuestas:** el servidor lo confirmó, no había nada que dejar, o no se sabe. Sin servidor, con la familia cerrada o con otra lista ya abierta es «no se sabe», y la familia no se borra salvo «solo aquí». «Borrar todo» y «Dejar de sincronizar» también lo avisan.
- **Una raíz nueva no puede empezar sin índice con autoridad** (`beginChange` lanza), ni se publica solo la heredada si hay nombres `families.` y no hay índice válido.
- **Lo pendiente sobre las copias de fuera ya no aplaza la publicación** (código a medias, invitación sin confirmar, copia traspasada, diario ilegible, temporales de una escritura cortada, espacios con edad). Puede durar para siempre, no cambia qué familia es, y todo cambio de lista se apunta antes en las mismas colas. Siguen aplazando una restauración, una renovación, un cambio de «Yo» o de identidad, y el documento de una generación que nadie reclama.
- **Las otras familias en `erasing` se terminan de borrar con la lista ya en pantalla**, dentro del cerrojo de la abierta. Si no se puede, sigue la marca y se repite en el siguiente arranque.
- **Reconstruir conserva como `erasing` una familia a medio borrar**, sin exigir que esté entera. Tiene que decirlo el índice, o la nota y además el manifiesto de esa raíz; sin documentos basta la nota si la identidad no es de otra lista. Así el resto de una familia anterior nunca borra la que ocupa hoy su raíz.

Qué tiene que saber D:

- **Antes de añadir una familia, pedir `familyIndexPublicationProvider`** y seguir solo con `published` (o `noFamily`: la primera usa la raíz heredada). `operation` se resuelve sola con red. `unavailable`, reintentando. `otherData` y `damaged` no se resuelven solas y necesitan un texto que lo diga; la familia abierta sigue funcionando.
- **`familyRemovalProvider` lanza `FamilyExitUnconfirmed`** cuando no se sabe si el móvil salió: ofrecer reintentar o «solo aquí» con el segundo aviso.
- **Las publicaciones del índice van de una en una por `PhoneController`.** Leer, cambiar y publicar por fuera de esa cola puede pisar una baja que se está terminando.

- `_publish` solo mantiene la entrada heredada. Quien cree una raíz `families.` publica la suya, después de apuntarla con `beginChange(raíz)`.
- Una entrada `deleting` se abre como las demás. Falta la interfaz que ofrezca reintentar la salida o quitarla «solo aquí» (`familyRemovalProvider`, con `onlyHere`), y que avise de lo pendiente.
- Con un índice válido, una raíz `families.` sin entrada no se comprueba al arrancar.
- Si la familia elegida no abre, la reparación todavía no ofrece abrir otra.

### D. Segunda familia local

- **Ficheros** — `family_controller.dart`, `family_index.dart`, `app.dart`, `router.dart`, `sync_controller.dart`, `exchange_v2.dart`, `people_screen.dart` y `settings_screen.dart`.
- **Pruebas** — Crear, renombrar, alternar y quitar junto a una heredada sincronizada con recuperación. Rechazar la quinta alta. Probar dos reservas simultáneas, edición, sorpresas, Deshacer, avisos y copias con destino incorrecto o cancelado. Cambiar sin red, reiniciar y volver con pendientes. Comprobar el primer fotograma y el tráfico.
- **Salida** — Solo sincroniza la abierta. El selector refleja alias, estado del código y pendientes. Cada importación exige destino confirmado y la otra familia queda intacta.

**Estado (23-12-2026).** Hecha en `feat/grupos-d`, a la espera de revisión de seguridad. En la interfaz la palabra es «grupo». Se puede crear un grupo vacío, cambiar, renombrar y quitar uno solo, hasta cuatro, con un único PIN. Unirse a otro llega con la fase E.

Piezas: `app/phone_groups.dart` (parte de `PhoneController`) hace los cambios, siempre en su cola. `phoneGroupsProvider` dice qué grupos hay y `groupActionsProvider` es lo único que la interfaz puede pedir. `groupsViewProvider` y `group_flows.dart` lo unen con las pantallas. Durante los cambios de grupo, `FamilySessions` tiene abiertas dos sesiones como mucho.

Decisiones:

- **El grupo elegido se carga al lado del abierto y lo sustituye en un solo fotograma.** Si no se abre, no ha cambiado nada: queda el de antes y se avisa. No pasa por la cubierta ni por el bloqueo. Mientras dura no se puede tocar nada, y solo a partir de 250 ms se enseña «Abriendo».
- **El que se deja se cierra detrás**, con sus propias credenciales: un intento de envío de 2 s como mucho, que se corta si hace falta su sitio. Nadie espera a la red. Lo que no salió sigue pendiente en su raíz (`sync.unsent`) y se dice.
- **La red cede el paso a los guardados.** La primera subida espera fuera del cerrojo (`ensureCreated`). La petición queda en disco antes de enviarla y al volver se relee el estado. En las rondas automáticas ceden el paso las lecturas y los intentos reanudables de migración, revocación y actualización de la copia de recuperación. Si un guardado lleva un segundo esperando, la ronda trata la petición como una respuesta perdida (`V2FamilyLock.runSoon` y `giving_way.dart`). Las versiones del servidor y los diarios permiten comprobar lo que llegó antes de repetirlo. La misma regla se aplica al acuse de una invitación y a la retirada automática de una lista sin otros accesos. Crear, rotar o retirar un código conserva el turno hasta conocer el resultado. Una cancelación concurrente podría dejar un código que el móvil cree activo y el servicio ya ha retirado.
- **Un cambio espera 2 s como mucho al grupo abierto.** Si algo que ha pedido la persona (crear un código, emparejar) lo tiene cogido más tiempo, el cambio falla, el grupo sigue abierto y la pantalla queda libre. Lo que se apunta del grupo que se dejó espera fuera de la cola (`_afterwards`). Poner al día el índice tiene el mismo límite (`runSoon(within:)`), y se repite solo en cuanto el grupo queda libre.
- **El índice se escribe después del cambio.** Si se corta antes, el siguiente arranque abre el grupo anterior, entero.
- **Una alta empieza por su reserva** (`FamilyOperations.additions`, con `beginAddition(raíz)`), que cuenta como plaza. Después, la lista nueva, su manifiesto y una única publicación del índice con los dos nombres y la selección. Un corte deja o un grupo entero o nada: el siguiente arranque borra las reservas que no llegaron al índice, después de pintar.
- **Los nombres mandan en el índice**, cifrado. La copia del manifiesto solo sirve para reconstruir. El nombre del móvil empieza vacío en el grupo nuevo: ni el modelo ni el que tenga en otro grupo.
- **Cada entrada recuerda cómo se dejó** (`seen`: sincronización, código, otros móviles, si no abrió). El selector no abre los demás grupos para enseñar su estado.
- **Quitar un grupo ya decidido no espera a otro arranque.** Si el abierto está ocupado más de 2 s, sus datos se borran en cuanto queda libre (`_endRemoval`).
- **Un grupo en `deleting` se ve como «Falta terminar de quitarlo»** y se puede abrir. En `erasing` ya no sale, pero ocupa plaza hasta que se borra.
- **Quitar un grupo que no está abierto lo carga un momento** para que el móvil salga con sus credenciales. Pide antes el PIN. «Borrar todo» hace lo mismo con todos y dice sus nombres.
- **Con varios grupos, lo que llega de fuera pregunta el destino.** Solo se pueden elegir los de la misma lista, y quien lo recibe la vuelve a comprobar. Espera a que no haya nada abierto encima, para no perder un borrador. Las copias hacen cola, hasta cuatro. Al cambiar de grupo, las que nadie ha contestado vuelven a `ExternalInbox` y las pregunta el siguiente.
- **Se quita el grupo que se pidió, no el que esté abierto cuando llega el turno.** Un cambio en marcha podía hacer que se borrara el otro. El identificador se mira dentro de la cola; `familyRemovalProvider`, que no lo lleva, falla si el grupo abierto ya no es el mismo.
- **«Borrar todo» registra primero el consentimiento en `family.confirmedErase`.** Si falla el registro, conserva los datos y la pertenencia a los grupos. Con la marca guardada, intenta salir en paralelo de los grupos que puede abrir, con un plazo común de unos 10 s. Las claves siguen accesibles y el barrido espera a esas salidas. Después borra el móvil aunque falte alguna confirmación y avisa de las salidas que el servidor no confirmó. La marca anota además qué quedaría por decir (que este móvil o una web pueden seguir en los grupos, y si eran varios; ni nombres ni claves). Mientras la salida no responde es «puede seguir»; con respuesta, la que sea, y nada si se confirmó. Si el borrado se termina al volver a abrir, se avisa una vez sobre el primer uso.
- **Desde la reparación se guarda el mismo consentimiento antes de intentar las salidas.** Si se interrumpe el proceso durante las salidas o el barrido, el arranque termina el borrado local antes del bloqueo. Si el disco impide empezar el barrido después de guardar la marca, el móvil muestra «Borrar todo» sin terminar y conserva la marca para reintentar. Al acabar, avisa como en Ajustes de las salidas y de la entrada sin confirmar; un grupo que no abre cuenta como sin confirmar.
- **Con varios grupos, unirse estaba cerrado** hasta la fase E, que lo abre: el grupo de la invitación se añade aparte.
- **Con varios grupos, la reparación y la pantalla de «pasado a otro móvil» ofrecen abrir los demás.**
- **Un grupo que no abrió se puede volver a probar sin dejar el abierto** (`GroupActions.check`): vuelve a leer el llavero, lo carga al lado, lo descarta y apunta si sigue sin abrirse. Antes de ofrecer quitarlo se prueba buscando otra vez los grupos (si lo que está mal es el índice, se abre), porque quitado así no sale del servidor. Y se prueba otra vez después de confirmar y del PIN, en el mismo turno de la cola que el borrado (`remove` con `onlyIfBroken`): si se abre, no se borra nada (`GroupOpensAgain`). La pantalla del grupo ofrece «Quitar este grupo del móvil», con los mismos pasos que la ficha, y no «Borrar todo», que ahí se leería como «borrar este grupo»: «Borrar todo» queda en Ajustes y en la reparación, cuando no abre nada. «Volver a buscar los grupos» reconstruye además el índice con la familia abierta, bajo su cerrojo y en la cola de grupos: es la misma reconstrucción de la reparación, que publica todo o nada. Cambiar a un grupo marcado así también vuelve a leer el llavero. Ninguna de las tres cosas borra nada.

- **Un grupo que falla al cargarse se deja a los 0,8 s del primer error**, tras dos reintentos (antes podía dejar la pantalla parada 20 s). Queda abierto el de antes.
- **Ningún grupo se barre ni se sustituye si el llavero calla una lectura.** `phone_groups_doubt_test.dart` calla de una en una todas las de arrancar y cambiar, con los dos grupos en espacios que fueron temporales y con más de 30 días.

Coste con un solo grupo: el mismo que en C (40 lecturas hasta la lista y 5 después). `test/app/phone_cost_test.dart` no ha cambiado.

Coste de un cambio: unas 11 claves nuevas del llavero la primera vez y ninguna al volver, 11 lecturas de fichero y dos inventarios. En pruebas, con 8 ms por clave y 2 ms por fichero, unos 180 ms la primera vez y 65 ms después. Falta medirlo en un móvil.

### E. Unirse e invitar por QR o enlace v2

- **Ficheros** — `pairing_v2_controller.dart`, `pairing_v2_flow.dart`, `join_qr_screen.dart`, `join_invite_screen.dart` y `invite_link_listener.dart`.
- **Pruebas** — Ambos canales y roles, oferta sin `syncId`, aprobación interrumpida, alta concurrente, lista duplicada o desconectada, límite de cuatro y 429 compartido tras reiniciar. Verificar la familia y persona al vincular la web.
- **Salida** — El alta se publica una vez, sin abandonar la anterior. Una lista conocida solo ofrece abrirse. Termina la primera versión.

**Estado (23-12-2026).** Hecha en `feat/grupos-e`, a la espera de revisión de seguridad y del diseño de sus pantallas, que son provisionales. El Worker, el protocolo, los formatos compartidos y las dependencias no cambian: al otro lado puede haber una 1.0.17 o una 1.0.18.

Dónde está:

- `app/lib/app/phone_join.dart` (`_PhoneJoin`): la entrada en otro grupo, su diario y su publicación. El estado que ven las pantallas es `groupJoinProvider` y lo que mandan, `GroupJoinActions` (`features/groups/application/group_join.dart`).
- `app/lib/features/groups/presentation/group_join_view.dart`: la vista provisional, dentro de `JoinInviteScreen`. Los estados y acciones para diseñarla, en la guía de diseño de los grupos, «Unirse».
- `app/lib/features/sync/application/invite_paces.dart`: el presupuesto de sondeos del móvil.

Decisiones:

- **La entrada es del móvil, no del grupo abierto.** Usa una red propia, sin familia ni almacenes. Se puede cambiar de grupo, crear otro o quitar el abierto mientras tanto, y la entrada sigue. Solo se prepara el contenedor del grupo nuevo (`families.prepare`) para instalarlo y publicarlo, en la cola de grupos y sin esperar a la red.
- **La invitación se lee antes de reservar nada.** Si la lista ya está en el índice, en el estado que sea, se ofrece abrirla y no se contesta: la invitación sigue sirviendo a otro móvil. Lo mismo si no quedan plazas.
- **El diario se escribe antes de contestar.** `join.pending`, un solo secreto en la raíz provisional, guarda la invitación, la respuesta exacta, las claves de este móvil, los nombres privados y el código que se confirmó. Con él se puede recoger siempre lo que aprobó la otra persona.
- **Una reserva sin diario está abandonada y se barre; una con diario sigue.** Se mira antes de barrer. Si el llavero no contesta, no se borra nada: conserva su plaza y se vuelve a mirar en el siguiente arranque.
- **Lo que no se había comparado se vuelve a enseñar; lo confirmado se termina solo.** Al arrancar con un código sin comparar, un aviso lleva a la pantalla. Lo que falta por hacer se queda en una franja encima de la app, no flotando sobre ella: no puede tapar un botón. Si ya se confirmó, el grupo aparece en cuanto lo aprueba el otro móvil, y se dice.
- **La plaza solo se libera cuando el servidor dice que la invitación ya no está** (24 h como mucho), o si la persona cancela. Nunca por el reloj del móvil ni por falta de red.
- **Antes de reenviar una respuesta se pregunta si llegó**, porque el servidor rechaza la segunda como si fuera de otro móvil.
- **Un corte entre instalar y publicar no necesita al servidor**: si el grupo está entero en disco, solo se publica. Si no, se limpia la raíz, menos el diario, y se instala otra vez con lo mismo.
- **Se publica y luego se abre.** El grupo entra en el índice con un nombre provisional, sin cambiar la selección. Quien está delante le pone nombre («Guardar y abrir»). Si no hay nadie, un aviso dice que ya está. Al publicar se vuelven a contar las plazas y a buscar la lista.
- **El nombre que nadie ha elegido se vuelve a pedir.** El nombre propuesto se anota en las preferencias del grupo hasta que se abre. Si la app se cierra antes, el siguiente arranque lo recuerda con un aviso que no se va solo, y «Abrir» lleva a la pantalla de los nombres. Se deja de pedir al abrir el grupo, al cambiarle el nombre o al quitarlo.
- **La invitación de un grupo que ya se tiene sirve para volver a él.** Decide la copia que nombra la invitación: la oferta firmada lleva el `syncId` del otro móvil, y se compara con el del grupo de aquí. Si es la misma y este móvil no está fuera, «Abrir». Si es otra, no basta con lo que diga este móvil de su sincronización (contra una copia vieja puede estar al día): «Volver a conectar este grupo» como única salida solo si está fuera o está solo en la suya (el otro lo quitó, o dejó de sincronizar y volvió a encenderla). Si en la suya hay más móviles, o no se puede descartar, las dos salidas, con «Abrir» primero, diciendo que conectarse deja la copia que comparte, y se repite en la confirmación, antes del PIN: con tres móviles, el que no sabe nada puede estar al día con el tercero. En el grupo abierto se mira el registro (un navegador no cuenta); en uno cerrado, los móviles que había al dejarlo. Si no se puede saber la copia (oferta sin `syncId`, o un cambio de lista a medias), las dos salidas, con «Abrir» primero y sin decir que sea otra.
- **Volver a conectar es siempre en su sitio.** Si el grupo no está abierto, primero se abre y la invitación espera en memoria 10 minutos. Si se eligió «Abrir» y resulta que el móvil está fuera, también se ofrece volver. Una clave no aceptada no borra ni oculta nada. Sustituir la lista sigue pidiendo confirmación, PIN, código y aprobación.
- **La invitación que no cabe espera a que haya sitio.** Vive en el móvil y no en el grupo, porque el que se quita puede ser el abierto. Cuando el sitio queda libre, la entrada sale delante una sola vez, tras el bloqueo y tras lo que esté abierto encima. Se olvida a los 10 minutos, al cerrar su pantalla, al pedir otra o con «Borrar todo». El límite se dice al llegar: con los cuatro sitios ocupados la invitación se abre sin preguntar (solo así se sabe si es de un grupo que ya está, y no se escribe nada en el servidor) y el nombre de este móvil se pide junto al límite. Al quedar un sitio, la entrada sigue sola solo si ya se había pedido; si no, vuelve a su formulario con el nombre escrito y no contesta nada hasta que alguien pulsa el botón.
- **Volver a conectar usa la raíz del grupo.** Solo acepta una invitación de su propia lista. Otra se rechaza con `pairing_other_group`. Para un grupo que no está abierto, primero se abre. Se prepara el documento aprobado en otra generación y su activación guarda, en la misma escritura del directorio, la salida pendiente de la anterior. Si la app se cierra antes de activar, el grupo conserva su copia anterior. Tras activar, la copia anterior queda cifrada en su propia generación. Sus cambios pueden enviarse a los móviles que siguen allí y su última escritura remota se conserva incluso si ya no queda otro móvil. La nueva copia permanece separada. Si falla la red, la nueva copia puede abrirse con los accesos anteriores pendientes de retirar. El grupo reintenta esa salida al abrirse y mientras está en primer plano.
- **El presupuesto de sondeos es del móvil** (`InvitePaces`): 60 peticiones por minuto entre todas las invitaciones, y un 429 las para a todas. Se guarda, con la invitación como resumen, para que reiniciar no lo estrene. Cada invitación conserva además su límite de 25 por minuto.
- **Sin nadie delante se pregunta menos**: a los 10 minutos, una vez por minuto; y si falta comparar el código, cada 5.
- **Solo hay una entrada a la vez.** Otra invitación espera a que la primera termine o se cancele.
- **Invitar y vincular una web son del grupo abierto.** Cambiar de grupo con una invitación enseñada la cancela, también en el servidor. Si ya se había dicho que los códigos coinciden, el cambio espera a que termine la aprobación, y si tarda más de 2 s no se hace.
- **«Borrar todo» para la entrada y borra también su raíz.** Con el consentimiento guardado, nada la retoma, tampoco una publicación que ya estaba en la cola. El diario sigue en el llavero hasta el barrido. Si el código ya se confirmó, el borrado avisa de que este móvil puede seguir saliendo en el grupo de la invitación.
- **Cancelar es definitivo.** Se apunta en `family.operations` (`abandoned`) antes de borrar el diario. Si algo no se puede borrar, lo termina el siguiente arranque.
- **Un diario que ya no se puede seguir** (dañado, o de un protocolo anterior tras actualizar) se borra y se dice con el aviso de la invitación que ya no vale.
- **Un grupo instalado y sin publicar solo se da por incompleto si el llavero lo confirma** (`isInstalledWhole`). Si calla una clave que tiene, no se borra ni se publica nada y se vuelve a intentar.
- **`leftoverDevice` dice que el otro móvil puede enseñar este como conectado.** Es así si el servidor llegó a decir que estaba aprobado, si se cancela después de confirmar el código, o si la invitación desaparece con el código confirmado y hace más de 2 minutos que no se sabía que seguía pendiente.
- **Sin ningún grupo en el móvil**, unirse es lo de siempre: mismo código, mismas pantallas y mismas peticiones.


### F. Posterior, recuperar con otras familias instaladas

- **Ficheros** — `recovery_controller.dart`, `recovery_providers.dart`, `recovery_file_flow.dart`, `recovery_file_listener.dart` y `recovery_restore_screen.dart`.
- **Contrato** — Solo aquí se enmienda el ADR 0008. Sustituir la exigencia de móvil vacío por validación del destino. Guardar intención cifrada y espacio provisional por operación. Tras autenticar GHR 2, comprobar `listId`, `syncId` y `deviceId` y reservar una plaza antes de `/claim`. Registrar el traspaso al diario de destino antes de retirar la intención.
- **Pruebas** — Palabras, QR y GHK con y sin contraseña. Cortar antes y después de `/claim` y al publicar. Repetir la petición exacta y rechazar duplicados, identidad incompatible o falta de plaza antes de reclamar.
- **Salida** — Se recupera una sola vez en su raíz sin cambiar datos ni permisos de las demás.

Este ADR mantiene el Worker, los protocolos y formatos compartidos, la fusión por campo y las dependencias actuales. Sin cuentas ni analítica.
