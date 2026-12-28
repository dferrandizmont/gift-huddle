# 0018. Entregas e historial por año sin campos nuevos

27 de diciembre de 2026. Tras el Tió y Navidad hacía falta marcar todo como entregado de una vez y que lo entregado no siguiera ocupando las listas.

## Qué ve la persona
- Desde el día de la celebración, «Entregas pendientes» en Ocasiones y «Revisar entregas»: lo comprado, llegado y envuelto ya marcado, lo dé quien lo dé; ideas y decididos aparte y sin marcar, con su propia casilla. Un botón y un «Deshacer».
- Lo entregado se pliega en «Entregados (n)». La celebración sigue delante 30 días; después sus regalos quedan en el historial de cada persona, por año.
- Lo comprado o decidido que no se entregó sigue a la vista. Las ideas de otro año salen en «Ideas del año pasado» y pueden pasar todas a la siguiente con un toque.
- Presupuesto y Reparto cuentan por celebración. Marcar las entregas de una celebración no cambia sus cifras.
- No hay nada que «cerrar».

## Cómo se sabe el año
Con las marcas de tiempo que ya lleva cada campo (HLC), sin guardar nada más (`occasion_edition.dart`):
- sin entregar: la primera celebración desde que se anotó para esa ocasión (marca de `occasionId`; en un plan, la de la reserva);
- entregado: la celebración en que se entregó (marca de `status`), con margen para lo que se da antes o llega tarde.

`Gift.year` es el año en que se anotó: un regalo de Reyes apuntado en diciembre lo lleva mal, y las versiones publicadas no lo corrigen.

Pasar una idea al año siguiente es volver a escribir su `occasionId` con el mismo valor: solo cambia la marca.

## Por qué no un campo `edition`
Las versiones 1.0.17 a 1.0.19 descartan en el buzón web los planes con campos desconocidos y los pierden al convertir una reserva en sorpresa. Las marcas de tiempo las conservan todas, también en esa conversión. Además sirve para lo ya entregado antes de actualizar y desde móviles sin actualizar, sin preguntar nada.

## Presupuesto
`budgetCents` sigue siendo el límite que ven las versiones anteriores. Un límite por año va en `budgetCents_<año>` de la ocasión (las versiones anteriores conservan los campos que no conocen). Para el año en curso vale el más reciente de los dos; para uno pasado, el suyo o, si no tiene, `budgetCents`. Al cambiar el límite se fija antes el del año anterior que aún lo heredaba.

## Límites aceptados
- Un reloj muy desajustado puede situar un regalo en otro año.
- Mover un regalo a otra persona lo anota de nuevo; si ya estaba entregado, manda la fecha más cercana.
- El gasto de casa de años pasados se calcula con quién paga ahora.
- Lo que se apunta para una fiesta recién pasada ya es de la siguiente. Se ve enseguida en la lista de la persona, en Reparto y en el gasto de casa. Lo único que espera es el límite de esa ocasión: hasta que la siguiente pasa a ser la actual (30 días como mucho), ese gasto sale aparte y no cuenta contra el límite del año que acaba. Lo mismo vale al revés para lo comprado que no llegó a entregarse: sale aparte y no gasta el límite del año nuevo.
- Dar ya un regalo apuntado para la siguiente lo pasa a la que acaba de celebrarse, y cuenta en ella.
