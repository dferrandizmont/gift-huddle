# W1 · Revisión de `unreachable` de la web 1.0.11

La compilación de comprobación en `5510fb7a` (web Wasm con nombres, Flutter 3.47.7 y Dart 3.13.5) reproduce los 206 avisos de QA frente a 1.0.9. El binario revisado tiene SHA-256 `c4d0d398e62135b9254db87c3cffd3c75094fd8c8e8cd9df053c02c2927ca866`. Las líneas de las tablas corresponden a su volcado `build/web_check/main.wat` de `wasm-opt --all-features --print`.

En las 206 entradas se revisaron las 661 trampas que cuenta la guarda, incluidas las ya admitidas en las 24 funciones que crecen. El seguimiento del flujo en el WAT dio 610 `try` sin caída de control, 38 `loop` con salida por salto y 2 `if` cuyas ramas salen antes de la trampa. En los `try` se siguieron tanto el cuerpo como los manejadores Dart y JS hasta sus destinos. Los bucles de reanudación vuelven a su etiqueta o salen a un bloque exterior. Para las 11 trampas restantes se comprobaron las llamadas Dart de tipo `Never`, los usos de los dos stubs y la rama que monta el listener móvil. Todas las entradas resultaron legítimas.

Las llamadas de tipo `Never` se conservan en el WAT. `SurpriseMigration._progress` termina lanzando `SurpriseMigrationRetry` o `V2ListGoneException`. `SyncV2Client._migrationFail` lanza según la respuesta o delega en `SyncV2Client._fail`, que también lanza.

Se mantuvieron los motivos de las entradas con el mismo recuento. Se ajustaron a la baja 8 entradas ya revisadas y se retiraron las 32 que ya cuentan cero.

## Entradas nuevas o que crecen

