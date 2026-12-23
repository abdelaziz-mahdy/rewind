import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/update/update_checker.dart';

String release(String tag, {bool prerelease = false, bool draft = false}) =>
    '{"tag_name":"$tag","prerelease":$prerelease,"draft":$draft,'
    '"html_url":"https://evil.example/"}';

void main() {
  test('versions compare numerically, part by part', () {
    expect(isNewerVersion('0.2.8', than: '0.2.7'), isTrue);
    expect(isNewerVersion('0.10.0', than: '0.9.9'), isTrue);
    expect(isNewerVersion('1.0.0', than: '0.99.99'), isTrue);
    expect(isNewerVersion('0.2.7', than: '0.2.7'), isFalse);
    expect(isNewerVersion('0.2.6', than: '0.2.7'), isFalse);
    expect(isNewerVersion('nonsense', than: '0.2.7'), isFalse);
  });

  test('only a real, final release counts', () {
    expect(parseLatestVersion(release('v0.2.8')), '0.2.8');
    expect(parseLatestVersion(release('v0.3.0', prerelease: true)), isNull);
    expect(parseLatestVersion(release('v0.3.0', draft: true)), isNull);
    expect(parseLatestVersion(release('v0.3.0-beta.1')), isNull);
    expect(parseLatestVersion('{"message":"rate limited"}'), isNull);
    expect(parseLatestVersion('<html>'), isNull);
    expect(parseLatestVersion('[]'), isNull);
    expect(parseLatestVersion(null), isNull);
  });

  test('offers a newer version, and nothing when up to date', () async {
    var tag = 'v0.2.8';
    final c = UpdateChecker(
        enabled: () => true,
        currentVersion: '0.2.7',
        fetchText: (_) async => release(tag));
    await c.check();
    expect(c.available.value, '0.2.8');
    tag = 'v0.2.7';
    await c.check();
    expect(c.available.value, isNull);
  });

  test('a failed check keeps what was already known', () async {
    String? body = release('v0.2.8');
    final c = UpdateChecker(
        enabled: () => true,
        currentVersion: '0.2.7',
        fetchText: (_) async => body);
    await c.check();
    body = null;
    await c.check();
    expect(c.available.value, '0.2.8');
  });

  test('off means no request at all, and withdraws the notice', () async {
    var on = true;
    var requests = 0;
    final c = UpdateChecker(
        enabled: () => on,
        currentVersion: '0.2.7',
        fetchText: (_) async {
          requests++;
          return release('v0.2.8');
        });
    await c.check();
    expect((requests, c.available.value), (1, '0.2.8'));

    on = false;
    c.settingsChanged();
    await pumpEventQueue();
    expect((requests, c.available.value), (1, null));

    on = true;
    c.settingsChanged();
    await pumpEventQueue();
    c.settingsChanged(); // an unrelated setting changed: no extra request
    await pumpEventQueue();
    expect((requests, c.available.value), (2, '0.2.8'));
  });

  test('turned off while a request is in flight: stays quiet', () async {
    var on = true;
    final reply = Completer<String?>();
    final c = UpdateChecker(
        enabled: () => on,
        currentVersion: '0.2.7',
        fetchText: (_) => reply.future);
    final checking = c.check();
    on = false;
    reply.complete(release('v0.2.8'));
    await checking;
    expect(c.available.value, isNull);
  });
}
