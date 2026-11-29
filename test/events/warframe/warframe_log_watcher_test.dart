import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/events/game_event.dart';
import 'package:rewind/src/events/warframe/sol_nodes.dart';
import 'package:rewind/src/events/warframe/warframe_history_store.dart';
import 'package:rewind/src/events/warframe_log_watcher.dart';
import 'package:rewind/src/settings/app_settings.dart';

import '../../fakes/fake_process_lister.dart';
import 'ee_log_fixture.dart';

void main() {
  late Directory dir;
  late File log;
  late AppSettings settings;
  late FakeProcessLister lister;
  late WarframeHistoryStore store;
  late List<GameEvent> events;
  late WarframeLogWatcher watcher;

  WarframeLogWatcher build({bool withLog = true}) {
    final w = WarframeLogWatcher(
      settings: settings,
      store: store,
      solNodes: SolNodes(
          cacheDir: store.root,
          fetchText: (_) async =>
              '{"SolNode23":{"value":"Cytherean (Venus)","enemy":"Corpus"}}'),
      lister: lister,
      locateLog: () => withLog ? log.path : null,
      pollInterval: const Duration(hours: 1), // tests drive pollNow()
    );
    w.events().listen(events.add);
    return w;
  }

  void append(String text) =>
      log.writeAsStringSync(text, mode: FileMode.append);

  Map<String, dynamic> history(String stem) =>
      jsonDecode(store.historyFile(stem).readAsStringSync())
          as Map<String, dynamic>;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('wf_watch_');
    log = File(p.join(dir.path, 'EE.log'));
    settings = AppSettings();
    lister = FakeProcessLister();
    store = WarframeHistoryStore(Directory(p.join(dir.path, '.warframe')));
    events = [];
    watcher = build();
  });
  tearDown(() async {
    await watcher.stop();
    dir.deleteSync(recursive: true);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('identity: catalog id, Warframe.x64 needle, detects the Wine comm',
      () async {
    expect(watcher.gameId, 'app:warframe');
    expect(watcher.processMatch, 'Warframe.x64');
    lister.names = ['Launcher.exe'];
    expect(await watcher.isGameRunning(), isFalse);
    lister.names = ['Warframe.x64.exe']; // basename of C:\...\Warframe.x64.exe
    expect(await watcher.isGameRunning(), isTrue);
  });

  test('backlog on first sight: history written, nothing emitted', () async {
    log.writeAsStringSync(eeLogHeader() + junctionBlock + fissureBlock);
    await watcher.pollNow();
    await settle();
    expect(events, isEmpty, reason: 'the 44 MB lesson');
    final h = history('2026-11-29_14-25-55');
    expect((h['missions'] as List), hasLength(2));
  });

  test('live mission success emits missionComplete; Mastery test does not',
      () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.pollNow();
    append(masteryTestBlock);
    await watcher.pollNow();
    expect(events, isEmpty, reason: 'Mastery Rank test is not a mission');

    append(junctionBlock);
    await watcher.pollNow();
    expect(events.map((e) => e.kind), [GameEventKind.missionComplete]);
    expect(events.single.gameId, 'app:warframe');
    expect(events.single.meta['label'], 'VENUS JUNCTION (Earth)');
  });

  test('client join from a hub clips, labelled by the game title', () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.pollNow();
    append(cetusHubBlock.replaceAll(
            RegExp(r'^.*PlayerShip.*\n', multiLine: true), '') +
        clientFromHubBlock);
    await watcher.pollNow();
    expect(events.map((e) => e.kind), [GameEventKind.missionComplete]);
    expect(events.single.meta['nodeId'], 'SolNode17');
    expect(events.single.meta['label'], 'Proteus (Neptune) - Nightmare');
  });

  test('a hub visit never clips', () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.pollNow();
    append(fortunaHubBlock + cetusHubBlock);
    await watcher.pollNow();
    expect(events, isEmpty);
  });

  test('hosted squad mission clips once, labelled by its node', () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.pollNow();
    append(hostedSquadBlock);
    await watcher.pollNow();
    expect(events.map((e) => e.kind), [GameEventKind.missionComplete]);
    expect(events.single.meta['nodeId'], 'SolNode26');
  });

  test('client join: label falls back to the WFCD node name', () async {
    final w = WarframeLogWatcher(
      settings: settings,
      store: store,
      solNodes: SolNodes(
          cacheDir: store.root,
          fetchText: (_) async =>
              '{"SolNode75":{"value":"Cervantes (Earth)","type":"Sabotage"},'
              '"ClanNode2":{"value":"Coba (Earth)","type":"Dark Sector Defense"}}'),
      lister: lister,
      locateLog: () => log.path,
      pollInterval: const Duration(hours: 1),
    );
    final got = <GameEvent>[];
    w.events().listen(got.add);
    log.writeAsStringSync(eeLogHeader());
    await w.pollNow();
    for (var i = 0; i < 5; i++) {
      await settle(); // let the node names load
    }
    append(clientJoinBlock);
    await w.pollNow();
    expect(got.single.meta['label'], 'Cervantes (Earth)');
    await w.stop();
    final h = history('2026-11-29_14-25-55');
    final m = (h['missions'] as List).single as Map;
    expect(
        (m['nodeName'], m['missionType']), ('Cervantes (Earth)', 'Sabotage'));
  });

  test('relic reward: silent without an account id, emits with yours',
      () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.pollNow();
    append(fissureBlock);
    await watcher.pollNow();
    expect(events.map((e) => e.kind), [GameEventKind.missionComplete]);

    settings.warframeAccountId = fixtureOwnId;
    events.clear();
    append(fissureBlock.replaceAll('400.000', '400.001'));
    await watcher.pollNow();
    expect(events.map((e) => e.kind),
        [GameEventKind.missionComplete, GameEventKind.relicReward]);
    expect(events.last.meta['label'], 'TestPrimeChassisBlueprint');
  });

  test('recreated log: old session finalized (raw gzipped), new one live',
      () async {
    log.writeAsStringSync(eeLogHeader() + junctionBlock);
    await watcher.pollNow();
    expect(store.rawLiveFile('2026-11-29_14-25-55').existsSync(), isTrue);

    log.deleteSync();
    log.writeAsStringSync(eeLogHeader(
            local: 'Mon Nov 30 10:00:00 2026',
            utc: 'Mon Nov 30 14:00:00 2026') +
        junctionBlock);
    await watcher.pollNow();
    await settle();

    expect(await store.hasFinalRaw('2026-11-29_14-25-55'), isTrue);
    expect(store.rawLiveFile('2026-11-30_10-00-00').readAsStringSync(),
        log.readAsStringSync(),
        reason: 'raw copy is byte-for-byte');
    expect(events.map((e) => e.kind), [GameEventKind.missionComplete],
        reason: 'a file created while watching is live from byte 0');
    expect(history('2026-11-30_10-00-00')['missions'], hasLength(1));
  });

  test('stop() drains the tail and finishes the session', () async {
    log.writeAsStringSync(eeLogHeader());
    await watcher.start();
    append(junctionBlock + shutdownBlock);
    await watcher.stop();
    final h = history('2026-11-29_14-25-55');
    expect(h['endedAt'], isNotNull);
    expect(await store.hasFinalRaw('2026-11-29_14-25-55'), isTrue);
  });

  test('catchUp records a finished session left on disk, emits nothing',
      () async {
    log.writeAsStringSync(fullFixtureLog());
    lister.names = const [];
    await watcher.catchUp();
    expect(events, isEmpty);
    expect(history('2026-11-29_14-25-55')['missions'], hasLength(4));
    expect(await store.hasFinalRaw('2026-11-29_14-25-55'), isTrue);

    // A Rewind restart re-reads the same file: no duplicate backup.
    final again = build();
    await again.catchUp();
    expect(store.rawLiveFile('2026-11-29_14-25-55').existsSync(), isFalse);
    expect(store.rawBackups(), completion(hasLength(1)));
  });

  test('node names resolve once loaded (WFCD cache)', () async {
    log.writeAsStringSync(eeLogHeader() + fissureBlock);
    await watcher.pollNow();
    // The name load runs in the background, then rewrites history.
    await store.root.exists();
    for (var i = 0; i < 20; i++) {
      await settle();
      await watcher.pollNow();
    }
    final m = (history('2026-11-29_14-25-55')['missions'] as List).single;
    expect(m['nodeName'], 'Cytherean (Venus)');
    expect(m['faction'], 'Corpus');
  });

  test('raw backups off: history still written, no raw copy', () async {
    settings.keepWarframeRawLogs = false;
    log.writeAsStringSync(eeLogHeader() + junctionBlock);
    await watcher.pollNow();
    expect(store.historyFile('2026-11-29_14-25-55').existsSync(), isTrue);
    expect(store.rawDir.existsSync(), isFalse);
  });

  test('no EE.log anywhere: polls are harmless no-ops', () async {
    final w = build(withLog: false);
    await w.pollNow();
    await w.catchUp();
    expect(events, isEmpty);
  });
}