| Símbolo en la guarda | Antes → ahora | Veredicto | Motivo en el WAT | Líneas de las trampas |
| --- | ---: | --- | --- | --- |
| `AppSyncV2Local.raiseCommonFormatFloor inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2063591 |
| `CommonV2Cycle._retryFile inner` | 0 → 5 | Legítima | `try` sin caída ×5. | 1438036, 1438127, 1438681, 1438738, 1438855 |
| `CommonV2Cycle.openFull closure resolveWriter at package:regalos/features/sync/application/common_v2.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1378686 |
| `CommonV2Cycle.openFull inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1375600 |
| `CommonV2Cycle.receiveFile inner` | 4 → 5 | Legítima | `try` sin caída ×4, `loop` con salida por salto ×1. | 2313846, 2314378, 2314948, 2315755, 2315805 |
| `CommonV2Cycle.retryFiles inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1453155, 1453205 |
| `DeviceKeysStore.matchesRevision closure at package:regalos/features/family/data/device_keys_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1286655 |
| `DeviceKeysStore.read inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1131482 |
| `DeviceKeysStore.readWithRevision closure at package:regalos/features/family/data/device_keys_store.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1131737, 1131848, 1131919 |
| `DevicePublicKeys.toJson \28MethodCallShape\28toJson\29\29` | 0 → 1 | Legítima | Stub del despacho dinámico para toJson. El registro serializa keys.signing y keys.agreement directamente y las llamadas a toJson reciben los registros, que contienen los campos ya codificados. | 1125487 |
| `EngineRecoveryReader._read inner` | 4 → 10 | Legítima | `try` sin caída ×9, `loop` con salida por salto ×1. | 1272145, 1272232, 1272492, 1272650, 1272807, 1273062, 1273182, 1273365, 1273523, 1273573 |
| `EngineRecoveryReader._readWorkspace inner` | 17 → 21 | Legítima | `try` sin caída ×20, `loop` con salida por salto ×1. | 1275850, 1275980, 1276140, 1276247, 1276340, 1276429, 1276526, 1276595, 1276836, 1277205, 1277546, 1277758, 1277816, 1278042, 1278129, 1278210, 1278305, 1278376, 1278473, 1278678, 1278728 |
| `FamilyController._commitGiftDeletion inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1146622 |
| `FamilyController._commitGiftId inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1147151 |
| `FamilyController._commitPendingDelete inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1145110 |
| `FamilyController._deletePublicGiftWithUndo closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1725032 |
| `FamilyController._ensurePendingDeletesLoaded inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1357692 |
| `FamilyController._finishPendingDelete inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1145431 |
| `FamilyController._giftEditBlocked inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1747453, 1747514, 1747800 |
| `FamilyController._mergeRemoteWithinLock closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 5 | Legítima | `try` sin caída ×5. | 2036675, 2037786, 2037909, 2038102, 2038510 |
| `FamilyController._reportDeleteFailure inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1035413, 1035497, 1035818 |
| `FamilyController._restorePendingDeletes inner` | 0 → 5 | Legítima | `try` sin caída ×5. | 1010513, 1010588, 1010941, 1011031, 1011096 |
| `FamilyController._saveNewLocalFamily inner` | 0 → 1 | Legítima | `try` sin caída ×1. Se llama a FamilyStore.raiseCommonFormatFloor en 2750063. Las esperas, la finalización de la escritura y ambos manejadores de error salen del try. | 2750200 |
| `FamilyController._savePendingDeletes inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1011757 |
| `FamilyController._scheduleDelete closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1144759 |
| `FamilyController.build inner` | 1 → 3 | Legítima | `try` sin caída ×3. | 999946, 1000017, 1001111 |
| `FamilyController.deleteGiftWithUndo closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1724317, 1724405, 1724657 |
| `FamilyController.flushPendingDeletes closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 2178089, 2178201, 2178345, 2178395 |
| `FamilyController.hasPendingMigrationUndoWithinLock closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1427808 |
| `FamilyController.installMigratedCommonWithinLock closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2039230 |
| `FamilyController.installMigratedCommonWithinLock inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2063344 |
| `FamilyController.mergeCommon inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2035967 |
| `FamilyController.mergeCommonWithinLock inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2036143 |
| `FamilyController.mergeRemoteWithinLock inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2311766 |
| `FamilyController.undoDeleteGift closure at package:regalos/features/family/application/family_controller.dart inner` | 1 → 4 | Legítima | `try` sin caída ×4. | 1718698, 1718851, 1718922, 1719135 |
| `FamilyController.visibleGiftDeleteDeadline inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1719395 |
| `FamilyController.visiblePendingGiftDeletes inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1038187 |
| `FamilyStore._eraseInventory closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1212804 |
| `FamilyStore._readSurpriseMigrationJournal inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1265817 |
| `FamilyStore._recoverySlotFiles inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1213498 |
| `FamilyStore._surpriseMigrationDeviceFiles inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1067336 |
| `FamilyStore.captureRegistryRevision closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 2 | Legítima | `try` sin caída ×2. | 1474458, 1474892 |
| `FamilyStore.hasRecoverySlotProgress closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1273839 |
| `FamilyStore.installLegacyFamily inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2285255 |
| `FamilyStore.readCommonKeyMode closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1267365 |
| `FamilyStore.readLegacyMigrationScopes closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1268091, 1268141 |
| `FamilyStore.readRecoveryBootstrap closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2123906 |
| `FamilyStore.readRecoverySlotBlock closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1461366, 1461568, 1461712 |
| `FamilyStore.readSlots closure load at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1081136 |
| `FamilyStore.readSurpriseMigrationJournal closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1267565 |
| `FamilyStore.saveCommonKeyMode closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1266769 |
| `FamilyStore.saveRecoverySlotBlock closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1460213 |
| `FamilyStore.touchRecoveryWorkspace closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1270283 |
| `FamilyStore.updateSurpriseMigrationJournal closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1260789 |
| `GenerationStore._localIdentityHistory inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1510974, 1511053, 1511372 |
| `GenerationStore.pruneRecoveryWorkspaces closure at package:regalos/features/family/data/generation_store.dart inner` | 0 → 11 | Legítima | `try` sin caída ×10, `loop` con salida por salto ×1. | 1497261, 1497534, 1497827, 1497886, 1497994, 1498608, 1498779, 1498869, 1498967, 1499091, 1499141 |
| `GiftDeleteStore._decode inner` | 0 → 5 | Legítima | `try` sin caída ×5. | 1026646, 1026827, 1026977, 1027067, 1027138 |
| `GiftDeleteStore._readBytes inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1031839, 1031933, 1032010 |
| `GiftDeleteStore._readKey inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1029576, 1029734, 1029811 |
| `GiftDeleteStore.read closure at package:regalos/features/family/data/gift_delete_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1195326 |
| `GiftDeleteStore.save closure at package:regalos/features/family/data/gift_delete_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1016691 |
| `LegacyContributionEnvelope.open inner` | 0 → 4 | Legítima | `try` sin caída ×4. | 1403802, 1403936, 1404005, 1404314 |
| `LegacyContributionEnvelope.seal inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1408991 |
| `PairingV2Guest._openEpoch inner` | 0 → 6 | Legítima | `try` sin caída ×5, `loop` con salida por salto ×1. | 2005749, 2005905, 2006088, 2006159, 2006242, 2006292 |
| `PairingV2Guest._openSimple inner` | 0 → 5 | Legítima | `try` sin caída ×5. | 2004605, 2004680, 2004799, 2004883, 2005000 |
| `PairingV2Host._resolveApproval inner` | 0 → 8 | Legítima | `try` sin caída ×8. Las esperas, la finalización y los manejadores de error Dart y JS desvían el control, incluido el salto a $block11 en los dos manejadores exteriores. | 2400885, 2400944, 2401072, 2401160, 2401293, 2401387, 2401560, 2401631 |
| `PairingV2Host.confirm closure at package:regalos/features/sync/application/pairing_v2_flow.dart inner` | 20 → 24 | Legítima | `try` sin caída ×23, `loop` con salida por salto ×1. Llamadas presentes a _requireCheckpointNotice (2395443), _package (2396770) y _resolveApproval (2399583). El bucle despacha el estado de reanudación. | 2395860, 2395947, 2396102, 2396261, 2396659, 2396947, 2397172, 2397419, 2397506, 2397854, 2398006, 2398152, 2398423, 2398673, 2398839, 2398971, 2399179, 2399329, 2399704, 2400000, 2400159, 2400429, 2400521, 2400571 |
| `PairingV2HostController._start closure at package:regalos/features/sync/application/pairing_v2_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2434062 |
| `PendingQueue.ackAll closure at package:regalos/features/web_device/application/pending_queue.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1843020 |
| `PendingQueue.ackAll inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1842489 |
| `PendingQueue.rewriteAtomic closure at package:regalos/features/web_device/application/pending_queue.dart inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1835408, 1835458 |
| `PersonViewNotifier.build inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1872500 |
| `RecoveryController._keepVerifiedFloor inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1216119 |
| `RecoveryController._step inner` | 1 → 3 | Legítima | `try` sin caída ×3. | 1249080, 1249184, 1250229 |
| `ShareService._readSupportedFloor inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2320145 |
| `ShareService._usesEpochExchange inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2319985 |
| `ShareService.importEnvelopeBytes closure at package:regalos/features/sharing/application/share_service.dart inner` | 1 → 2 | Legítima | `try` sin caída ×2. | 2311573, 2312511 |
| `SignedLegacyInventory.sign inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1423507 |
| `SignedLegacyInventory.verify inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1427552 |
| `StoredSyncV2Local._readLegacyRecoverySlots inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1460966, 1461037, 1461172 |
| `StoredSyncV2Local.installFullCommon inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1472583 |
| `StoredSyncV2Local.readRecoverySlot inner` | 1 → 2 | Legítima | `try` sin caída ×2. | 1460747, 1460845 |
| `SurpriseMigration._assignable inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1410083 |
| `SurpriseMigration._contribute inner` | 0 → 2 | Legítima | llamada a SurpriseMigration._progress, que siempre lanza ×1, `try` sin caída ×1. | 1408068, 1408124 |
| `SurpriseMigration._cut inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1374173 |
| `SurpriseMigration._fromObservation inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1411524 |
| `SurpriseMigration._installOpenedFull inner` | 0 → 14 | Legítima | `try` sin caída ×13, `loop` con salida por salto ×1. | 1447898, 1448013, 1449234, 1449281, 1449664, 1449762, 1449995, 1450160, 1450356, 1450499, 1450587, 1450671, 1450870, 1450920 |
| `SurpriseMigration._inventory inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1423100 |
| `SurpriseMigration._localSources inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 1424702, 1424791, 1425838, 1425888 |
| `SurpriseMigration._personView inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1373502 |
| `SurpriseMigration._prepare inner` | 0 → 7 | Legítima | llamada a SurpriseMigration._progress, que siempre lanza ×3, `try` sin caída ×3, `loop` con salida por salto ×1. | 1364505, 1368905, 1369631, 1369989, 1370073, 1370188, 1370238 |
| `SurpriseMigration._readContribution inner` | 0 → 16 | Legítima | `try` sin caída ×16. | 1397587, 1397855, 1397924, 1398375, 1398878, 1399195, 1399303, 1399491, 1399596, 1399815, 1399912, 1400037, 1400608, 1400673, 1401247, 1401419 |
| `SurpriseMigration._readQueueContribution inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1403362 |
| `SurpriseMigration._receiptFor inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1427213, 1427263 |
| `SurpriseMigration._secret inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1405594 |
| `SurpriseMigration._sponsorView inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1412396, 1412446 |
| `SurpriseMigration._tryObservation` | 0 → 1 | Legítima | `try` sin caída ×1. | 1371786 |
| `SurpriseMigration._visibleEditsConfirmed inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1451922 |
| `SurpriseMigration._visibleTooLarge inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1372803, 1372857, 1372971 |
| `SurpriseMigration.fullUpload inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1384303 |
| `SurpriseMigration.observeLegacySlots inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1429701, 1429751 |
| `SurpriseMigration.openConfirmed inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1454611 |
| `SurpriseMigration.prepare inner` | 0 → 6 | Legítima | `try` sin caída ×6. | 1362391, 1362472, 1362533, 1362693, 1362764, 1362958 |
| `SurpriseMigration.rememberObservation inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1411837 |
| `SurpriseMigration.synchronizeFull inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1444072, 1444147, 1444805 |
| `SyncController._handleV2Failure inner` | 0 → 4 | Legítima | `try` sin caída ×4. | 2080318, 2080528, 2080612, 2081174 |
| `SyncController._once inner` | 14 → 19 | Legítima | `try` sin caída ×19. | 2065368, 2065464, 2066249, 2066361, 2066465, 2066666, 2066846, 2066949, 2067034, 2067139, 2067420, 2067524, 2067735, 2067855, 2068027, 2068211, 2068341, 2068674, 2068898 |
| `SyncController._onceV2 closure at package:regalos/features/sync/application/sync_controller.dart inner` | 0 → 18 | Legítima | `try` sin caída ×17, `loop` con salida por salto ×1. | 1285748, 1285909, 1286055, 1286226, 1286276, 2080097, 2082157, 2112732, 2112846, 2112913, 2113198, 2113333, 2113452, 2113692, 2113776, 2113857, 2113957, 2115677 |
| `SyncController._onceV2 closure confirmedRemoved at package:regalos/features/sync/application/sync_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2112206 |
| `SyncController.acceptSurpriseMigrationNotice closure at package:regalos/features/sync/application/sync_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2323367 |
| `SyncController.acceptSurpriseMigrationNotice inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2323137 |
| `SyncController.stopSyncing closure at package:regalos/features/sync/application/sync_controller.dart inner` | 1 → 2 | Legítima | `try` sin caída ×2. | 2223987, 2224484 |
| `SyncV2Client._migration inner` | 0 → 7 | Legítima | `try` sin caída ×6, llamada a SyncV2Client._migrationFail, que siempre lanza ×1. | 1384669, 1384791, 1384956, 1384992, 1385076, 1385171, 1385332 |
| `SyncV2Client._putSnapshot inner` | 0 → 6 | Legítima | `try` sin caída ×5, llamada a SyncV2Client._migrationFail, que siempre lanza ×1. | 1319738, 1319880, 1320009, 1320218, 1320289, 1320495 |
| `SyncV2Client.announceCommonFormat inner` | 1 → 4 | Legítima | `try` sin caída ×3, llamada a SyncV2Client._migrationFail, que siempre lanza ×1. | 1458631, 1458753, 1458800, 1458954 |
| `SyncV2Engine._applySnapshot closure at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 7 | Legítima | `try` sin caída ×7. | 1314290, 1314369, 1314573, 1316170, 1323421, 1429977, 1443930 |
| `SyncV2Engine._applySnapshot closure enqueue at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1361505 |
| `SyncV2Engine._applySnapshot inner` | 0 → 19 | Legítima | `try` sin caída ×17, `if` con ramas que salen ×1, `loop` con salida por salto ×1. | 1290294, 1290382, 1290899, 1291060, 1291145, 1291220, 1291336, 1291411, 1292119, 1299130, 1299252, 1303494, 1304248, 1304377, 1304474, 1304709, 1304911, 1309539, 1309589 |
| `SyncV2Engine._clearCreationIntent inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2124210, 2124300, 2124371 |
| `SyncV2Engine._confirmExistingCreation inner` | 0 → 10 | Legítima | `try` sin caída ×10. | 2119608, 2119754, 2119880, 2120001, 2120125, 2120214, 2121057, 2121212, 2121273, 2121532 |
| `SyncV2Engine._downloadSlot inner` | 0 → 2 | Legítima | `try` sin caída ×2. | 1459504, 1459849 |
| `SyncV2Engine._ensureCreated inner` | 1 → 3 | Legítima | `try` sin caída ×3. | 2117575, 2117650, 2118118 |
| `SyncV2Engine._finishCreate inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2118884 |
| `SyncV2Engine._finishLocalRevocations inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1466339, 1466389 |
| `SyncV2Engine._once closure at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 7 | Legítima | `try` sin caída ×7. | 1289352, 1464512, 1464646, 1464732, 1464820, 1464910, 1465714 |
| `SyncV2Engine._prepareCreate closure sealCreate at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2123224 |
| `SyncV2Engine._prepareCreate inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2122782 |
| `SyncV2Engine._preserveChangedSlots inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1358988 |
| `SyncV2Engine._preserveSlotsBeforeRegistryChange inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1467084 |
| `SyncV2Engine.sync closure at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1282761 |
| `VaultService._authorizePin inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1941083, 1941133 |
| `VaultService._unlock inner` | 0 → 11 | Legítima | `try` sin caída ×11. | 1938672, 1938929, 1939085, 1939306, 1939412, 1939496, 1939591, 1939737, 1939939, 1940120, 1940226 |
| `VaultService.atomicUpdate closure at package:regalos/features/web_device/application/vault_service.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1834620 |
| `VaultService.prepareUnlock closure at package:regalos/features/web_device/application/vault_service.dart inner` | 0 → 4 | Legítima | `try` sin caída ×4. | 2141187, 2141318, 2141432, 2141538 |
| `VaultService.upgradeStore closure at package:regalos/features/web_device/application/vault_service.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1779796 |
| `WebGateController. closure at package:regalos/features/web_device/application/web_gate_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2139492 |
| `WebGateController._openVault inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2139809 |
| `WebGateController._prepareBrowserStore inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2170955 |
| `WebGateController._vaultAction inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2140783, 2140852, 2141000 |
| `WebGateController.cancelTakeover inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2019883 |
| `WebPairingGuest.enroll inner` | 1 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 2144921, 2145029, 2145142, 2145192 |
| `WebSecrets.resolveOwnPhoneView inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 1819403, 1819573, 1819642, 1819692 |
| `WebSessionController. closure at package:regalos/features/web_device/application/web_session_controller.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2169883 |
| `WebSessionController._open inner` | 8 → 12 | Legítima | `try` sin caída ×12. | 2026990, 2027174, 2027295, 2027374, 2027587, 2027675, 2027782, 2027874, 2028087, 2028287, 2028446, 2028622 |
| `WebSessionController._waitForLock inner` | 0 → 5 | Legítima | `try` sin caída ×4, `loop` con salida por salto ×1. | 2137421, 2137691, 2137849, 2137944, 2137994 |
| `WebSessionController.withVaultStoreLease inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 2136630, 2136774, 2136864, 2136918 |
| `WebSyncEngine._candidateRg4 inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1847647, 1847697 |
| `WebSyncEngine._putLegacyContribution inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1800886, 1800989, 1801100 |
| `WebSyncEngine._read inner` | 11 → 13 | Legítima | `try` sin caída ×12, `loop` con salida por salto ×1. | 1809695, 1809760, 1809911, 1810536, 1810667, 1810772, 1810946, 1811079, 1811874, 1812160, 1812247, 1813201, 1813251 |
| `WebSyncEngine._readFormat4 inner` | 0 → 11 | Legítima | `try` sin caída ×10, `loop` con salida por salto ×1. | 1826209, 1826480, 1826567, 1827525, 1828042, 1828202, 1828510, 1828626, 1828721, 1830023, 1830073 |
| `WebSyncEngine._reconcileLegacyQueueIfNeeded inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1830561 |
| `WebSyncEngine._refreshRg4Identity inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1839934, 1840017, 1841355 |
| `WebSyncEngine._syncLegacyMigration inner` | 0 → 7 | Legítima | `try` sin caída ×6, `loop` con salida por salto ×1. | 1795643, 1795718, 1797054, 1797162, 1799334, 1799968, 1800018 |
| `WebSyncEngine._syncOnce inner` | 23 → 28 | Legítima | `try` sin caída ×27, `loop` con salida por salto ×1. Llamadas presentes a _read, _syncInbox y _syncLegacyMigration. Los saltos cubren la suspensión, la finalización y la entrega de errores. | 1789266, 1789461, 1789578, 1789739, 1789958, 1790266, 1790350, 1790631, 1790715, 1791135, 1791253, 1791373, 1791450, 1791589, 1791748, 1792023, 1792141, 1792262, 1792339, 1792718, 1792866, 1793117, 1793274, 1793437, 1793504, 1793621, 1793706, 1793756 |
| `WebSyncEngine.acceptRg4PrivacyNotice closure at package:regalos/features/web_device/application/web_sync_engine.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1944831 |
| `WebSyncEngine.cascadeDocRg4 inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2134422 |
| `WebVaultUpgradeCoordinator.markOpenVault inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2140530 |
| `_BrowserSessionPlatform._acquire inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2018366 |
| `_BrowserSessionPlatform._isPending inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2171543, 2171702, 2171773 |
| `_BrowserSessionPlatform._queueTakeover inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 2139044, 2139186, 2139265, 2139315 |
| `_CappedOutput.writeBytes` | 0 → 1 | Legítima | Stub de la sobreescritura. Inflate de archive 4.6.0 usa writeByte, writeStream y writeBackReference para este OutputMemoryStream. La llamada a writeBytes de _drain se reserva al sumidero que se configura al recibir otra clase de salida. | 1166582 |
| `_DeniedFiles.read inner` | 0 → 1 | Legítima | `try` sin caída ×1. El almacén restringido lanza WebOperationException. El estado asíncrono entrega el error al Future antes de salir del try. | 2136329 |
| `_GiftEditorScreenState._delete closure at package:regalos/features/gifts/presentation/gift_editor_screen.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1716905, 1717058, 1717177 |
| `_ReopenedGiftDeleteNoticeState._showNext closure at package:regalos/features/family/presentation/reopened_gift_delete_notice.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2325702, 2325853, 2326020 |
| `_SurpriseNoticeListenerState._check` | 0 → 1 | Legítima | El callback pertenece al ciclo de vida de SurpriseNoticeListener, que se monta en la rama nativa. El trap sigue al resultado descartado de State.widget tras la comprobación de noticeRequired. | 2321954 |
| `_SurpriseNoticeListenerState.build` | 0 → 1 | Legítima | El WAT descarta el resultado de State.widget. RegalosApp(webSession: true) omite la rama nativa en la que se monta SurpriseNoticeListener. La web construye WebPrivacyNoticeDialog. | 2321853 |
| `_SurpriseNoticeSheetState._accept inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2322738, 2322838, 2322929 |
| `_WebBootstrapState._buildGate closure at package:regalos/app/web_bootstrap.dart inner` | 0 → 5 | Legítima | `try` sin caída ×4, `loop` con salida por salto ×1. | 1784506, 1784690, 1784902, 1784952, 2017969 |
| `_WebBootstrapState._closeGate inner` | 0 → 6 | Legítima | `try` sin caída ×5, `loop` con salida por salto ×1. | 2166758, 2166817, 2166947, 2167095, 2167136, 2167190 |
| `_WebBootstrapState._createGate inner` | 1 → 3 | Legítima | `try` sin caída ×2, `loop` con salida por salto ×1. | 2169360, 2169450, 2169504 |
| `_WebBootstrapState._initialize inner` | 1 → 10 | Legítima | `try` sin caída ×9, `loop` con salida por salto ×1. | 2164298, 2164385, 2164645, 2164835, 2164973, 2165121, 2165251, 2165447, 2165554, 2165604 |
| `_WebPrivacyNoticeDialogState._accept inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1943530, 1943650, 1943741 |
| `_WebPrivacyNoticeDialogState._learnMore inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1944083 |
| `_accessV4 inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1862479 |
| `_argon2id inner_41094` | 0 → 1 | Legítima | `try` sin caída ×1. Renumeración de la KDF de recuperación. Llamada a DartArgon2id.deriveKey en la línea 2250500. La suspensión, el resultado y los errores salen del try. | 2250663 |
| `_checkpointFormat` | 0 → 1 | Legítima | `try` sin caída ×1. | 2004326 |
| `_checkpointKid` | 0 → 1 | Legítima | `try` sin caída ×1. | 2006369 |
| `_open inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 1376521, 1376592, 1376739 |
| `_openEpochCheckpoint inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2006677 |
| `_openSimpleCheckpoint inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 2005259 |
| `_pickWhileSeen inner` | 4 → 6 | Legítima | `try` sin caída ×5, `loop` con salida por salto ×1. El bucle de reanudación termina con un salto a $block10 al completar el selector o al devolver un resultado vacío. Los manejadores de error también salen por salto. | 2577726, 2577806, 2578061, 2578203, 2578309, 2578359 |
| `_readCommon inner` | 0 → 11 | Legítima | `try` sin caída ×11. | 1418737, 1418810, 1418925, 1418961, 1419032, 1419100, 1419248, 1419319, 1419363, 1419477, 1419626 |
| `_readPersonView inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1734641 |
| `_readSlot inner` | 0 → 8 | Legítima | `try` sin caída ×8. | 1417505, 1417568, 1417831, 1417867, 1417938, 1418010, 1418277, 1418375 |
| `_requireCheckpointNotice inner` | 0 → 1 | Legítima | `try` sin caída ×1. El WAT retorna para formatos distintos de 4. El caso 4 espera el estado del aviso y puede lanzar SurpriseMigrationNoticeRequired. Las tres rutas salen del try. | 2408453 |
| `_sameJsonValue` | 0 → 1 | Legítima | `if` con ramas que salen ×1. | 1318884 |
| `_saveGiftStatus inner` | 0 → 3 | Legítima | `try` sin caída ×3. Se llama a FamilyController.setGiftStatus en 2577270. La suspensión, el retorno y los manejadores de error saltan fuera de los try. | 2577325, 2577419, 2577549 |
| `_seal inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1322618 |
| `_seal inner_21920` | 0 → 1 | Legítima | `try` sin caída ×1. | 1331306 |
| `_verifiedCheckpointRegistry inner` | 0 → 3 | Legítima | `try` sin caída ×3. | 2006777, 2006848, 2006991 |
| `acknowledgeWebCheckpoint closure at package:regalos/features/web_device/application/web_common.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1841980 |
| `acknowledgeWebCheckpoint inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1841693 |
| `collectLegacySurpriseSources inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1415756, 1415806 |
| `decodeFamilyDocBody` | 0 → 1 | Legítima | `try` sin caída ×1. | 1377589 |
| `giftRecipientAccessProvider closure at package:regalos/features/family/application/protection_providers.dart inner` | 3 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. | 1858958, 1859133, 1860725, 1860775 |
| `legacyFamilyPrefix inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1014098 |
| `main inner_3922` | 0 → 1 | Legítima | `try` sin caída ×1. Renumeración de main. El arranque web finaliza el Future y retorna. Los manejadores Dart y JS también salen del try. | 410606 |
| `preserveAcceptedSurprises inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1359551, 1359601 |
| `readPersonViewNow inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1734958 |
| `runVaultTransaction closure at package:regalos/features/web_device/data/vault_transaction.dart` | 1 → 2 | Legítima | `try` sin caída ×2. | 1766261, 1766431 |
| `sanitizeExchangeDocFor inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1440486 |
| `sealCommonEnvelopeV4Epoch inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1330610 |
| `sealCommonEnvelopeV4Simple inner` | 0 → 1 | Legítima | `try` sin caída ×1. | 1373237 |
| `sealWithNonceForTesting inner` | 1 → 2 | Legítima | `try` sin caída ×2. | 1794640, 1794910 |
| `webCommonInstall inner` | 3 → 5 | Legítima | `try` sin caída ×5. | 2147621, 2147678, 2148242, 2148299, 2148403 |
| `webCommonMode` | 0 → 1 | Legítima | `try` sin caída ×1. | 1773744 |

