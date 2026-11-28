import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/obs/app_info.dart';
import 'package:rewind/src/ui/capture_app_match.dart';

void main() {
  group('appMatchesProcess', () {
    test('matches via a substring of the app name', () {
      const app =
          AppInfo(bundleId: 'com.example.app', name: 'My CS2 Overlay', pid: 1);
      expect(appMatchesProcess(app, 'cs2'), isTrue);
    });

    test('matches via a substring of the bundle id', () {
      const app =
          AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 1);
      expect(appMatchesProcess(app, 'cs2'), isTrue);
    });

    test('is case-insensitive', () {
      const app =
          AppInfo(bundleId: 'com.example.app', name: 'VALORANT', pid: 1);
      expect(appMatchesProcess(app, 'valorant'), isTrue);
    });

    test('false when neither name nor bundle id contains the needle', () {
      const app = AppInfo(bundleId: 'com.apple.safari', name: 'Safari', pid: 1);
      expect(appMatchesProcess(app, 'cs2'), isFalse);
    });
  });

  group('findRunningApp', () {
    const apps = [
      AppInfo(bundleId: 'com.apple.safari', name: 'Safari', pid: 1),
      AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 2),
    ];

    test('returns the first matching app', () {
      expect(findRunningApp('cs2', apps)?.bundleId, 'com.valve.cs2');
    });

    test('returns null when nothing matches', () {
      expect(findRunningApp('dota2', apps), isNull);
    });
  });

  group('matchingCatalogGame', () {
    test('finds the catalog entry whose processMatch matches the app', () {
      const app =
          AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 1);
      final match = matchingCatalogGame(app);
      expect(match?.gameId, 'app:cs2');
    });

    test('null when no catalog entry matches', () {
      const app =
          AppInfo(bundleId: 'com.example.discord', name: 'Discord', pid: 1);
      expect(matchingCatalogGame(app), isNull);
    });
  });

  group('slugify', () {
    test('lowercases and collapses non-alphanumerics to underscores', () {
      expect(slugify('OBS Studio'), 'obs_studio');
    });

    test('trims leading/trailing underscores', () {
      expect(slugify('  Discord!! '), 'discord');
    });

    test('collapses runs of separators into a single underscore', () {
      expect(slugify('Riot---Client'), 'riot_client');
    });

    test('empty for a symbols-only input', () {
      expect(slugify('***'), '');
    });
  });

  group('gameIdForApp', () {
    test('reuses the catalog gameId for a catalog-matched app — no duplicate',
        () {
      const app =
          AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 1);
      expect(gameIdForApp(app), 'app:cs2');
    });

    test('mints a fresh app:<slug> id for a non-catalog app', () {
      const app = AppInfo(bundleId: 'com.hnc.Discord', name: 'Discord', pid: 1);
      expect(gameIdForApp(app), 'app:discord');
    });

    test('falls back to the bundle id slug when the name has no letters/digits',
        () {
      const app = AppInfo(bundleId: 'com.example.app42', name: '★★★', pid: 1);
      expect(gameIdForApp(app), 'app:com_example_app42');
    });
  });

  group('partitionCapturableApps', () {
    test('games = catalog matches + Wine exes (empty bundleId), sorted', () {
      const apps = [
        AppInfo(bundleId: 'com.apple.Terminal', name: 'Terminal', pid: 1),
        AppInfo(bundleId: '', name: 'PenguinHotel-Win64-Shipping', pid: 2),
        AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 3),
        AppInfo(bundleId: 'com.hnc.Discord', name: 'Discord', pid: 4),
        AppInfo(bundleId: '', name: 'anotherwine', pid: 5),
      ];
      final grouped = partitionCapturableApps(apps);
      expect(grouped.games.map((a) => a.name).toList(),
          ['anotherwine', 'Counter-Strike 2', 'PenguinHotel-Win64-Shipping']);
      expect(
          grouped.others.map((a) => a.name).toList(), ['Discord', 'Terminal']);
    });

    test('a fullscreen app counts as a probable game', () {
      const apps = [
        AppInfo(bundleId: 'com.indie.fs', name: 'Fs', pid: 1, displayUuid: 'D'),
        AppInfo(bundleId: 'com.hnc.Discord', name: 'Discord', pid: 2),
      ];
      final grouped = partitionCapturableApps(apps);
      expect(grouped.games.map((a) => a.name), ['Fs']);
    });

    test('empty input yields two empty groups', () {
      final grouped = partitionCapturableApps(const []);
      expect(grouped.games, isEmpty);
      expect(grouped.others, isEmpty);
    });
  });

  group('gameLikelihood ranks what is probably a game first', () {
    test('catalog match, Wine exe and Steam game outrank a fullscreen app', () {
      const cs2 =
          AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 1);
      const wine = AppInfo(bundleId: '', name: 'Game-Win64-Shipping', pid: 2);
      const native = AppInfo(bundleId: 'com.indie.robot', name: 'REPO', pid: 3);
      const fullscreen = AppInfo(
          bundleId: 'com.indie.fs', name: 'Fs', pid: 4, displayUuid: 'D1');
      const plain = AppInfo(bundleId: 'com.indie.plain', name: 'Plain', pid: 5);
      expect(gameLikelihood(cs2), GameLikelihood.likely);
      expect(gameLikelihood(wine), GameLikelihood.likely);
      expect(gameLikelihood(native, isSteamGame: true), GameLikelihood.likely);
      expect(gameLikelihood(fullscreen), GameLikelihood.possible);
      expect(gameLikelihood(plain), GameLikelihood.unknown);
    });

    test('well-known non-game apps sink below unknown apps', () {
      for (final id in [
        'com.apple.Safari',
        'com.google.Chrome',
        'com.hnc.Discord',
        'com.microsoft.VSCode',
        // Windows: the title:class:exe window token.
        'Inbox - Chrome:Chrome_WidgetWin_1:chrome.exe',
        'Friends:Chrome_WidgetWin_1:Discord.exe',
      ]) {
        expect(gameLikelihood(AppInfo(bundleId: id, name: id, pid: 1)),
            GameLikelihood.unlikely,
            reason: id);
      }
    });

    test('a Windows game exe is not mistaken for an everyday app', () {
      expect(
          gameLikelihood(const AppInfo(
              bundleId: 'Hollow:UnityWndClass:Hollow.exe',
              name: 'Hollow',
              pid: 1,
              displayUuid: 'D1')),
          GameLikelihood.possible);
    });

    test('a fullscreen browser is still not a game', () {
      expect(
          gameLikelihood(const AppInfo(
              bundleId: 'com.google.Chrome',
              name: 'Google Chrome',
              pid: 1,
              displayUuid: 'D1')),
          GameLikelihood.unlikely);
    });

    test('rankByGameLikelihood: most likely first, then by name', () {
      const apps = [
        AppInfo(bundleId: 'com.apple.Terminal', name: 'Terminal', pid: 1),
        AppInfo(bundleId: 'com.indie.zeta', name: 'zeta', pid: 2),
        AppInfo(
            bundleId: 'com.indie.fs',
            name: 'Fullscreen',
            pid: 3,
            displayUuid: 'D1'),
        AppInfo(bundleId: '', name: 'WineGame', pid: 4),
        AppInfo(bundleId: 'com.indie.alpha', name: 'Alpha', pid: 5),
        AppInfo(bundleId: 'com.indie.steam', name: 'SteamOne', pid: 6),
      ];
      final ranked =
          rankByGameLikelihood(apps, isSteamGame: (a) => a.name == 'SteamOne');
      expect(ranked.map((a) => a.name).toList(), [
        'SteamOne',
        'WineGame',
        'Fullscreen',
        'Alpha',
        'zeta',
        'Terminal',
      ]);
    });
  });

  group('usesOfficialLogo (Riot policy: no official logos, art assets OK)', () {
    test('true for both of League\'s known gameIds', () {
      expect(usesOfficialLogo(gameId: 'league_of_legends'), isTrue);
      expect(usesOfficialLogo(gameId: 'app:league_of_legends'), isTrue);
    });

    test('true for a bundle id under com.riotgames.*, regardless of gameId',
        () {
      expect(
          usesOfficialLogo(
              gameId: 'app:some_other_riot_title',
              bundleId: 'com.riotgames.LeagueClientUx'),
          isTrue);
    });

    test('false for an unrelated game (icon capture proceeds normally)', () {
      expect(usesOfficialLogo(gameId: 'app:cs2', bundleId: 'com.valve.cs2'),
          isFalse);
      expect(usesOfficialLogo(gameId: 'app:cs2'), isFalse);
    });

    test('false for a Wine game (no bundle id at all)', () {
      expect(
          usesOfficialLogo(gameId: 'app:penguinhotel_win64_shipping'), isFalse);
    });
  });
}
