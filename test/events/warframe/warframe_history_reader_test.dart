import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/events/warframe/warframe_history_reader.dart';
import 'package:rewind/src/events/warframe/warframe_history_store.dart';
import 'package:rewind/src/events/warframe/warframe_reparse.dart';

import 'ee_log_fixture.dart';

WarframeSessionRecord _squads(List<(int?, List<String>)> missions) =>
    WarframeSessionRecord(startedAt: DateTime(2026), rewards: [
      for (final (index, ids) in missions)
        for (final id in ids)
          WarframeRewardRecord(item: 'x', accountId: id, missionIndex: index),
    ]);

void main() {
  group('readWarframeHistory', () {
    late Directory clips;
    setUp(() => clips = Directory.systemTemp.createTempSync('wf_reader'));
    tearDown(() => clips.deleteSync(recursive: true));

    test('reads back what the store wrote, in readable words', () async {
      final store =
          WarframeHistoryStore(Directory(p.join(clips.path, '.warframe')));
      await store.writeSession(
          parseEeLogText(eeLogHeader() + fissureBlock + tradeAndAbortBlock)
              .single);
      // One damaged file must not hide the good one.
      store.historyFile('broken').writeAsStringSync('{');

      final s = (await readWarframeHistory(clips)).single;
      final fissure = s.missions.first;
      expect(fissure.title, 'Cytherean (Venus) - Neo Fissure');
      expect((fissure.type, fissure.result), ('Defense', 'succeeded'));
      expect(fissure.duration.inSeconds, greaterThan(60));
      expect(s.rewards.map((r) => r.item),
          ['Test Prime Chassis Blueprint', 'Orokin Cell']);
      expect(s.trades, hasLength(1));
      expect(s.missions.last.result, 'aborted');
    });

    test('no history folder means no sessions', () async {
      expect(await readWarframeHistory(clips), isEmpty);
    });
  });

  group('guessWarframeAccountId', () {
    test('the one id present in every relic mission', () {
      expect(
        guessWarframeAccountId([
          _squads([
            (0, ['me', 'a', 'b']),
            (1, ['c', 'me']),
          ]),
          _squads([
            (0, ['me', 'a']),
          ]),
        ]),
        (id: 'me', missions: 3),
      );
    });

    test('a solo mission is enough', () {
      expect(
          guessWarframeAccountId([
            _squads([
              (0, ['me']),
            ])
          ])?.id,
          'me');
    });

    test('no guess while it could be a squadmate', () {
      expect(guessWarframeAccountId([]), isNull);
      expect(
          guessWarframeAccountId([
            _squads([
              (0, ['me', 'friend', 'a']),
              (1, ['me', 'friend']),
            ])
          ]),
          isNull,
          reason: 'always the same friend');
      expect(
          guessWarframeAccountId([
            _squads([
              (null, ['a']),
            ])
          ]),
          isNull,
          reason: 'not tied to a mission');
    });
  });
}