## Entradas que bajan y siguen en la referencia

| Símbolo en la guarda | Antes → ahora | Veredicto | Motivo en el WAT | Líneas de las trampas |
| --- | ---: | --- | --- | --- |
| `CommonV2Cycle.receive inner` | 9 → 7 | Legítima | `try` sin caída ×6, `loop` con salida por salto ×1. | 1433047, 1433678, 1433787, 1435289, 1435364, 1437076, 1437126 |
| `FamilyStore.recoveryBlockers closure at package:regalos/features/family/data/family_store.dart inner` | 2 → 1 | Legítima | `try` sin caída ×1. | 2096328 |
| `SyncController._onceV2 inner` | 70 → 11 | Legítima | `try` sin caída ×10, `loop` con salida por salto ×1. | 2078429, 2078528, 2078706, 2078888, 2079041, 2079155, 2079254, 2079407, 2079585, 2079702, 2079752 |
| `SyncV2Engine._once inner` | 20 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. | 1287290, 1287340 |
| `WebSecrets.refresh inner` | 7 → 5 | Legítima | `try` sin caída ×4, `loop` con salida por salto ×1. | 1816920, 1817066, 1817686, 1818156, 1818206 |
| `advanceGiftStatus inner` | 3 → 1 | Legítima | `try` sin caída ×1. | 2580359 |
| `openFamilyEnvelope inner` | 5 → 4 | Legítima | `try` sin caída ×4. | 1420116, 1420257, 1420326, 1420458 |
| `showGiftStatusPicker inner` | 3 → 1 | Legítima | `try` sin caída ×1. | 2577077 |

