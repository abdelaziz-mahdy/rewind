import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/games/steam_app_matcher.dart';
import 'package:rewind/src/settings/game_config.dart';

void main() {
  group('gameIdForSteamName', () {
    test(
        'matches a configured game by display name, ignoring case and '
        'punctuation', () {
      final configs = [
        GameConfig(gameId: 'app:repo', displayName: 'R.E.P.O.'),
        GameConfig(
            gameId: 'app:golf_with_your_friends',
            displayName: 'Golf With Your Friends'),
      ];

      expect(
        gameIdForSteamName('Golf With Your Friends', configs),
        'app:golf_with_your_friends',
      );
      expect(gameIdForSteamName('r.e.p.o', configs), 'app:repo');
    });

    test('falls back to the gameId slug when a config has no display name', () {
      final configs = [
        GameConfig(gameId: 'app:big_walk'),
      ];

      expect(gameIdForSteamName('Big Walk', configs), 'app:big_walk');
    });

    test('returns null when nothing matches', () {
      final configs = [
        GameConfig(gameId: 'app:repo', displayName: 'R.E.P.O.'),
      ];

      expect(gameIdForSteamName('Team Fortress 2', configs), isNull);
      expect(gameIdForSteamName(null, configs), isNull);
      expect(gameIdForSteamName('', configs), isNull);
    });

    test('never resolves to a steam: placeholder config', () {
      // A previous fallback save creates a `steam:<appid>` config row whose
      // slug can never be a real match target — resolving to it would keep
      // the split-group bug alive.
      final configs = [
        GameConfig(
            gameId: 'steam:431240',
            displayName: 'Golf With Your '
                'Friends'),
      ];

      expect(gameIdForSteamName('Golf With Your Friends', configs), isNull);
    });
  });
}
