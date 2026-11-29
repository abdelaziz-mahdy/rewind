import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/events/warframe/sol_nodes.dart';
import 'package:rewind/src/events/warframe/warframe_history_store.dart';
import 'package:rewind/src/events/warframe/warframe_reparse.dart';

import 'ee_log_fixture.dart';

void main() {
  late Directory dir;
  late WarframeHistoryStore store;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('wf_store_');
    store = WarframeHistoryStore(dir);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  test('writeSession writes valid JSON atomically (no temp left)', () async {
    final s = parseEeLogText(fullFixtureLog()).single;
    await store.writeSession(s);
    await store.writeSession(s); // overwrite is fine
    final f = store.historyFile('2026-11-29_14-25-55');
    expect(jsonDecode(f.readAsStringSync())['sessionId'], s.id);
    expect(store.historyDir.listSync().map((e) => p.basename(e.path)),
        ['2026-11-29_14-25-55.json']);
  });

  test('raw: write, append, finalize to gzip', () async {
    await store.writeRaw('a', bytes('one\n'), truncate: true);
    await store.writeRaw('a', bytes('two\n'), truncate: false);
    expect(store.rawLiveFile('a').readAsStringSync(), 'one\ntwo\n');
    await store.writeRaw('a', bytes('restart\n'), truncate: true);
    expect(store.rawLiveFile('a').readAsStringSync(), 'restart\n');

    await store.finalizeRaw('a');
    expect(store.rawLiveFile('a').existsSync(), isFalse);
    expect(await store.hasFinalRaw('a'), isTrue);
    expect(utf8.decode(gzip.decode(store.rawFinalFile('a').readAsBytesSync())),
        'restart\n');
    await store.finalizeRaw('a'); // nothing left: no-op
  });

  test('finalizeStaleRaw keeps only the live session uncompressed', () async {
    await store.writeRaw('2026-01-01_00-00-00', bytes('x\n'), truncate: true);
    await store.writeRaw('2026-01-02_00-00-00', bytes('y\n'), truncate: true);
    await store.finalizeStaleRaw(keepLive: '2026-01-02_00-00-00');
    expect(await store.hasFinalRaw('2026-01-01_00-00-00'), isTrue);
    expect(store.rawLiveFile('2026-01-02_00-00-00').existsSync(), isTrue);
  });

  test('pruneRaw deletes oldest first, by count and by bytes', () async {
    for (final stem in ['2026-01-01', '2026-01-02', '2026-01-03']) {
      await store.writeRaw(stem, bytes('$stem\n' * 50), truncate: true);
      await store.finalizeRaw(stem);
    }
    expect(await store.pruneRaw(keepSessions: 2, maxBytes: 1 << 30), 1);
    expect(await store.hasFinalRaw('2026-01-01'), isFalse);
    expect(await store.pruneRaw(keepSessions: 10, maxBytes: 1), 2);
    expect(await store.rawBackups(), isEmpty);
  });

  test('history can be rebuilt from raw backups', () async {
    await store.writeRaw('2026-11-29_14-25-55', bytes(fullFixtureLog()),
        truncate: true);
    await store.finalizeRaw('2026-11-29_14-25-55');
    final n = await rebuildWarframeHistory(store,
        ownAccountId: fixtureOwnId,
        nodeInfo: (id) => parseSolNodes(
                '{"SolNode23":{"value":"Cytherean (Venus)","type":"Interception"}}')![
            id]);
    expect(n, 1);
    final j =
        jsonDecode(store.historyFile('2026-11-29_14-25-55').readAsStringSync());
    expect((j['missions'] as List)[2]['nodeName'], 'Cytherean (Venus)');
    expect((j['relicRewards'] as List).first['mine'], isTrue);
  });

  group('SolNodes', () {
    const body =
        '{"SolNode130":{"value":"Lares (Mercury)","enemy":"Grineer","type":"Defense"}}';

    test('fetches once, caches, and resolves', () async {
      var fetches = 0;
      final nodes = SolNodes(
          cacheDir: dir,
          fetchText: (_) async {
            fetches++;
            return body;
          });
      await nodes.ensureLoaded();
      expect(nodes.lookup('SolNode130')!.name, 'Lares (Mercury)');
      expect(nodes.lookup('SolNode130')!.faction, 'Grineer');
      expect(nodes.lookup('EarthToVenusJunction'), isNull);

      final again = SolNodes(
          cacheDir: dir,
          fetchText: (_) async {
            fetches++;
            return null;
          });
      await again.ensureLoaded();
      expect(fetches, 1, reason: 'fresh cache: no second fetch');
      expect(again.lookup('SolNode130')!.missionType, 'Defense');
    });

    test('offline with no cache: nothing resolves, nothing throws', () async {
      final nodes = SolNodes(cacheDir: dir, fetchText: (_) async => null);
      await nodes.ensureLoaded();
      expect(nodes.lookup('SolNode130'), isNull);
    });

    test('stale cache is refreshed but kept when the refresh fails', () async {
      File(p.join(dir.path, 'solNodes.json')).writeAsStringSync(body);
      var fetched = false;
      final nodes = SolNodes(
          cacheDir: dir,
          now: () => DateTime.now().add(const Duration(days: 30)),
          fetchText: (_) async {
            fetched = true;
            return 'not json';
          });
      await nodes.ensureLoaded();
      expect(fetched, isTrue);
      expect(nodes.lookup('SolNode130')!.name, 'Lares (Mercury)');
    });
  });
}