## Revisión tras los arreglos de la 1.0.11 (`76913e11`)

La compilación de comprobación con Flutter 3.47.7 y Dart 3.13.5 vuelve a usar Wasm con nombres. El binario revisado tiene SHA-256 `7f8b6f19bde0ff500857fcd574cf5be0db82f7cc921ead6e63d9105b4db58525`. Las líneas de esta tabla corresponden a su volcado `build/web_check/main.wat`.

Se revisaron las 124 trampas de las 32 entradas nuevas y las 6 que crecen, incluidas las ya admitidas en esas seis funciones. Todas son legítimas. Se siguió el flujo del cuerpo y de cada manejador Dart y JS hasta sus destinos. Los 117 `try` salen por salto, retorno o excepción. Los cinco `loop` solo repiten o salen por salto o excepción. Las dos trampas restantes siguen a un bloque de reanudación imposible y a una llamada de tipo `Never`.

| Símbolo en la guarda | Antes → ahora | Veredicto | Motivo en el WAT | Líneas de las trampas |
| --- | ---: | --- | --- | --- |
| `main inner_3924` | 0 → 1 | Legítima | `try` sin caída ×1. Renumeración de `main inner_3922`. El arranque completa el futuro o lanza. Ambos manejadores retornan. | 413806 |
| `FamilyStore.saveSlots closure at package:regalos/features/family/data/family_store.dart inner` | 4 → 7 | Legítima | `try` sin caída ×6, `loop` con salida por salto ×1. Las esperas de la clave y la escritura salen por `$block7`. Los saltos a `$block5` entran en la limpieza de la caché. El bucle vuelve a `$label` o sale por `$block7`. | 1067195, 1067341, 1067531, 1067691, 1067831, 1067905, 1067955 |
| `taskWith closure at package:regalos/core/platform/task_runner.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La llamada indirecta a `work(input)` completa el futuro. Los manejadores Dart y JS lo completan con error. Las tres rutas retornan. | 1068181 |
| `publishScope closure at package:regalos/core/sync/protected_doc.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La preparación de documentos puede repetir la iteración. El resultado de la publicación y los errores se entregan al futuro antes de retornar. | 1171368 |
| `SealedSlot._open inner` | 0 → 8 | Legítima | `try` sin caída ×8. La apertura y verificación de la firma suspenden o saltan a los bloques de reanudación. Los manejadores exteriores completan el futuro con error y saltan a `$block19`. | 1175522, 1175597, 1175763, 1176710, 1176746, 1176817, 1177010, 1177134 |
| `FamilyStore._writeScopeFile inner` | 0 → 1 | Legítima | `try` sin caída ×1. La espera de la clave, la escritura atómica y los manejadores exteriores salen por `$block6`. | 1216397 |
| `FamilyStore._encodeMigrationJournalTask closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La codificación puede volver a la etiqueta de su bucle. La entrega de los bytes o de un error al futuro termina en un retorno. | 1278069 |
| `FamilyStore._readMigrationJournalFile inner` | 0 → 1 | Legítima | `try` sin caída ×1. La lectura del fichero y del secreto suspende por `$block4`. La entrega del resultado y los errores usan la misma salida. | 1280117 |
| `FamilyStore._decodeMigrationJournalTask closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La descodificación espera a `FamilyStore._decrypt`. El resultado y los manejadores Dart y JS retornan. | 1280333 |
| `SyncV2Engine._sync inner` | 0 → 4 | Legítima | `try` sin caída ×3, `loop` con salida por salto ×1. Las esperas y el cierre del futuro saltan a `$block17`. El salto a `$block3` continúa el manejo del error fuera de los `try` internos y el bucle puede repetir por `$label`. | 1299986, 1300075, 1300548, 1300598 |
| `SyncV2Engine._sync closure at package:regalos/features/sync/application/sync_v2_engine.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La tarea de sincronización suspende y retorna. Al entregar el resultado o el error, retorna también. | 1300846 |
| `SyncV2Client.putList inner` | 0 → 1 | Legítima | `try` sin caída ×1. La validación de argumentos puede lanzar. Las esperas de la subida y la entrega del resultado o error terminan en retorno. | 1337575 |
| `_seal inner_22101` | 0 → 1 | Legítima | `try` sin caída ×1. Renumeración de `_seal inner_21920` en `common_envelope_v4.dart`. El sellado y la firma suspenden, y los resultados y manejadores salen por `$block7`. | 1352032 |
| `SurpriseMigration.prepare inner` | 6 → 9 | Legítima | `try` sin caída ×9. Las esperas y el resultado saltan a `$block14`. Los manejadores interiores saltan a otros bloques o relanzan. Los dos exteriores completan el futuro con error y salen por `$block14`. | 1384048, 1384252, 1384379, 1384603, 1384707, 1384791, 1384986, 1385080, 1385333 |
| `CommonV2Cycle.openFull closure at package:regalos/features/sync/application/common_v2.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La clausura entrega al futuro el resultado de la apertura. El cuerpo y ambos manejadores retornan. | 1401830 |
| `SyncV2Client._migration inner` | 7 → 9 | Legítima | `try` sin caída ×8, llamada a `SyncV2Client._migrationFail` de tipo `Never` ×1. Las esperas y los manejadores exteriores salen por `$block11`. Para la respuesta de error, la llamada de la línea 1409219 permanece en el WAT. `_migrationFail` lanza o delega en `_fail`, que también lanza. | 1409104, 1409226, 1409353, 1409389, 1409460, 1409559, 1409643, 1409738, 1409899 |
| `SurpriseMigration._readContribution inner` | 16 → 18 | Legítima | `try` sin caída ×18. Las esperas saltan fuera del `try` activo. La ruta de recuperación usa `$block24` y la suspensión, el resultado y los manejadores exteriores salen por `$block31`. | 1423829, 1424106, 1424175, 1424504, 1424677, 1425181, 1425481, 1425589, 1425778, 1425883, 1426102, 1426199, 1426320, 1426606, 1426959, 1427038, 1427612, 1427784 |
| `SurpriseMigration._readContribution closure at package:regalos/features/sync/application/surprise_migration.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La espera de `LegacyContributionEnvelope.open` y la entrega del valor o del error terminan en retorno. | 1430286 |
| `SyncV2Client.putMigrationSource inner` | 0 → 1 | Legítima | `try` sin caída ×1. La validación del aporte puede lanzar. La espera de `_migration` y la entrega de su resultado terminan en retorno, al igual que los manejadores exteriores. | 1435512 |
| `SurpriseMigration._contribute closure at package:regalos/features/sync/application/surprise_migration.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La clausura espera el sellado del aporte y serializa el resultado. La suspensión, el resultado y los errores retornan. | 1435916 |
| `SurpriseMigration._saveObservations inner` | 0 → 1 | Legítima | `try` sin caída ×1. La iteración puede volver a `$label`. Las esperas de escritura y la entrega del resultado o del error saltan a `$block7`. | 1437966 |
| `SurpriseMigration._fromObservation closure at package:regalos/features/sync/application/surprise_migration.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La espera de `SealedSlot.verifySignature`, el resultado y los manejadores salen por `$block5`. | 1441298 |
| `SurpriseMigration._receiptFromObservation closure at package:regalos/features/sync/application/surprise_migration.dart inner` | 0 → 2 | Legítima | `try` sin caída ×2. La lectura verificada del registro suspende o desvía el control al manejador. La entrega del resultado o del error al futuro termina en retorno. | 1458742, 1459009 |
| `_Observations.read inner` | 0 → 1 | Legítima | `try` sin caída ×1. La lectura de originales y los dos manejadores completan el futuro y retornan. | 1459733 |
| `SurpriseMigration._observeLegacySlots inner` | 0 → 2 | Legítima | `loop` con salida por salto ×1, `try` sin caída ×1. Los bucles vuelven a sus etiquetas o salen a `$block9`. La suspensión, el resultado y los manejadores exteriores también saltan a `$block9`. | 1463496, 1463546 |
| `CommonV2Cycle._open closure at package:regalos/features/sync/application/common_v2.dart inner` | 0 → 8 | Legítima | `try` sin caída ×7, `block` con estados de reanudación inalcanzables ×1. Los `try` interiores saltan fuera o lanzan. Los manejadores del `try` exterior completan el futuro con error y saltan a `$block16`. Véase el despacho de reanudación debajo de la tabla. | 1476058, 1476115, 1476212, 1476272, 1476344, 1476470, 1476555, 1476681 |
| `CommonV2Cycle._revokedOrForged closure at package:regalos/features/sync/application/common_v2.dart inner` | 0 → 3 | Legítima | `try` sin caída ×3. Las esperas salen a `$block5`. El manejo local va a `$block2` o lanza. El resultado y los manejadores exteriores salen a `$block5`. | 1477307, 1477361, 1477459 |
| `CommonV2Cycle.receive closure at package:regalos/features/sync/application/common_v2.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La clausura suspende y entrega el resultado o el error. El cuerpo y los manejadores retornan. | 1477682 |
| `SurpriseMigration._installOpenedFull inner` | 14 → 21 | Legítima | `try` sin caída ×20, `loop` con salida por salto ×1. Los `try` interiores salen hacia el siguiente estado o lanzan. El bucle vuelve a sus etiquetas o sale a `$block85`, destino de la suspensión, el cierre y los manejadores Dart y JS. | 1483168, 1483286, 1483387, 1485338, 1485385, 1485684, 1485876, 1485974, 1486057, 1486315, 1486450, 1486597, 1486713, 1486843, 1486976, 1487172, 1487315, 1487403, 1487487, 1487690, 1487740 |
| `SurpriseMigration._coveredFullWrites inner` | 0 → 5 | Legítima | `try` sin caída ×4, `loop` con salida por salto ×1. La espera de `CommonV2Cycle.openFull` y la entrega del resultado o error saltan a `$block10`. El bucle vuelve a `$label` o sale a `$block10`. | 1489143, 1489259, 1489364, 1489435, 1489485 |
| `SurpriseMigration._installOpenedFull closure recordCoverage at package:regalos/features/sync/application/surprise_migration.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La iteración puede volver a `$label`. La espera de las escrituras cubiertas, el cierre y ambos manejadores salen por `$block12`. | 1492384 |
| `SurpriseMigration._recordBlockedFull inner` | 0 → 1 | Legítima | `try` sin caída ×1. Las esperas de la vista, el diario y la actualización de estado salen a `$block5`. Los manejadores externos completan el error y toman la misma salida. | 1493903 |
| `SyncV2Engine._downloadSlot inner` | 2 → 3 | Legítima | `try` sin caída ×3. Las esperas de lectura y descarga salen a `$block16`. Los manejadores internos saltan fuera de sus `try` o lanzan, y ambos manejadores externos salen a `$block16`. | 1498788, 1498863, 1499208 |
| `FamilyStore.clearConfirmedMigrationOverflow closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | `try` sin caída ×1. La lectura del ámbito, el borrado y la entrega del resultado o error salen a `$block7`. | 1511895 |
| `FamilyStore._decodeRetained inner` | 0 → 1 | Legítima | `try` sin caída ×1. La espera de `FamilyStore._decrypt` y la entrega del resultado o error retornan. | 1514174 |
| `_argon2id inner_41514` | 0 → 1 | Legítima | `try` sin caída ×1. Renumeración de `_argon2id inner_41094` en `recovery.dart`. La llamada a `DartArgon2id.deriveKey` sigue en la línea 2290692. Las esperas, el resultado y los manejadores saltan a `$block4`. | 2290855 |
| `_PairingV2HostViewState._askNotice inner` | 0 → 1 | Legítima | `try` sin caída ×1. La vista espera el aviso y llama a `retryAfterNotice`. La suspensión, el resultado y los manejadores Dart y JS salen por `$block4`. | 2491968 |
| `PairingV2HostController.retryAfterNotice inner` | 0 → 1 | Legítima | `try` sin caída ×1. El controlador espera `choose` o `_start`. La suspensión, el resultado y ambos manejadores salen por `$block6`. | 2492172 |

