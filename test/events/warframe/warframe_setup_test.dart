import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/events/crossover_bottles.dart';
import 'package:rewind/src/events/game_event.dart';
import 'package:rewind/src/events/source_builder.dart';
import 'package:rewind/src/events/warframe/warframe_log_locator.dart';
import 'package:rewind/src/events/warframe_log_watcher.dart';
import 'package:rewind/src/games/game_descriptor.dart';
import 'package:rewind/src/obs/app_info.dart';
import 'package:rewind/src/settings/app_settings.dart';
import 'package:rewind/src/settings/game_config.dart';
import 'package:rewind/src/settings/learned_app_migration.dart';
import 'package:rewind/src/ui/capture_app_match.dart';

void main() {
  group('migrateLearnedAppsToCatalog', () {
    test('moves an Add-game Warframe config onto app:warframe', () {
      final settings = AppSettings()
        ..setConfig(GameConfig(
          gameId: 'app:warframe_x64',
          bufferSeconds: 90,
          processMatch: 'Warframe.x64',
          displayName: 'Warframe.x64',
          iconPath: '/icons/wf.png',
          enabledEvents: {GameEventKind.manual},
        ));
      final moved = migrateLearnedAppsToCatalog(settings);
      expect(moved, {'app:warframe_x64': 'app:warframe'});
      final ids = settings.allConfigs.map((c) => c.gameId).toList();
      expect(ids, ['app:warframe']);
      final cfg = settings.allConfigs.single;
      expect(cfg.bufferSeconds, 90);
      expect(cfg.processMatch, isNull, reason: 'the catalog supplies it');
      expect(cfg.displayName, isNull, reason: 'exe name, not a rename');
      expect(cfg.iconPath, '/icons/wf.png');
      expect(cfg.enabledEvents,
          containsAll([GameEventKind.manual, GameEventKind.missionComplete]));
      expect(migrateLearnedAppsToCatalog(settings), isEmpty,
          reason: 'idempotent');
    });

    test('keeps a real rename and an existing catalog config', () {
      final renamed = AppSettings()
        ..setConfig(GameConfig(
            gameId: 'app:warframe_x64',
            processMatch: 'Warframe.x64.exe',
            displayName: 'Space ninjas'));
      migrateLearnedAppsToCatalog(renamed);
      expect(renamed.allConfigs.single.displayName, 'Space ninjas');

      final both = AppSettings()
        ..setConfig(GameConfig(gameId: 'app:warframe', bufferSeconds: 45))
        ..setConfig(GameConfig(
            gameId: 'app:warframe_x64',
            bufferSeconds: 90,
            processMatch: 'Warframe.x64',
            iconPath: '/i.png'));
      migrateLearnedAppsToCatalog(both);
      final cfg = both.allConfigs.single;
      expect(cfg.bufferSeconds, 45);
      expect(cfg.iconPath, '/i.png');
    });

    test('carries a removal over; never folds a merely similar game', () {
      final settings = AppSettings()
        ..setConfig(GameConfig(
            gameId: 'app:warframe_x64', processMatch: 'Warframe.x64'))
        ..ignoredGameIds.add('app:warframe_x64')
        ..setConfig(GameConfig(
            gameId: 'app:minecraft_dungeons',
            processMatch: 'Minecraft Dungeons'));
      final moved = migrateLearnedAppsToCatalog(settings);
      expect(moved.keys, ['app:warframe_x64']);
      expect(settings.ignoredGameIds, {'app:warframe'});
      expect(settings.allConfigs.map((c) => c.gameId),
          contains('app:minecraft_dungeons'));
    });

    test('a game REMOVED before the catalog knew it stays removed', () {
      // Removing a game drops its config and leaves only the ignored id, so
      // there is no processMatch left to compare.
      final settings = AppSettings()
        ..ignoredGameIds.addAll({'app:warframe_x64', 'app:terminal'});
      final moved = migrateLearnedAppsToCatalog(settings);
      expect(moved, {'app:warframe_x64': 'app:warframe'},
          reason: 'its kept clips must move to the catalog id too');
      expect(settings.ignoredGameIds, {'app:warframe', 'app:terminal'});
      expect(buildSources(settings).where((s) => s.gameId == 'app:warframe'),
          isEmpty);
      expect(migrateLearnedAppsToCatalog(settings), isEmpty,
          reason: 'idempotent');
    });

    test('picking the Wine window today resolves to the catalog id', () {
      const app = AppInfo(name: 'Warframe.x64', bundleId: '', pid: 1);
      expect(gameIdForApp(app), 'app:warframe');
    });
  });

  group('catalog + descriptor + sources', () {
    test('Warframe has MISSION auto-clip groups', () {
      final groups = descriptorFor('app:warframe').eventGroups();
      expect(groups.single.kinds,
          [GameEventKind.missionComplete, GameEventKind.relicReward]);
    });

    test('buildSources: one Warframe source, the log watcher', () {
      final wf = buildSources(AppSettings())
          .where((s) => s.gameId == 'app:warframe')
          .toList();
      expect(wf.single, isA<WarframeLogWatcher>());
    });

    test('removed Warframe is not watched', () {
      final settings = AppSettings()..ignoredGameIds.add('app:warframe');
      expect(buildSources(settings).where((s) => s.gameId == 'app:warframe'),
          isEmpty);
    });
  });

  group('warframeLogCandidates', () {
    test('Windows: LOCALAPPDATA', () {
      expect(
          warframeLogCandidates(
              homeDir: r'C:\Users\x',
              isMacOS: false,
              isWindows: true,
              isLinux: false,
              localAppData: r'C:\Users\x\AppData\Local'),
          [r'C:\Users\x\AppData\Local\Warframe\EE.log']);
    });

    test('macOS: every bottle user, nothing hard-coded', () {
      expect(
          warframeLogCandidates(
              homeDir: '/Users/x',
              isMacOS: true,
              isWindows: false,
              isLinux: false,
              listBottleUserDirs: () => [
                    '/b/Steam/drive_c/users/crossover',
                    '/b/Other/drive_c/users/u'
                  ]),
          [
            '/b/Steam/drive_c/users/crossover/AppData/Local/Warframe/EE.log',
            '/b/Other/drive_c/users/u/AppData/Local/Warframe/EE.log',
          ]);
    });

    test('Linux: Proton prefixes', () {
      final c = warframeLogCandidates(
          homeDir: '/home/x', isMacOS: false, isWindows: false, isLinux: true);
      expect(c.first, contains('compatdata/230410/pfx'));
    });
  });

  group('CrossOver bottle helpers (real temp dirs)', () {
    late Directory home;
    setUp(() => home = Directory.systemTemp.createTempSync('wf_home_'));
    tearDown(() => home.deleteSync(recursive: true));

    test('lists bottles and their users, skipping Public', () {
      final bottles = crossOverBottlesDir(home.path);
      for (final u in ['crossover', 'Public']) {
        Directory(p.join(bottles, 'Steam', 'drive_c', 'users', u))
            .createSync(recursive: true);
      }
      Directory(p.join(bottles, 'Empty')).createSync(recursive: true);
      final found = listCrossOverBottles(home.path);
      expect(found.map(p.basename), ['Empty', 'Steam']);
      expect(listBottleUserProfiles(found.last).map(p.basename), ['crossover']);
      expect(listBottleUserProfiles(found.first), isEmpty);
    });

    test('no CrossOver installed: nothing, no throw', () {
      expect(listCrossOverBottles(home.path), isEmpty);
    });

    test('newestExisting picks the most recently written log', () {
      final a = File(p.join(home.path, 'a.log'))..writeAsStringSync('a');
      final b = File(p.join(home.path, 'b.log'))..writeAsStringSync('b');
      a.setLastModifiedSync(DateTime(2026, 1, 1));
      b.setLastModifiedSync(DateTime(2026, 6, 1));
      expect(newestExisting([a.path, b.path, '${home.path}/missing']), b.path);
    });
  });
}
