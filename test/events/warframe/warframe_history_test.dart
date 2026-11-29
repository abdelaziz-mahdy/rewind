import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/events/warframe/warframe_history.dart';
import 'package:rewind/src/events/warframe/warframe_reparse.dart';

import 'ee_log_fixture.dart';

void main() {
  group('WarframeSessionTracker (via parseEeLogText)', () {
    late WarframeSession s;
    setUp(() {
      s = parseEeLogText(fullFixtureLog(), ownAccountId: fixtureOwnId).single;
    });

    test('session identity and wall-clock anchoring', () {
      expect(s.id, '2026-11-29_14-25-55');
      expect(s.startedAtUtc, DateTime.utc(2026, 11, 29, 18, 25, 55));
      expect(s.player, fixturePlayer);
      // 800.000 - 0.484 seconds after the header.
      expect(s.endedAt,
          s.startedAtUtc.add(const Duration(microseconds: 799516000)));
    });

    test(
        'the Mastery test is recorded as one, the Dojo visit is not a '
        'separate mission', () {
      expect(s.missions.map((m) => m.kind).toList(), [
        MissionKind.masteryTest,
        MissionKind.mission,
        MissionKind.mission,
        MissionKind.mission,
      ]);
      expect(s.missions.first.result, MissionResult.succeeded);
    });

    test('junction: node, friendly name, type, result', () {
      final m = s.missions[1];
      expect(m.nodeId, 'EarthToVenusJunction');
      expect(m.displayName, 'VENUS JUNCTION (Earth)');
      expect(m.logMissionType, 'MT_JUNCTION');
      expect(m.levelPath, '/Lotus/Levels/Proc/Hub/TennoJunctionProcLevel');
      expect(m.result, MissionResult.succeeded);
      expect(m.rewardsGiven, isTrue);
      expect(m.endedAt, isNotNull);
    });

    test('fissure: waves, rotation, extraction, void tier', () {
      final m = s.missions[2];
      expect(m.nodeId, 'SolNode23');
      expect(m.voidTier, 'VoidT2');
      expect(m.defenseWaves, 2);
      expect(m.rotationRewards, 1);
      expect(m.extracted, isTrue);
      expect(m.result, MissionResult.succeeded);
    });

    test('relic rewards: only the own pick is mine', () {
      expect(s.relicRewards, hasLength(2));
      expect(s.relicRewards[0].mine, isTrue);
      expect(s.relicRewards[0].missionIndex, 2);
      expect(s.relicRewards[1].accountId, fixtureSquadId);
      expect(s.relicRewards[1].mine, isFalse);
    });

    test('unknown own account id: attribution fails closed (null)', () {
      final anon = parseEeLogText(fullFixtureLog()).single;
      expect(anon.relicRewards.map((r) => r.mine), [null, null]);
    });

    test('trade accepted, then an aborted mission', () {
      expect(s.trades.single.status, TradeStatus.accepted);
      expect(s.trades.single.partner, 'TestTrader');
      final aborted = s.missions[3];
      expect(aborted.nodeId, 'SolNode30');
      expect(aborted.result, MissionResult.aborted);
    });

    test('a declined trade', () {
      final log = eeLogHeader() +
          tradeAndAbortBlock.replaceFirst('SendResult(4)', 'SendResult(5)');
      expect(parseEeLogText(log).single.trades.single.status,
          TradeStatus.declined);
    });

    test('hosted squad: node from Host loading, alerts/hovers ignored', () {
      final m = parseEeLogText(eeLogHeader() + hostedSquadBlock)
          .single
          .missions
          .single;
      expect(m.nodeId, 'SolNode26');
      expect(m.levelPath, '/Lotus/Levels/Proc/Grineer/GrineerForestDefense');
      expect(m.logMissionType, 'MT_DEFENSE');
      expect(m.result, MissionResult.succeeded);
    });

    test('client join: node from the pick, no display name', () {
      final m = parseEeLogText(eeLogHeader() + clientJoinBlock)
          .single
          .missions
          .single;
      expect(m.nodeId, 'SolNode75');
      expect(m.displayName, isNull);
      expect(m.result, MissionResult.succeeded);
      // No level line on a client: the mission starts at OnStateStarted,
      // not at the win (verified live: it used to last 0 s).
      expect(m.logMissionType, 'MT_SABOTAGE');
      expect(m.endedAt!.difference(m.startedAt).inSeconds, 70);
    });

    test('ClanNode ids are kept as the node', () {
      final m =
          parseEeLogText(eeLogHeader() + clanNodeBlock).single.missions.single;
      expect((m.nodeId, m.displayName), ('ClanNode2', 'Coba (Earth)'));
    });

    test('real Defense run: waves, one reward screen counted once', () {
      final m = parseEeLogText(eeLogHeader() + realDefenseBlock)
          .single
          .missions
          .single;
      expect(m.nodeId, 'SolNode26');
      expect(m.defenseWaves, 9);
      expect(m.rotationRewards, 3,
          reason: 'one swf load per screen; HUD re-shows do not count');
      expect(m.result, MissionResult.succeeded);
    });

    test('invasion: suffix kept as variant, node id stripped', () {
      final m =
          parseEeLogText(eeLogHeader() + invasionBlock).single.missions.single;
      expect((m.nodeId, m.variant), ('SolNode104', 'InvasionDefender'));
      expect(m.displayName, 'Fossa (Venus) - INVASION (Corpus)');
    });

    test('Cetus (no json pick) after an invasion is a hub, not a mission', () {
      final s =
          parseEeLogText(eeLogHeader() + invasionBlock + cetusHubBlock).single;
      expect(s.missions.map((m) => m.nodeId), ['SolNode104']);
    });

    test('hub, then a client join: the hub node never leaks in', () {
      final hubOpen = cetusHubBlock.split('\n')
        ..removeWhere((l) => l.contains('PlayerShip')); // still in Cetus
      for (final withLevel in [true, false]) {
        final join = withLevel
            ? clientFromHubBlock
            : clientFromHubBlock
                .split('\n')
                .where((l) => !l.contains('CorpusShipSpy'))
                .join('\n');
        final m = parseEeLogText(eeLogHeader() + hubOpen.join('\n') + join)
            .single
            .missions
            .single;
        expect((
          m.kind,
          m.nodeId,
          m.variant,
          m.displayName,
          m.result
        ), (
          MissionKind.mission,
          'SolNode17',
          'Nightmare',
          'Proteus (Neptune) - Nightmare',
          MissionResult.succeeded,
        ), reason: 'withLevel: $withLevel');
      }
    });

    test('the launch line beats a stale pick', () {
      final log = eeLogHeader() +
          hostedSquadBlock.replaceFirst('900.000 Script [Info]: Background',
              '899.000 Net [Info]: Set squad mission: {"name":"SolNode1"}\n900.000 Script [Info]: Background');
      final m = parseEeLogText(log).single.missions.single;
      expect(m.nodeId, 'SolNode26');
    });

    test('a hub visit (Fortuna) is not a mission', () {
      final s = parseEeLogText(eeLogHeader() + fortunaHubBlock + junctionBlock)
          .single;
      expect(s.missions.map((m) => m.displayName), ['VENUS JUNCTION (Earth)']);
    });

    test('implicit mission start falls back to the pick time', () {
      final m = parseEeLogText(eeLogHeader() +
              clientJoinBlock
                  .split('\n')
                  .where((l) => !l.contains('OnStateStarted'))
                  .join('\n'))
          .single
          .missions
          .single;
      expect(m.endedAt!.difference(m.startedAt).inSeconds, 80);
    });

    test('a client rejoin starts a new attempt', () {
      final ms =
          parseEeLogText(eeLogHeader() + clientRejoinBlock).single.missions;
      expect(ms.map((m) => (m.nodeId, m.result)), [
        ('SolNode75', null),
        ('SolNode75', MissionResult.succeeded),
      ]);
      expect(ms.last.endedAt!.difference(ms.last.startedAt).inSeconds, 745);
    });

    test('unseen start: MISSION_SCORE names the mission', () {
      final m = parseEeLogText(eeLogHeader() + unknownStartBlock)
          .single
          .missions
          .single;
      expect(m.nodeId, 'SolNode128');
      expect(m.result, MissionResult.succeeded);
    });

    test('lines before any session header are ignored', () {
      expect(parseEeLogText(junctionBlock), isEmpty);
    });

    test('two launches in one text are two sessions', () {
      final two = parseEeLogText(eeLogHeader() +
          junctionBlock +
          eeLogHeader(
              local: 'Mon Nov 30 10:00:00 2026',
              utc: 'Mon Nov 30 14:00:00 2026'));
      expect(
          two.map((x) => x.id), ['2026-11-29_14-25-55', '2026-11-30_10-00-00']);
    });
  });

  group('WarframeSession.toJson (documented schema v1)', () {
    test('has every documented field and resolves node names', () {
      final s =
          parseEeLogText(fullFixtureLog(), ownAccountId: fixtureOwnId).single;
      final j = jsonDecode(jsonEncode(s.toJson(
          nodeInfo: (id) => id == 'SolNode23'
              ? const SolNodeInfo(
                  name: 'Cytherean (Venus)',
                  missionType: 'Interception',
                  faction: 'Corpus')
              : null))) as Map<String, dynamic>;
      expect(j.keys, [
        'schemaVersion',
        'sessionId',
        'startedAt',
        'endedAt',
        'lastLineAt',
        'player',
        'missions',
        'relicRewards',
        'trades',
      ]);
      expect(j['schemaVersion'], 1);
      expect(j['startedAt'], '2026-11-29T18:25:55.000Z');
      final missions = (j['missions'] as List).cast<Map<String, dynamic>>();
      expect(missions[2].keys, [
        'kind',
        'displayName',
        'nodeId',
        'variant',
        'nodeName',
        'missionType',
        'faction',
        'logMissionType',
        'elite',
        'voidTier',
        'levelPath',
        'startedAt',
        'endedAt',
        'result',
        'rewardsGiven',
        'extracted',
        'defenseWaves',
        'rotationRewards',
      ]);
      expect(missions[2]['nodeName'], 'Cytherean (Venus)');
      expect(missions[1]['nodeName'], isNull, reason: 'unknown node: raw id');
      expect(missions[1]['nodeId'], 'EarthToVenusJunction');
      expect(missions[0]['kind'], 'masteryTest');
      expect((j['relicRewards'] as List).first, {
        'at': '2026-11-29T18:34:37.516Z',
        'item': '/Lotus/StoreItems/Types/Recipes/WarframeRecipes/'
            'TestPrimeChassisBlueprint',
        'accountId': fixtureOwnId,
        'mine': true,
        'missionIndex': 2,
      });
      expect((j['trades'] as List).single['status'], 'accepted');
    });
  });
}