En `CommonV2Cycle._open`, el `br_table` de la línea 1475896 es la única instrucción que apunta a `$block6` y `$block7`. Esos destinos corresponden a los índices 6 y 7. El constructor de `_AsyncSuspendState` inicializa el índice a 0 (287808). La clausura solo guarda 1, 3 y 11 antes de suspender (1475995, 1476139 y 1476402), y `_awaitHelper` reanuda con el estado guardado. Con ello, el camino que sale por `$block6` y limpia la excepción y el salto directo a `$block7` quedan fuera del flujo ejecutable. El verificador de sobres y la apertura del común siguen presentes en las líneas 1475999, 1476153 y 1476406.

Bajan a 1 las entradas `FamilyStore._readScopeFile inner`, `SurpriseMigration._receiptFor inner` y `approveFamilyDevice inner`. Se retiran otras 13 entradas que pasan a cero, incluidos los símbolos que se renumeraron o se movieron a clausuras.

La barrera termina con **0 problemas**.

```text
33643 functions parsed (33643 headers), 13034 from the app; 1289 with unreachable not after a terminator; 0 problem(s)
```

## B1 · Caché Ed25519

La compilación Wasm con Flutter 3.47.7 y Dart 3.13.5 conserva el Ed25519 del navegador. La importación condicional excluye el puente móvil. El SHA-256 de `main.dart.wasm` es `02dec21b728f1e6583fc2edb299c6ccff505c103ae1a4fe8b4fd68b61f44fcfb`.

