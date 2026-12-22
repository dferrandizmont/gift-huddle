// El avisador de versión nueva de la web: la huella y el identificador de
// compilación, cuándo mira y cuándo calla, «Luego», las lecturas colgadas y
// «Actualizar». Todo con un navegador falso y reloj falso.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:regalos/features/web_device/application/web_version_check.dart';

import 'web_version_test_support.dart';

const _half = Duration(minutes: 30);

String _fp(String version, String build, String etag) => webVersionFingerprint(
  versionJson: '{"version":"$version","build_number":"$build"}',
  etag: etag,
)!;

void main() {
  group('webVersionFingerprint', () {
    test('uses the body and the ETag', () {
      expect(
        webVersionFingerprint(
          versionJson: ' {"version":"1.0.7"}\n',
          etag: '"abc"',
          lastModified: 'Thu, 26 Nov 2026 10:00:00 GMT',
          contentLength: '99',
        ),
        '{"version":"1.0.7"}|etag:"abc"',
      );
    });

    test('same build number, different ETag: different fingerprint', () {
      String f(String etag) =>
          webVersionFingerprint(versionJson: '{"version":"3"}', etag: etag)!;
      expect(f('"a"'), isNot(f('"b"')));
    });

    test('a weak ETag is the same content as the strong one', () {
      String f(String etag) =>
          webVersionFingerprint(versionJson: '{"version":"3"}', etag: etag)!;
      expect(f('W/"abc"'), f('"abc"'));
      expect(f('w/"abc"'), f(' "abc" '));
      expect(webEtagKey('W/"abc"'), '"abc"');
      expect(webEtagKey(null), '');
    });

    test('without ETag falls back to Last-Modified and Content-Length', () {
      expect(
        webVersionFingerprint(
          versionJson: '{"version":"1"}',
          lastModified: 'Thu, 26 Nov 2026 10:00:00 GMT',
          contentLength: '99',
        ),
        '{"version":"1"}|lm:Thu, 26 Nov 2026 10:00:00 GMT|len:99',
      );
      String f(String len) => webVersionFingerprint(
        versionJson: '{"version":"1"}',
        etag: '  ',
        contentLength: len,
      )!;
      expect(f('1'), isNot(f('2')));
    });

    test('only a JSON object with a version is a version', () {
      String? f(String body) =>
          webVersionFingerprint(versionJson: body, etag: '"a"');
      expect(f('<!DOCTYPE html><html>'), isNull);
      expect(f('{"error":"unavailable"}'), isNull);
      expect(f('{"version":""}'), isNull);
      expect(f('{"version":3}'), isNull);
      expect(f('{"version":"1.0.7"'), isNull, reason: 'truncated');
      expect(f('[{"version":"1"}]'), isNull);
      expect(f('{"version":"1.0.7"}'), isNotNull);
    });
  });

  group('webBuildIdOf', () {
    test('reads the id', () {
      expect(webBuildIdOf('{"id": "1.0.7+48-abc-20261127"}\n'), isNotNull);
      expect(webBuildIdOf('{"id":"x"}'), 'x');
    });

    test('anything else is not an id', () {
      expect(webBuildIdOf(''), isNull);
      expect(webBuildIdOf('<html>'), isNull);
      expect(webBuildIdOf('{"error":"unavailable"}'), isNull);
      expect(webBuildIdOf('{"id":""}'), isNull);
      expect(webBuildIdOf('{"id":7}'), isNull);
      expect(webBuildIdOf('{"id":"x"'), isNull);
    });
  });

  group('webVersionLabel', () {
    String? label(String json) => webVersionLabel(
      webVersionFingerprint(versionJson: json, etag: '"e|x"') ?? 'none',
    );

    test('version and build number', () {
      expect(
        label('{"app_name":"regalos","version":"1.0.7","build_number":"48"}'),
        '1.0.7 (48)',
      );
    });

    test('without a build number only the version', () {
      expect(label('{"version":"1.0.7","build_number":""}'), '1.0.7');
      expect(label('{"version":"1.0.7"}'), '1.0.7');
    });

    test('without a version, nothing', () {
      expect(label('{"build_number":"48"}'), isNull);
      expect(label('{}'), isNull);
      expect(webVersionLabel('v1'), isNull);
      expect(webVersionLabel('{broken}|etag:"a"'), isNull);
    });
  });

  group('WebVersionCheck without a build id (version.json + ETag)', () {
    late FakeVersionPlatform p;
    late WebVersionCheck check;
    late int notified;

    void run(void Function(FakeAsync async) body) {
      fakeAsync((async) {
        p = FakeVersionPlatform();
        check = WebVersionCheck(platform: p);
        notified = 0;
        check.addListener(() => notified++);
        body(async);
        check.dispose();
      });
    }

    test('takes the baseline at startup and says nothing', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        expect(p.fetches, 1);
        expect(check.visible, isFalse);
        expect(notified, 0);
      });
    });

    test('exposes the loaded version from the baseline, once', () {
      run((async) {
        expect(check.loadedVersion, isNull);
        p.next = _fp('1.0.7', '48', '"a"');
        check.start();
        async.flushMicrotasks();
        expect(check.loadedVersion, '1.0.7 (48)');
        expect(notified, 1);
        expect(p.fetches, 1, reason: 'no second request');
        p.next = _fp('1.0.8', '49', '"b"');
        async.elapse(_half);
        expect(check.visible, isTrue);
        expect(check.loadedVersion, '1.0.7 (48)');
      });
    });

    test('a failed baseline leaves no version', () {
      run((async) {
        p.next = null;
        check.start();
        async.flushMicrotasks();
        expect(check.loadedVersion, isNull);
      });
    });

    test('start is idempotent', () {
      run((async) {
        check.start();
        check.start();
        async.flushMicrotasks();
        expect(p.fetches, 1);
      });
    });

    test('no change after 30 minutes: nothing', () {
      run((async) {
        check.start();
        async.elapse(_half);
        expect(p.fetches, 2);
        expect(check.visible, isFalse);
      });
    });

    test('a different fingerprint at the next check shows the notice', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.next = 'v2';
        async.elapse(_half);
        expect(check.visible, isTrue);
        expect(notified, 1);
      });
    });

    test('checks every 30 minutes while visible, not when hidden', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.isHidden = true;
        async.elapse(_half * 3);
        expect(p.fetches, 1, reason: 'a hidden tab is not polled');
        p.isHidden = false;
        p.next = 'v2';
        p.wakeUp();
        async.flushMicrotasks();
        expect(p.fetches, 2);
        expect(check.visible, isTrue);
      });
    });

    test('never more than once per 60 seconds', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 30));
        p.wakeUp();
        async.elapse(const Duration(seconds: 29));
        p.wakeUp();
        async.flushMicrotasks();
        expect(p.fetches, 1);
        async.elapse(const Duration(seconds: 1));
        p.wakeUp();
        async.flushMicrotasks();
        expect(p.fetches, 2);
        p.wakeUp();
        p.wakeUp();
        async.flushMicrotasks();
        expect(p.fetches, 2);
      });
    });

    test('offline: nothing is fetched and nothing is reported', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.isOnline = false;
        p.next = 'v2';
        async.elapse(_half * 2);
        expect(p.fetches, 1);
        expect(check.visible, isFalse);
        p.isOnline = true;
        p.wakeUp();
        async.flushMicrotasks();
        expect(check.visible, isTrue);
      });
    });

    test('startup offline: the first successful read is the baseline', () {
      fakeAsync((async) {
        final platform = FakeVersionPlatform()..isOnline = false;
        final c = WebVersionCheck(platform: platform)..start();
        async.flushMicrotasks();
        expect(platform.fetches, 0);
        platform
          ..isOnline = true
          ..next = 'v7';
        async.elapse(_half);
        expect(c.visible, isFalse, reason: 'v7 is the first thing seen');
        platform.next = 'v8';
        async.elapse(_half);
        expect(c.visible, isTrue);
        c.dispose();
      });
    });

    test('errors and unreadable answers are ignored', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.error = StateError('network down');
        async.elapse(_half);
        p.error = null;
        p.next = null;
        async.elapse(_half);
        expect(p.fetches, 3);
        expect(check.visible, isFalse);
        p.next = 'v1';
        async.elapse(_half);
        expect(check.visible, isFalse);
      });
    });

    test('a weak ETag for the same content does not warn', () {
      run((async) {
        p.next = _fp('1.0.7', '48', '"abc"');
        check.start();
        async.flushMicrotasks();
        p.next = _fp('1.0.7', '48', 'W/"abc"');
        async.elapse(_half);
        expect(check.visible, isFalse);
      });
    });
  });

  group('WebVersionCheck with a compiled build id (build.json)', () {
    late FakeVersionPlatform p;
    late WebVersionCheck check;
    late int notified;

    void run(void Function(FakeAsync async) body, {String compiled = 'A'}) {
      fakeAsync((async) {
        p = FakeVersionPlatform();
        check = WebVersionCheck(
          platform: p,
          compiledBuildId: compiled,
          compiledLabel: '1.0.7 (48)',
        );
        notified = 0;
        check.addListener(() => notified++);
        body(async);
        check.dispose();
      });
    }

    test('knows its version from the first instant', () {
      run((async) {
        expect(check.loadedVersion, '1.0.7 (48)');
        check.start();
        async.flushMicrotasks();
        expect(check.loadedVersion, '1.0.7 (48)');
        expect(check.visible, isFalse);
        expect(notified, 0);
      });
    });

    test('without a compiled label there is no label', () {
      fakeAsync((async) {
        final c = WebVersionCheck(platform: FakeVersionPlatform())..start();
        expect(c.loadedVersion, isNull);
        c.dispose();
      });
    });

    test('a deploy published before the first read is still reported', () {
      run((async) {
        p.nextId = 'B';
        check.start();
        async.flushMicrotasks();
        expect(check.visible, isTrue, reason: 'no baseline adopts B');
        expect(check.loadedVersion, '1.0.7 (48)');
      });
    });

    test('same id: nothing; different id at the next check: notice', () {
      run((async) {
        check.start();
        async.elapse(_half);
        expect(check.visible, isFalse);
        p.nextId = 'B';
        async.elapse(_half);
        expect(check.visible, isTrue);
        expect(p.fetches, 3);
      });
    });

    test('unreadable answers are ignored', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.nextId = null;
        async.elapse(_half);
        p.error = StateError('x');
        async.elapse(_half);
        expect(check.visible, isFalse);
      });
    });

    test('A, B, "Luego", C, B: no stale notice for the retired C', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.nextId = 'B';
        async.elapse(_half);
        expect(check.visible, isTrue);
        check.dismiss();
        expect(check.visible, isFalse);
        p.nextId = 'C';
        async.elapse(_half);
        expect(check.visible, isTrue, reason: 'a different version');
        p.nextId = 'B';
        async.elapse(_half);
        expect(check.visible, isFalse, reason: 'C was retired; B is dismissed');
        p.nextId = 'A';
        async.elapse(_half);
        expect(check.visible, isFalse);
        p.nextId = 'C';
        async.elapse(_half);
        expect(check.visible, isTrue);
      });
    });

    test('"Luego" hides it until a different version appears', () {
      run((async) {
        check.start();
        async.flushMicrotasks();
        p.nextId = 'B';
        async.elapse(_half);
        check.dismiss();
        async.elapse(_half * 4);
        expect(check.visible, isFalse);
        p.nextId = 'C';
        async.elapse(_half);
        expect(check.visible, isTrue);
      });
    });
  });

  group('WebVersionCheck hung requests', () {
    test(
      'a pending request is not duplicated; the limit aborts and frees it',
      () {
        fakeAsync((async) {
          final p = FakeVersionPlatform()..hold = Completer<String?>();
          final c = WebVersionCheck(platform: p, compiledBuildId: 'A')..start();
          async.flushMicrotasks();
          expect(p.fetches, 1);
          // Other events while it hangs: no second request.
          async.elapse(const Duration(seconds: 10));
          p.wakeUp();
          p.wakeUp();
          async.flushMicrotasks();
          expect(p.fetches, 1);
          expect(p.cancels, 0);
          // At 15 s it is aborted.
          async.elapse(const Duration(seconds: 6));
          expect(p.cancels, 1);
          // Later, the next event retries and sees the new version.
          p.hold = null;
          p.nextId = 'B';
          async.elapse(const Duration(seconds: 50));
          p.wakeUp();
          async.flushMicrotasks();
          expect(p.fetches, 2);
          expect(c.visible, isTrue);
          c.dispose();
        });
      },
    );

    test('a late answer after dispose does not notify', () {
      fakeAsync((async) {
        final p = FakeVersionPlatform()..hold = Completer<String?>();
        final c = WebVersionCheck(platform: p, compiledBuildId: 'A');
        var notified = 0;
        c.addListener(() => notified++);
        c.start();
        async.flushMicrotasks();
        c.dispose();
        expect(p.disposed, 1);
        p.hold!.complete('B');
        async.flushMicrotasks();
        expect(notified, 0);
      });
    });

    test('a late answer after the limit is ignored', () {
      fakeAsync((async) {
        final p = FakeVersionPlatform();
        final hold = p.hold = Completer<String?>();
        final c = WebVersionCheck(platform: p, compiledBuildId: 'A')..start();
        async.elapse(const Duration(seconds: 16));
        p.hold = null;
        hold.complete('B');
        async.flushMicrotasks();
        expect(c.visible, isFalse);
        c.dispose();
      });
    });
  });

  group('WebVersionCheck update', () {
    late FakeVersionPlatform p;
    late WebVersionCheck check;
    late int notified;

    void run(
      void Function(FakeAsync async) body, {
      Future<void> Function()? prepare,
      bool Function()? blocked,
    }) {
      fakeAsync((async) {
        p = FakeVersionPlatform();
        check = WebVersionCheck(
          platform: p,
          compiledBuildId: 'A',
          prepareReload: prepare,
          reloadBlocked: blocked,
        );
        notified = 0;
        check.addListener(() => notified++);
        body(async);
        check.dispose();
      });
    }

    void publishB(FakeAsync async) {
      check.start();
      async.flushMicrotasks();
      p.nextId = 'B';
      async.elapse(_half);
      expect(check.visible, isTrue);
    }

    test('prepare, then the new version, then the final check and reload', () {
      run(
        (async) {
          publishB(async);
          unawaited(check.update());
          unawaited(check.update());
          expect(check.reloading, isTrue);
          async.flushMicrotasks();
          expect(p.reloads, 1);
          expect(p.order, [
            'prepare',
            'prepare-update',
            'prepare-update-done',
            'blocked?',
            'reload',
          ]);
          expect(p.preparedId, 'B', reason: 'asks for the published build');
          expect(p.bypassed, isFalse);
          expect(check.reloading, isTrue, reason: 'the page is going away');
          expect(check.blocked, isFalse);
          check.dismiss();
          expect(check.visible, isTrue);
          async.elapse(const Duration(seconds: 5));
          expect(check.reloading, isTrue, reason: 'no double click meanwhile');
          expect(p.fetches, 2, reason: 'no reads while reloading');
        },
        prepare: () async => p.order.add('prepare'),
        blocked: () {
          p.order.add('blocked?');
          return false;
        },
      );
    });

    test('the final check comes right after preparing, with no gap', () {
      run((async) {
        editing = false;
        publishB(async);
        p.prepareTime = const Duration(seconds: 2);
        unawaited(check.update());
        async.elapse(const Duration(seconds: 1));
        // Something opens while the new version is still downloading...
        editing = true;
        async.elapse(const Duration(seconds: 1, milliseconds: 100));
        // ...and the check, made after it, sees it.
        expect(p.reloads, 0);
        expect(check.blocked, isTrue);
        expect(check.reloading, isFalse);
      }, blocked: () => editing);
      editing = false;
    });

    test('blocked: no reload, notice stays, buttons come back, message on', () {
      run((async) {
        editing = true;
        publishB(async);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 0);
        expect(check.reloading, isFalse);
        expect(check.blocked, isTrue);
        expect(check.visible, isTrue);
        // Closing the editor and pressing again reloads.
        editing = false;
        unawaited(check.update());
        expect(check.blocked, isFalse, reason: 'cleared on the next press');
        async.flushMicrotasks();
        expect(p.reloads, 1);
      }, blocked: () => editing);
    });

    test('"Luego" clears the message', () {
      run((async) {
        editing = true;
        publishB(async);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(check.blocked, isTrue);
        check.dismiss();
        expect(check.blocked, isFalse);
      }, blocked: () => editing);
      editing = false;
    });

    test('a cancelled navigation: the button comes back after 10 s', () {
      run((async) {
        publishB(async);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 1);
        async.elapse(const Duration(seconds: 9));
        expect(check.reloading, isTrue);
        async.elapse(const Duration(seconds: 2));
        expect(check.reloading, isFalse, reason: 'the page is still here');
        expect(check.visible, isTrue);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 2, reason: 'it can be tried again');
      });
    });

    test('dispose cancels the retry timer', () {
      fakeAsync((async) {
        final platform = FakeVersionPlatform();
        final c = WebVersionCheck(platform: platform, compiledBuildId: 'A');
        var notified = 0;
        c.start();
        async.flushMicrotasks();
        platform.nextId = 'B';
        async.elapse(_half);
        c.addListener(() => notified++);
        unawaited(c.update());
        async.flushMicrotasks();
        final before = notified;
        c.dispose();
        async.elapse(const Duration(seconds: 30));
        expect(notified, before);
      });
    });

    test('a prepare that fails or times out does not reload, button back', () {
      run((async) {
        publishB(async);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 0);
        expect(check.reloading, isFalse);
        expect(check.blocked, isFalse, reason: 'not an editing problem');
      }, prepare: () async => throw StateError('disk'));
    });

    test('if the reload throws, the button comes back', () {
      run((async) {
        publishB(async);
        p.reloadError = StateError('blocked');
        unawaited(check.update());
        async.flushMicrotasks();
        expect(check.reloading, isFalse);
      });
    });

    test('with nothing to protect (lock screen) it reloads directly', () {
      run((async) {
        publishB(async);
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.order, [
          'prepare-update',
          'prepare-update-done',
          'reload',
        ]);
      });
    });

    test('new version not ready: reloads past the service worker', () {
      run((async) {
        publishB(async);
        p.ready = false;
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 1);
        expect(p.bypassed, isTrue);
        expect(p.order.last, 'reload-bypass');
      });
    });

    test('blocked while not ready: nothing is dropped, nothing reloads', () {
      run((async) {
        editing = true;
        publishB(async);
        p.ready = false;
        unawaited(check.update());
        async.flushMicrotasks();
        expect(p.reloads, 0);
        expect(p.order, ['prepare-update', 'prepare-update-done']);
        expect(check.blocked, isTrue);
      }, blocked: () => editing);
      editing = false;
    });

    test('disposed in the middle: nothing is reloaded, nothing notifies', () {
      fakeAsync((async) {
        final platform = FakeVersionPlatform()
          ..prepareTime = const Duration(seconds: 1);
        final c = WebVersionCheck(platform: platform, compiledBuildId: 'A');
        c.start();
        async.flushMicrotasks();
        platform.nextId = 'B';
        async.elapse(_half);
        unawaited(c.update());
        async.elapse(const Duration(milliseconds: 500));
        c.dispose();
        async.elapse(const Duration(seconds: 2));
        expect(platform.reloads, 0);
      });
    });

    test('dispose releases the browser listeners and stops the timer', () {
      fakeAsync((async) {
        final platform = FakeVersionPlatform();
        final c = WebVersionCheck(platform: platform)..start();
        async.flushMicrotasks();
        c.dispose();
        expect(platform.disposed, 1);
        async.elapse(_half * 2);
        expect(platform.fetches, 1);
      });
    });
  });
}

/// Lo que contesta la comprobación final de las pruebas de «Actualizar».
bool editing = false;
