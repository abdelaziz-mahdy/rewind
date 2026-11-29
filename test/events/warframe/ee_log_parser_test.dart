import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/events/warframe/ee_log_event.dart';
import 'package:rewind/src/events/warframe/ee_log_line.dart';

import 'ee_log_fixture.dart';

WarframeLogEvent? classify(String message,
        {String channel = 'Script', double secs = 1}) =>
    classifyEeLogLine(EeLogLine(
        secs: secs, channel: channel, level: 'Info', message: message));

void main() {
  group('EeLogLine.tryParse', () {
    test('splits seconds, channel, level and message', () {
      final l = EeLogLine.tryParse('16.938 Sys [Info]: Logged in X\r\n')!;
      expect(l.secs, 16.938);
      expect(l.channel, 'Sys');
      expect(l.level, 'Info');
      expect(l.message, 'Logged in X');
    });

    test('a line without a header is not a line', () {
      expect(EeLogLine.tryParse('Forma Blueprint x 2'), isNull);
      expect(EeLogLine.tryParse('Sys [Info]: All smart pointers'), isNull);
    });

    test('keeps an empty message (trailing space payloads)', () {
      final l = EeLogLine.tryParse('171.943 Net [Info]: Set squad mission: ')!;
      expect(l.message, 'Set squad mission: ');
    });
  });

  group('EeLogLineAssembler', () {
    test('joins continuation lines and completes on the next header', () {
      final a = EeLogLineAssembler();
      expect(a.add('1.0 Script [Info]: first part'), isNull);
      expect(a.add('second part\r'), isNull);
      final done = a.add('2.0 Sys [Info]: next')!;
      expect(done.message, 'first part\nsecond part');
      expect(a.flush()!.message, 'next');
      expect(a.flush(), isNull);
    });

    test('drops a continuation with nothing before it', () {
      final a = EeLogLineAssembler();
      expect(a.add('orphan'), isNull);
      expect(a.flush(), isNull);
    });
  });

  group('classifyEeLogLine', () {
    test('session header anchors local and UTC time', () {
      final e = classify(
          'Current time: Sun Nov 29 14:25:55 2026 [UTC: Sun Nov 29 18:25:55 2026]',
          channel: 'Sys') as SessionStarted;
      expect(e.utc, DateTime.utc(2026, 11, 29, 18, 25, 55));
      expect(e.local, DateTime(2026, 11, 29, 14, 25, 55));
    });

    test('space-padded day in the header', () {
      final e = classify(
          'Current time: Thu Nov  5 09:01:02 2026 [UTC: Thu Nov  5 13:01:02 2026]',
          channel: 'Sys') as SessionStarted;
      expect(e.utc, DateTime.utc(2026, 11, 5, 13, 1, 2));
    });

    test('login names the player', () {
      expect((classify('Logged in $fixturePlayer') as LoggedIn).name,
          fixturePlayer);
    });

    test('squad mission pick: SolNode with elite suffix and void tier', () {
      final e = classify(
          'Set squad mission: {"difficulty":0.5,"voidTier":"VoidT2","name":"SolNode23_EliteAlert"}',
          channel: 'Net') as MissionSelected;
      expect(e.nodeId, 'SolNode23');
      expect(e.elite, isTrue);
      expect(e.voidTier, 'VoidT2');
    });

    test('squad mission pick: _HUB suffix marks a hub', () {
      final e = classify(
          'Set squad mission: {"difficulty":0,"name":"SolarisUnitedHub1_HUB"}',
          channel: 'Net') as MissionSelected;
      expect((e.nodeId, e.hub, e.elite), ('SolarisUnitedHub1', true, false));
      expect(e.variant, 'HUB');
    });

    test('squad mission pick: junction name passes through', () {
      final e = classify(
          'Set squad mission: {"difficulty":0.25,"name":"EarthToVenusJunction"}',
          channel: 'Net') as MissionSelected;
      expect(e.nodeId, 'EarthToVenusJunction');
      expect(e.elite, isFalse);
    });

    test('empty squad mission clears the pick', () {
      final e = classify('Set squad mission: ', channel: 'Net');
      expect(e, isA<MissionSelected>());
      expect((e as MissionSelected).nodeId, isNull);
    });

    test('host start and OpenLevel name the level; the ship returns', () {
      expect(
          (classify('ThemedSquadOverlay.lua: Lobby::Host_StartMatch: launching '
                      'level for SolNode23 (/Lotus/Levels/Proc/Corpus/X)')
                  as MissionLevelOpened)
              .levelPath,
          '/Lotus/Levels/Proc/Corpus/X');
      expect(
          (classify('FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/Corpus/X',
                  channel: 'Game') as MissionLevelOpened)
              .levelPath,
          '/Lotus/Levels/Proc/Corpus/X');
      expect(
          classify('FrameworkCmd::OpenLevel - /Lotus/Levels/Proc/PlayerShip',
              channel: 'Game'),
          isA<ReturnedToShip>());
      // The engine's own ServerFramework variant is not a level change.
      expect(
          classify('ServerFramework:OpenLevel - /Lotus/Levels/Proc/PlayerShip/'
              'AeAg.lp'),
          isNull);
    });

    test('launch line names the node; hub level name marks a hub', () {
      final e = classify('ThemedSquadOverlay.lua: Lobby::Host_StartMatch: '
          'launching level for CetusHub4_HUB (/Lotus/Levels/Proc/'
          'CivilianHubs/OstronTown)') as MissionLevelOpened;
      expect((e.launchNodeId, e.launchHub, e.levelPath),
          ('CetusHub4', true, '/Lotus/Levels/Proc/CivilianHubs/OstronTown'));
      expect(
          classify('Init town game rules - hub level name: CetusHub4_HUB',
              channel: 'Game'),
          isA<HubEntered>());
    });

    test('mission name, game rules and mission type', () {
      expect(
          (classify('ThemedSquadOverlay.lua: Mission name: VENUS JUNCTION '
                  '(Earth)') as MissionNamed)
              .name,
          'VENUS JUNCTION (Earth)');
      expect(
          (classify('Loading game rules: LotusRankUpGameRules', channel: 'Sys')
                  as GameRulesLoaded)
              .rules,
          'LotusRankUpGameRules');
      expect(
          (classify('OnStateStarted, mission type=MT_DEFENSE', channel: 'Game')
                  as MissionTypeStarted)
              .missionType,
          'MT_DEFENSE');
    });

    test('mission outcomes', () {
      expect(classify('EndOfMatch.lua: Mission Succeeded'),
          isA<MissionSucceeded>());
      expect(classify('EndOfMatch.lua: Mission Failed'), isA<MissionFailed>());
      expect(classify('TopMenu.lua: Abort: mission ended by user'),
          isA<MissionAborted>());
      expect(classify('TopMenu.lua: Abort: in hub'), isNull);
      expect(classify('ExtractionTimer.lua: EOM: All players extracting'),
          isA<PlayersExtracting>());
      expect(
          classify(
              'EndOfMatch.lua: EndOfMatch.lua: GiveMissionRewards. success=true'),
          isA<MissionRewardsGiven>());
      expect(classify('Lotus: ReturnedToShip'), isA<ReturnedToShip>());
    });

    test('relic reward carries the account id and item', () {
      final e = classify('VoidProjections: $fixtureOwnId gets reward '
              '/Lotus/StoreItems/Types/Items/MiscItems/OrokinCell')
          as RelicRewardLine;
      expect(e.accountId, fixtureOwnId);
      expect(e.item, '/Lotus/StoreItems/Types/Items/MiscItems/OrokinCell');
    });

    test('defense waves and rotation rewards', () {
      expect(
          (classify('WaveDefend.lua: Starting wave 4') as DefenseWave).wave, 4);
      expect(
          (classify('LoopDefend.lua: Loop Defense wave: 7') as DefenseWave)
              .wave,
          7);
      expect(
          classify(
              'SurvivalMission.lua: Survival: Gave reward tier 1 at 300.0'),
          isA<RotationReward>());
      expect(classify('Created /Lotus/Interface/DefenseReward.swf'),
          isA<RotationReward>());
      // A re-shown HUD, not a reward screen (verified live).
      expect(classify('DefenseReward.lua: DBG: HudVis 1'), isNull);
      expect(classify('DefenseReward.lua: DBG: HudVis 0'), isNull);
      expect(
          classify('WaveDefend.lua: Defense: Starting defense waves'), isNull);
    });

    test('multi-line trade confirmation, parsed', () {
      final a = EeLogLineAssembler();
      final lines = <EeLogLine>[];
      for (final raw in tradeAndAbortBlock.split('\n')) {
        final l = a.add(raw);
        if (l != null) lines.add(l);
      }
      final trade =
          lines.map(classifyEeLogLine).whereType<TradeProposed>().single;
      expect(trade.partner, 'TestTrader');
      expect(trade.offered, ['Forma Blueprint x 2']);
      expect(trade.received, ['Platinum x 45']);
      expect(
          lines
              .map(classifyEeLogLine)
              .whereType<DialogAnswered>()
              .single
              .accepted,
          isTrue);
    });

    test('a trade dialog cut off before its buttons is not a trade', () {
      expect(
          classify('Dialog.lua: Dialog::CreateOkCancel(description=Are you '
              'sure you want to accept this trade? You are offering'),
          isNull);
    });

    test('node hints: MISSION_SCORE and consumables', () {
      final score =
          classify('MISSION_SCORE SolNode26 0x0009FD3E', channel: 'Sys')
              as MissionNodeHint;
      expect(score.nodeId, 'SolNode26');
      final hint = classify(
          'SyncAutoPopulatedConsumables for mission MT_DEFENSE with location '
          'SolNode26',
          channel: 'Sys') as MissionNodeHint;
      expect((hint.nodeId, hint.missionType), ('SolNode26', 'MT_DEFENSE'));
    });

    test('alerts, star-chart hovers and LOAD_LEVEL are not missions', () {
      expect(
          classify('Background.lua: EliteAlertMission at SolNode72 (Pluto - '
              'Outer Terminus)'),
          isNull);
      expect(classify('MapRedux::NodeRollOver SolNode26 - LITH'), isNull);
      expect(
          classify(
              'Sending LOAD_LEVEL to SquadMateOne [mission={"difficulty":'
              '0.25,"name":"SolNode26"}, hub=]',
              channel: 'Net'),
          isNull);
    });

    test('shutdown and noise', () {
      expect(classify('Main Shutdown Complete.', channel: 'Sys'),
          isA<SessionEnded>());
      expect(
          classify('CheckItemMastery.lua: [CheckItemMastery] User has 3 maxed '
              'items (when needed 5)'),
          isNull);
      expect(classify('Mission progress XP: 188', channel: 'Game'), isNull);
    });
  });
}