| Símbolo en la guarda | Antes → ahora | Motivo en el WAT | Líneas |
| --- | ---: | --- | --- |
| `_VerificationCache.verify inner` | 0 → 4 | En el primer `try` la suspensión sale por `$block4` y los manejadores Dart y JS saltan a `$block2`. El segundo `try` y sus manejadores saltan a `$block2`, que aplica el `finally`. El bucle vuelve a `$label` o completa el futuro y sale por `$block4`. Los manejadores del `try` exterior completan el futuro con error y toman esa misma salida. | 1104960, 1105160, 1105257, 1105307 |
| `_seal inner_22101` → `_seal inner_22112` | 1 → 1 | El sellado y la firma suspenden. La entrega del resultado y los dos manejadores salen por `$block7`. | 1352654 |
| `_argon2id inner_41514` → `_argon2id inner_41525` | 1 → 1 | La derivación sigue llamando a `DartArgon2id.deriveKey`. La suspensión, la entrega del resultado y los manejadores salen por `$block4`. | 2291526 |

Se retira la entrada de `FamilyStore.saveScope` porque su recuento bajó a cero.

```text
33646 functions parsed (33646 headers), 13034 from the app; 1289 with unreachable not after a terminator; 0 problem(s)
```

## Ronda 2 · Verificación reintentable y confirmación de los regalos pendientes

El SHA-256 de `main.dart.wasm` es `d28ad96a36e4248f9902629df1981e3fc3ba6f7781d291c6a31538f9bfe57cf5`. Las líneas corresponden a `wasm-opt --all-features --print`.

| Símbolo en la guarda | Antes → ahora | Motivo en el WAT | Líneas |
| --- | ---: | --- | --- |
| `verifyDeviceSignature inner` | 3 → 4 | La copia de los bytes salta a `$block3` y su manejador a `$block1`. La espera y la reanudación salen por `$block10` al completar el futuro y por `$block5` al capturar un error. El manejador exterior completa el futuro y sale por `$block10`. La llamada al verificador sigue en 1104376 y el error reintentable se lanza en 1104657. | 1104314, 1104527, 1104626, 1104730 |
| `_ControllerActions.retryPending inner` | 0 → 1 | La lectura de la vista, el reintento y la sincronización suspenden. La suspensión, el resultado y los dos manejadores salen por `$block6`. | 1774511 |
| `AppSyncV2Local.clearConfirmedMigrationOverflow inner` | 0 → 1 | La llamada al almacén sigue en 1788003 y la invalidación en 1788045. La suspensión, la finalización y ambos manejadores retornan desde el `try`. | 1788114 |
| `_seal inner_22112` → `_seal inner_22113` | 1 → 1 | El sellado y la firma suspenden. La llamada a `DeviceKeys.sign` sigue en 1352752. La suspensión, la finalización y los dos manejadores salen por `$block7`. | 1352873 |
| `_argon2id inner_41525` → `_argon2id inner_41531` | 1 → 1 | La llamada a `DartArgon2id.deriveKey` sigue en 2292460. La suspensión, la finalización y los dos manejadores salen por `$block4`. | 2292623 |

```text
33657 functions parsed (33657 headers), 13045 from the app; 1291 with unreachable not after a terminator; 0 problem(s)
```

## Ronda 3 · Ed25519 y aval web en la rama combinada

La línea base se regeneró con el código de `86408431`, que incorpora `30556152` y `8c63d696`, más los cambios de esta ronda. La compilación de comprobación usa Flutter 3.47.7 y Dart 3.13.5. El SHA-256 de `main.dart.wasm` es `82eb67e7d60ca9ae88cc34aeca6de8cbad22ec0805c82c38052c3aa8b796eec2`. Los recuentos se comparan con los de ambas ramas y las líneas corresponden a `wasm-opt --all-features --print` sobre ese binario.

