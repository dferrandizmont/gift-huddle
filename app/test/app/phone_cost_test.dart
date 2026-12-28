// ADR 0012, phase C: with a single family, the index and the containers must
// not make the start slower. It counts what is read until the list is ready.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/app/phone_state.dart';

import '../helpers/inherited_phone.dart';
import '../helpers/phone_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the start of a phone with one family reads the index and '
      'nothing else more', () async {
    final phone = PhoneHarness(
      stores: await inheritedPhone(InheritedLayout.managedRoot, v1016: true),
    );
    addTearDown(phone.kill);
    await phone.start();
    await phone.setPin();
    await phone.kill();

    final reads = <String>[];
    final writes = <String>[];
    void count(String operation, String name) {
      if (operation == 'read' || operation == 'list') {
        reads.add('$operation $name');
      } else {
        writes.add('$operation $name');
      }
    }

    phone.secrets.fault = (op, name) => count(op, 'secret $name');
    phone.files.fault = (op, name) => count(op, 'file $name');
    await phone.boot();
    final watch = Stopwatch()..start();
    var ready = -1;
    final sub = phone.installation.listen(phoneStateProvider, (_, now) {
      if (now.stage == PhoneStage.open && ready < 0) ready = reads.length;
    });
    await phone.phone.start();
    while (ready < 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final elapsed = watch.elapsedMicroseconds;
    await phone.settled();
    sub.close();
    debugPrint(
      'start to list: $ready reads, $elapsed us; '
      'after it: ${reads.length - ready} reads',
    );
    final before = reads.take(ready).toList();
    debugPrint(before.join('\n'));

    Iterable<String> of(String text) => before.where((r) => r.contains(text));
    expect(of('family.index'), hasLength(3), reason: 'file, mark and key');
    // The one of the recovery workspaces, that was already there.
    expect(before.where((r) => r.startsWith('list')), hasLength(2));
    expect(of('family.manifest'), isEmpty);
    expect(of('family.operations'), isEmpty);
    expect(
      before.where((r) => r == 'read file family.doc'),
      hasLength(1),
      reason: 'the document is opened once',
    );
    expect(writes, isEmpty, reason: 'a normal start writes nothing');
  });
}