| Símbolo en la guarda | Ed25519 / main → combinada | Flujo en el WAT | Líneas de las trampas |
| --- | ---: | --- | --- |
| `verifyDeviceSignature inner` | 4 / 3 → 4 | La copia de los bytes y la verificación siguen presentes. La validación, las suspensiones y la entrega del resultado o error salen de los cuatro `try`. | 1162955, 1163099, 1163198, 1163327 |
| `_VerificationCache.verify inner` | 4 / 0 → 4 | La comparación canónica de la clave, `R` y `S` se llama en 1164047, 1164058 y 1164068 antes del verificador. Los tres `try` y el bucle de reanudación salen por salto o lanzan. | 1164288, 1164488, 1164585, 1164635 |
| `_verifySignature inner` | 0 / 0 → 3 | Llama a la caché en 1163508. La suspensión, la reanudación y los manejadores salen por salto o lanzan. Los errores ordinarios completan el futuro con `false`. | 1163619, 1163718, 1163835 |
| `_lessThan`, `_equalPoint` | 0 / 0 → 1 cada uno | El `if` de cada comparación retorna o salta a `$label` para leer el siguiente byte. | 1164933, 1197194 |
| `_ControllerActions.retryPending inner` | 1 / 0 → 1 | La lectura de la vista, el reintento y la sincronización suspenden. La entrega del resultado y los errores salen del `try`. | 1775793 |
| `AppSyncV2Local.clearConfirmedMigrationOverflow inner` | 1 / 0 → 1 | Sigue leyendo el almacén e invalidando el proveedor. La suspensión y la finalización con éxito o error retornan desde el `try`. | 1789447 |
| `FamilyStore.readPendingOverflow closure at package:regalos/features/family/data/family_store.dart inner` | 0 / 0 → 2 | La clausura lee el índice en 1887021 y cada ámbito en 1887240. El bucle vuelve a la etiqueta de iteración o sale por `$block6`. La espera, la finalización y los manejadores del `try` toman esa salida. | 1887322, 1887372 |
| `RegistryView.resolveOwnPhoneView inner` | 0 / 4 → 4 | La búsqueda del móvil que da el aval conserva la llamada a `DeviceRegistry.viewFor`. Los tres `try` saltan fuera o lanzan. El bucle avanza al siguiente móvil o completa el futuro. | 1970219, 1970337, 1970405, 1970455 |
| `WebFamilyStore.load inner` | 1 / 3 → 3 | Lee `PendingQueue.entries` en 2181018 y comprueba la sesión. Los `try` internos salen por salto o lanzan. El `try` externo y sus manejadores completan el futuro y salen del bloque. | 2181063, 2181138, 2181484 |
| `WebSyncEngine._verifiedScreenView inner` | 0 / 3 → 3 | Llama a `DeviceRegistry.viewFor` en 1971280. La suspensión, el resultado y los errores de los tres `try` salen por salto o lanzan. | 1971337, 1971408, 1971506 |
| `WebSyncEngine._refreshRg4Identity inner`, `WebSyncEngine._refreshSecrets inner` | 3 / 1 → 1 cada uno | Comparten la verificación en `_verifiedScreenView`. La suspensión, el resultado y los manejadores del `try` que queda salen por salto. | 1992721, 1965556 |
| `familyDeviceRows inner` | 0 / 2 → 2 | Llama a `RegistryView.resolveOwnPhoneView` en 2548254. El bucle avanza al siguiente móvil o retorna. Los manejadores exteriores también retornan. | 2548553, 2548607 |
| `_seal inner_24575` | 1 / 1 → 1 | Sustituye a `_seal inner_22113` y `_seal inner_24552`. La firma de `common_envelope_v4.dart` sigue llamando a `DeviceKeys.sign` en 1436078. La suspensión, el resultado y los errores salen por `$block7`. | 1436199 |
| `_argon2id inner_41569` | 1 / 1 → 1 | Sustituye a `_argon2id inner_41531` y `_argon2id inner_41526`. La derivación sigue llamando a `DartArgon2id.deriveKey` en 2296769. La suspensión, el resultado y los errores salen por `$block4`. | 2296932 |

Se retira `WebSecrets.resolveOwnPhoneView inner`, que se trasladó a `RegistryView.resolveOwnPhoneView`, y se eliminan los dos nombres numerados antiguos de la rama Ed25519.

```text
33693 functions parsed (33693 headers), 13078 from the app; 1297 with unreachable not after a terminator; 0 problem(s)
```

## 1.0.11+56 (plan B)

Se revisaron las 170 trampas de las 42 entradas nuevas o que crecen, incluidas las ya admitidas en las funciones que crecen. El flujo del cuerpo y los manejadores confirma 159 `try` sin caída, siete bucles con salida por salto y un `if` que salta o lanza. Las otras tres trampas corresponden al `switch` exhaustivo del selector y a dos rutas del listener móvil que la web no monta.

Las líneas corresponden a `build/web_check/main.wat`. El SHA-256 de `main.dart.wasm` es `c2e1421a3c8efa3b99ed86bc9c2d4e57d25d4559e9b21a689654448f1543bf82`.

| Símbolo en la guarda | Antes → ahora | Veredicto | Motivo en el WAT | Líneas de las trampas |
| --- | ---: | --- | --- | --- |
| `FamilyStore._finishSelfPersonChange inner` | 0 → 1 | Legítima | El guardado de los huérfanos y del registro conserva sus llamadas. El cuerpo y ambos manejadores salen por `$block32`. | 1218279 |
| `FamilyStore._mergeSelfPersonDocument closure at package:regalos/features/family/data/family_store.dart inner` | 0 → 1 | Legítima | La lectura, la fusión y el guardado del documento suspenden o completan. El cuerpo y ambos manejadores salen por `$block7`. | 1222500 |
| `FamilyStore._localSelfPersonScope inner` | 0 → 1 | Legítima | La lectura del secreto y la entrega del resultado o error salen por `$block3`. | 1226705 |
| `FamilyController._selfPersonRules inner` | 0 → 1 | Legítima | La lectura del formato, el resultado de `identityRulesForCommonFormat` y ambos manejadores retornan. | 1227095 |
| `FamilyController._common4Registry inner` | 0 → 1 | Legítima | La espera de `DeviceRegistry.viewFor`, el resultado y ambos manejadores salen por `$block4`. | 1255368 |
| `EngineRecoveryReader._readWorkspace inner` | 21 → 23 | Legítima | Los 22 `try` salen por salto. El bucle repite o sale por `$block67`, igual que los manejadores exteriores. Se conservan las llamadas a `SyncV2Engine.sync` y `DeviceRegistry.viewFor`. | 1384404, 1384534, 1384623, 1384712, 1384801, 1384962, 1385037, 1385179, 1385286, 1385379, 1385480, 1385553, 1385794, 1386167, 1386639, 1386697, 1386923, 1387010, 1387105, 1387176, 1387265, 1387470, 1387520 |
| `identityRulesProvider closure at package:regalos/features/sync/application/identity_rules_provider.dart inner` | 0 → 1 | Legítima | La lectura del formato y la entrega de las reglas o del error salen por `$block4`. | 1395659 |
| `SyncV2Engine._applySnapshot inner` | 19 → 21 | Legítima | Los 19 `try` y el bucle saltan fuera. El `if` de la unión del registro salta a `$label4` o llama a `Error._throw` con `V2RecoveryIncompleteException` (1401466–1401473). | 1399667, 1399755, 1400264, 1400417, 1400502, 1400577, 1400693, 1400768, 1401476, 1401724, 1401809, 1409325, 1409447, 1413649, 1414403, 1414532, 1414629, 1414846, 1415048, 1419860, 1419910 |
| `_seal inner_24626` | 0 → 1 | Legítima | La firma sigue llamando a `DeviceKeys.sign` (1444033). La suspensión, el resultado y ambos manejadores salen por `$block7`. | 1444154 |
| `FamilyController.migrationPersonViewWithinLock inner` | 0 → 1 | Legítima | La espera de `_selfPersonRules` y la entrega de la vista o del error retornan. | 1487747 |
| `_FullSyncMigration.openConfirmed inner` | 0 → 1 | Legítima | La delegación en `SurpriseMigration.openConfirmed` y la entrega del resultado o del error retornan. | 1586172 |
| `GenerationStore._localCommon4Identity inner` | 0 → 3 | Legítima | La lectura del registro retorna al suspender. Los manejadores internos van a `$block2` y la reanudación a `$block4`. El `try` exterior y sus manejadores retornan. | 1643246, 1643325, 1643826 |
| `SyncController._retireUnsharedListWithinLock inner` | 18 → 19 | Legítima | Los 19 `try` saltan a la reanudación, al manejo local o a `$block34`. Se conserva `SyncV2Client.deleteList` (1843653). | 1841359, 1841567, 1841648, 1841835, 1842022, 1842209, 1842395, 1842612, 1842753, 1842841, 1843026, 1843128, 1843288, 1843505, 1843735, 1843850, 1844014, 1844137, 1844208 |
| `WebGateController._showRepair inner` | 0 → 1 | Legítima | La lectura del almacén, la publicación del estado y ambos manejadores retornan. | 1935488 |
| `WebSyncEngine._pairingMobile` | 0 → 1 | Legítima | El cuerpo retorna el resultado de `pinnedRoots(...).single`. El manejador salta a `$block2` o `$block3` para devolver `null`, o relanza. | 1975017 |
| `WebSyncEngine._refreshRg4Identity inner` | 1 → 3 | Legítima | Los `try` internos saltan tras validar los móviles firmantes o al manejar un error. La espera de `DeviceRegistry.viewFor`, el resultado y los manejadores exteriores salen por `$block10`. | 2002986, 2003076, 2004482 |
| `WebFamilyStore.readCommonFormatFloor inner` | 0 → 1 | Legítima | La lectura de `webCommonFloor` y la entrega del valor o del error retornan. | 2013687 |
| `FamilyController.setSelfRecipient inner` | 0 → 1 | Legítima | La espera de `withRecoveredSelfPersonChange`, el lanzamiento de `_syncSelfPerson` y ambos manejadores terminan en retorno. | 2028818 |
| `FamilyController._chooseCommon4Person inner` | 0 → 1 | Legítima | La espera de la autoridad y del guardado de la elección, el resultado y ambos manejadores salen por `$block5`. | 2030133 |
| `FamilyController._saveSelfPersonChoice inner` | 0 → 1 | Legítima | La actualización del registro, la preparación y la finalización del cambio conservan sus llamadas. El cuerpo y ambos manejadores salen por `$block7`. | 2030987 |
| `FamilyController._changePersonRecord inner` | 0 → 3 | Legítima | Se conserva `changePerson` (2031935). Los dos `try` internos retornan o saltan a `$block2` en el manejador. El exterior retorna por todas sus rutas. | 2032024, 2032097, 2032235 |
| `FamilyController._requireSelfPersonAuthority inner` | 0 → 1 | Legítima | Las esperas del registro y de la comprobación de autoridad, el resultado y ambos manejadores salen por `$block7`. | 2034040 |
| `FamilyController._canAssignCommon4Person inner` | 0 → 1 | Legítima | La espera de `_ownRecordNeverLeft`, las decisiones tempranas y ambos manejadores retornan. | 2034343 |
| `WebGateController._prepareEngine inner` | 1 → 3 | Legítima | La sincronización sigue llamando a `WebSyncEngine.sync` (2208806). Los `try` internos retornan o saltan a `$block2` o `$block5`. El exterior y sus manejadores retornan. | 2208852, 2208923, 2209128 |
| `_argon2id inner_41768` | 0 → 1 | Legítima | Renumeración de `_argon2id inner_41569`. Se conserva `DartArgon2id.deriveKey` (2318033). La suspensión, el resultado y ambos manejadores salen por `$block4`. | 2318196 |
| `PairingV2GuestController._installCommon4Replacement inner` | 0 → 1 | Legítima | La comprobación de recuperación, la salida de la familia anterior y el cambio de generación conservan sus llamadas. El cuerpo y ambos manejadores salen por `$block6`. | 2364361 |
| `PairingV2GuestController._installCommon4Replacement closure at package:regalos/features/sync/application/pairing_v2_controller.dart inner` | 0 → 3 | Legítima | Los `try` internos saltan a la reanudación, al manejo local o a `$block21`. El guardado del registro y la activación de la generación siguen presentes. El `try` exterior y ambos manejadores salen por `$block21`. | 2364845, 2365097, 2366065 |
| `_SelfPersonRequiredListenerState.build` | 0 → 1 | Legítima | El Wasm descarta `State.widget` antes de la trampa. `RegalosApp(webSession: true)` omite la rama que monta el listener en `app.dart:85–95`. La clausura `builder` del Wasm monta directamente la rama web (2248790–2248813). | 2391621 |
| `closure wrapper at package:regalos/features/sync/presentation/who_are_you_gate.dart trampoline` | 0 → 1 | Legítima | La clausura del temporizador de `who_are_you_gate.dart:79` llega hasta `State.widget` en el cuerpo integrado de `_check`. El único temporizador que usa esta clausura pertenece a `_schedule` del listener móvil, que la web no monta. | 2391738 |
| `PersonPickerController.submit inner` | 0 → 1 | Legítima | La llamada a `_continue` (2392253) conserva su retorno. El resultado y ambos manejadores también retornan. | 2392330 |
| `_PersonPickerState._continue inner` | 13 → 15 | Legítima | Los 13 `try` y el bucle salen por salto. Los cuatro `br_if` (2393197–2393224) cubren `person`, `notOnList`, `nobody` y `none` del `switch` en `person_picker.dart:354`. | 2392713, 2392935, 2393073, 2393225, 2393284, 2393371, 2393513, 2393647, 2393784, 2393918, 2394065, 2394199, 2394390, 2394493, 2394543 |
| `FamilyController.changeSelfPerson inner` | 0 → 1 | Legítima | La espera del cambio protegido, el lanzamiento de `_syncSelfPerson` y ambos manejadores terminan en retorno. | 2400111 |
| `FamilyController._createSelfPerson inner` | 0 → 1 | Legítima | La espera de la creación protegida, el lanzamiento de `_syncSelfPerson`, el resultado y ambos manejadores terminan en retorno. | 2402506 |
| `FamilyController._createSelfPerson closure at package:regalos/features/family/application/family_controller.dart inner` | 0 → 1 | Legítima | La lectura de permisos, la creación de la persona y el guardado de la elección siguen en el cuerpo. El resultado y ambos manejadores salen por `$block10`. | 2403176 |
| `selfPersonSelectionProvider closure at package:regalos/features/family/application/self_recipient_provider.dart inner` | 0 → 1 | Legítima | La llamada a `readSelfPersonSelection` (2404094), su suspensión y la entrega del resultado o error salen por `$block4`. | 2404194 |
| `FamilyController.readSelfPersonSelection inner` | 0 → 1 | Legítima | Las esperas de la familia, las reglas y la vista del registro, el resultado y ambos manejadores salen por `$block10`. | 2404826 |
| `RecoveryApplication._newCode closure at package:regalos/features/sync/application/recovery_providers.dart inner` | 2 → 6 | Legítima | Las dos clausuras agrupan cinco `try` y un bucle. La primera sale por `$block6`. La segunda salta al manejo local `$block16`, repite el bucle o sale por `$block22`. | 2442008, 2443105, 2443257, 2443395, 2443674, 2443724 |
| `RecoveryApplication.removalStopsRemoteSync inner` | 8 → 9 | Legítima | Los nueve `try` saltan a la reanudación, al manejo local `$block9` o a `$block12`. Se conserva la consulta `SyncV2Client.getList` (2461307). | 2460229, 2460367, 2460648, 2460818, 2460947, 2461095, 2461420, 2461593, 2461670 |
| `PairingV2HostController._approve inner` | 5 → 9 | Legítima | Los ocho `try` saltan a la reanudación, al manejo de errores o a `$block12`. El bucle repite o sale por `$block12`. La aprobación bajo `V2FamilyLock.run` se conserva (2478156). | 2477724, 2477811, 2478283, 2478468, 2478657, 2478804, 2479051, 2479150, 2479200 |
| `PairingV2HostController._start inner` | 13 → 19 | Legítima | Los 18 `try` saltan a estados de espera o manejo local, o salen por `$block26`. El bucle repite o sale por `$block26`. Se conserva el arranque bajo `V2FamilyLock.run` (2500274). | 2497276, 2497363, 2497962, 2498307, 2498481, 2498635, 2498847, 2499024, 2499285, 2499571, 2499866, 2500167, 2500414, 2500697, 2500900, 2501104, 2501324, 2501423, 2501473 |
| `revokeDevice inner` | 1 → 2 | Legítima | `Revocation.create` y la actualización del registro siguen presentes. El bucle repite o sale por `$block12`. El `try` exterior y ambos manejadores toman esa salida. | 2542329, 2542379 |
| `commitOnboarding inner` | 1 → 5 | Legítima | Los cinco `try` del alta, de la elección de persona y del aviso salen por salto o lanzan. Los manejadores internos saltan a `$block7` y los exteriores completan el futuro y salen por `$block8`. | 2828103, 2828215, 2828285, 2828369, 2828506 |

La regeneración reduce dos recuentos y retira cinco entradas que pasan a cero, entre ellas los nombres antiguos de `_seal` y `_argon2id`.

```text
33910 functions parsed (33910 headers), 13250 from the app; 1322 with unreachable not after a terminator; 0 problem(s)
```
