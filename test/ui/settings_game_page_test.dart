import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/events/warframe/warframe_history_reader.dart';
import 'package:rewind/src/events/game_event.dart';
import 'package:rewind/src/settings/app_settings.dart';
import 'package:rewind/src/settings/game_config.dart';
import 'package:rewind/src/ui/game_directory.dart';
import 'package:rewind/src/ui/settings_screen.dart';
import 'package:rewind/src/ui/widgets/game_tile_avatar.dart';
import 'package:rewind/src/ui/theme.dart';

Widget _app(Widget child) => MaterialApp(theme: rewindTheme(), home: child);

const _league = GameEntry(
  gameId: 'league_of_legends',
  displayName: 'League of Legends',
  detection: {DetectionMethod.liveClientApi, DetectionMethod.processWatch},
  active: false,
  clipCount: 0,
  totalSizeBytes: 0,
);

const _valorant = GameEntry(
  gameId: 'valorant',
  displayName: 'VALORANT',
  detection: {DetectionMethod.processWatch},
  processMatch: 'VALORANT-Win64-Shipping.exe',
  active: false,
  clipCount: 0,
  totalSizeBytes: 0,
);

/// Same game, but with the displayName [buildGameDirectory] would have
/// produced from an already-saved `GameConfig.displayName` override — used
/// by tests that pre-seed `settings` with an override, since a real caller
/// (`Shell`) always derives `gameEntries` FROM `settings`, but these widget
/// tests pass a hand-built [GameEntry] independently of it.
const _valorantRenamed = GameEntry(
  gameId: 'valorant',
  displayName: 'My VALORANT',
  detection: {DetectionMethod.processWatch},
  processMatch: 'VALORANT-Win64-Shipping.exe',
  active: false,
  clipCount: 0,
  totalSizeBytes: 0,
);

/// Opens the Advanced options disclosure on whichever page is currently
/// showing — same helper shape as `settings_screen_test.dart`'s own
/// `openAdvanced`.
Future<void> _openAdvanced(WidgetTester t) async {
  await t.tap(find.byKey(const ValueKey('advancedOptionsToggle')));
  await t.pumpAndSettle();
}

void main() {
  // Same viewport widening as settings_screen_test.dart: the Capture-mode
  // cards + buffer row + advanced disclosure push content below the default
  // 800x600 test viewport.
  setUp(() {
    final view = TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .implicitView!;
    view.physicalSize = const Size(1000, 1400);
    view.devicePixelRatio = 1.0;
  });
  tearDown(() {
    TestWidgetsFlutterBinding.ensureInitialized()
        .platformDispatcher
        .implicitView!
        .reset();
  });

  group('Warframe log settings', () {
    const warframe = GameEntry(
      gameId: 'app:warframe',
      displayName: 'Warframe',
      detection: {DetectionMethod.processWatch},
      processMatch: 'Warframe.x64',
      active: false,
      clipCount: 0,
      totalSizeBytes: 0,
    );

    testWidgets('only on Warframe; saves a valid account id, rejects junk',
        (t) async {
      final settings = AppSettings();
      var saves = 0;
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (_) async => saves++,
        displays: const [],
        gameEntries: const [warframe],
        initialGameId: 'app:warframe',
      )));
      await t.pump(const Duration(milliseconds: 300));
      // Relic rewards can't be attributed without the id: say so.
      final note = find.byKey(const ValueKey('relicNeedsAccountIdNote'));
      expect(note, findsNothing);
      await t.tap(find.text('RELIC REWARD'));
      await t.pump();
      expect(note, findsOneWidget);

      final field = find.byKey(const ValueKey('warframeAccountIdField'));
      expect(field, findsOneWidget);
      expect(find.byKey(const ValueKey('keepWarframeRawLogsSwitch')),
          findsOneWidget);

      await t.enterText(field, 'not-an-id');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(settings.warframeAccountId, isNull);
      expect(find.textContaining('24 characters'), findsOneWidget);

      await t.enterText(field, ' 0123456789ABCDEF01234567 ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(settings.warframeAccountId, '0123456789abcdef01234567');
      expect(note, findsNothing);
      expect(saves, greaterThan(0));

      await t.tap(find.byKey(const ValueKey('keepWarframeRawLogsSwitch')));
      await t.pump();
      expect(settings.keepWarframeRawLogs, isFalse);
      expect(find.byKey(const ValueKey('warframeRawLogKeepDropdown')),
          findsNothing);
    });

    testWidgets('offers the account id found in past relic missions',
        (t) async {
      const own = '0123456789abcdef01234567';
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [warframe],
        initialGameId: 'app:warframe',
        loadWarframeHistory: () async => [
          WarframeSessionRecord(startedAt: DateTime(2026), rewards: const [
            WarframeRewardRecord(item: 'x', accountId: own, missionIndex: 0),
          ]),
        ],
      )));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Probably $own'), findsOneWidget);
      expect(settings.warframeAccountId, isNull,
          reason: 'offered, never applied by itself');

      final use = find.byKey(const ValueKey('useWarframeAccountGuess'));
      await t.ensureVisible(use);
      await t.tap(use);
      await t.pump();
      expect(settings.warframeAccountId, own);
      expect(use, findsNothing);
    });

    testWidgets('absent for other games', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));
      await t.pump(const Duration(milliseconds: 300));
      expect(
          find.byKey(const ValueKey('warframeAccountIdField')), findsNothing);
    });
  });

  group('MY GAMES sidebar', () {
    testWidgets('is absent when gameEntries is empty', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
      )));

      expect(find.text('MY GAMES'), findsNothing);
    });

    testWidgets('lists one item per game entry, same order as given',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league, _valorant],
      )));

      expect(find.text('MY GAMES'), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsGame:league_of_legends')),
          findsOneWidget);
      expect(
          find.byKey(const ValueKey('settingsGame:valorant')), findsOneWidget);
    });

    testWidgets('selecting a game shows its page and hides the Capture page',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
      )));

      expect(find.text('Instant replay'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('settingsGame:league_of_legends')));
      await t.pump();

      // Two now: the still-visible sidebar row plus the page title.
      expect(find.text('League of Legends'), findsNWidgets(2));
      expect(
          find.textContaining(
              'everything not set here follows your Capture defaults'),
          findsOneWidget);
      expect(find.text('Instant replay'), findsNothing);
    });
  });

  group('Name field (Task 28: renameable game display names)', () {
    TextEditingController nameController(WidgetTester t) => t
        .widget<TextField>(find.byKey(const ValueKey('gameNameField')))
        .controller!;

    testWidgets(
        'renders for a renameable game, prefilled with its current name',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      expect(find.byKey(const ValueKey('gameNameField')), findsOneWidget);
      expect(nameController(t).text, 'VALORANT');
    });

    testWidgets(
        'is hidden for a descriptor-registered game (League) — not '
        'renameable in v1: renaming it would desync its two merged gameIds\' '
        'names', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(find.byKey(const ValueKey('gameNameField')), findsNothing);
    });

    testWidgets(
        'committing a new name on blur writes GameConfig.displayName, fires '
        'onChanged, and updates the page title + sidebar row live', (t) async {
      final calls = <AppSettings>[];
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      await t.enterText(
          find.byKey(const ValueKey('gameNameField')), 'My VALORANT');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump();

      expect(settings.configFor('valorant').displayName, 'My VALORANT');
      expect(calls, isNotEmpty);
      expect(calls.last.configFor('valorant').displayName, 'My VALORANT');
      // Both the page title and the still-visible sidebar row must show the
      // new name immediately — no need to close and reopen Settings.
      expect(find.text('My VALORANT'), findsAtLeastNWidgets(2));
      expect(
          find.descendant(
            of: find.byKey(const ValueKey('settingsGame:valorant')),
            matching: find.text('My VALORANT'),
          ),
          findsOneWidget);
    });

    testWidgets(
        'clearing the field on blur removes the override (writes null, '
        'never an empty string) and snaps the field back to the derived '
        'name', (t) async {
      final settings = AppSettings();
      settings.setConfig(
          GameConfig(gameId: 'valorant', displayName: 'My VALORANT'));
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorantRenamed],
        initialGameId: 'valorant',
      )));

      expect(nameController(t).text, 'My VALORANT');

      await t.enterText(find.byKey(const ValueKey('gameNameField')), '   ');
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump();

      expect(settings.configFor('valorant').displayName, isNull);
      expect(nameController(t).text, 'Valorant');
    });

    testWidgets('leaving the field unchanged does not fire onChanged',
        (t) async {
      final calls = <AppSettings>[];
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      await t.tap(find.byKey(const ValueKey('gameNameField')));
      await t.pump();
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pump();

      expect(calls, isEmpty);
    });
  });

  testWidgets('initialGameId opens Settings directly on that game\'s page',
      (t) async {
    await t.pumpWidget(_app(SettingsScreen(
      settings: AppSettings(),
      onChanged: (_) async {},
      displays: const [],
      gameEntries: const [_league],
      initialGameId: 'league_of_legends',
    )));

    // Sidebar row + page title.
    expect(find.text('League of Legends'), findsNWidgets(2));
    expect(find.text('Instant replay'), findsNothing);
  });

  testWidgets(
      'an initialGameId not present in gameEntries falls back to Capture',
      (t) async {
    await t.pumpWidget(_app(SettingsScreen(
      settings: AppSettings(),
      onChanged: (_) async {},
      displays: const [],
      gameEntries: const [_league],
      initialGameId: 'not_a_configured_game',
    )));

    expect(find.text('Instant replay'), findsOneWidget);
  });

  group('Capture mode', () {
    testWidgets(
        'defaults to Highlights selected (GameConfig.autoClip default) with '
        'its chips already visible', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(find.text('KILL'), findsOneWidget);
    });

    testWidgets('tapping Manual only writes autoClip=false and fires onChanged',
        (t) async {
      final calls = <AppSettings>[];
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      await t.tap(find.byKey(const ValueKey('captureMode:manual')));
      await t.pump();

      expect(settings.configFor('league_of_legends').autoClip, isFalse);
      expect(calls, isNotEmpty);
      expect(calls.last.configFor('league_of_legends').autoClip, isFalse);
    });

    testWidgets('chips hide under Manual and reappear under Highlights',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(find.byKey(const ValueKey('gameSettingsEventMatrix')),
          findsOneWidget);

      await t.tap(find.byKey(const ValueKey('captureMode:manual')));
      await t.pump();
      expect(
          find.byKey(const ValueKey('gameSettingsEventMatrix')), findsNothing);

      await t.tap(find.byKey(const ValueKey('captureMode:highlights')));
      await t.pump();
      expect(find.byKey(const ValueKey('gameSettingsEventMatrix')),
          findsOneWidget);
    });

    // Deaths were detected from day one (they feed match K/D) but were not
    // offered as a toggle, so the only way to learn they couldn't be clipped
    // was to ask. They're selectable now, and OFF by default — deaths outrun
    // kills roughly 2:1, so on-by-default would multiply everyone's disk use
    // without asking.
    testWidgets('deaths are offered, and off by default', (t) async {
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      final toggle = find.byKey(const ValueKey('eventToggle:death'));
      expect(toggle, findsOneWidget, reason: 'death must be pickable');
      expect(
          settings
              .configFor('league_of_legends')
              .enabledEvents
              .contains(GameEventKind.death),
          isFalse,
          reason: 'and must stay off until asked for');
      await t.tap(toggle);
      await t.pump();

      expect(
          settings
              .configFor('league_of_legends')
              .enabledEvents
              .contains(GameEventKind.death),
          isTrue);
    });

    testWidgets('tapping a chip writes enabledEvents and fires onChanged',
        (t) async {
      final calls = <AppSettings>[];
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(
          settings
              .configFor('league_of_legends')
              .enabledEvents
              .contains(GameEventKind.dragonKill),
          isFalse);

      await t.tap(find.byKey(const ValueKey('eventToggle:dragonKill')));
      await t.pump();

      expect(
          settings
              .configFor('league_of_legends')
              .enabledEvents
              .contains(GameEventKind.dragonKill),
          isTrue);
      expect(calls, isNotEmpty);

      // Untoggling removes it again.
      await t.tap(find.byKey(const ValueKey('eventToggle:dragonKill')));
      await t.pump();
      expect(
          settings
              .configFor('league_of_legends')
              .enabledEvents
              .contains(GameEventKind.dragonKill),
          isFalse);
    });

    testWidgets(
        'a process-detected game (no live vendor API) offers Manual + Full '
        'session, but NOT Highlights (no event feed to auto-clip)', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      // Manual and Full session apply to any game; Highlights needs events.
      expect(find.byKey(const ValueKey('captureMode:manual')), findsOneWidget);
      expect(find.byKey(const ValueKey('captureMode:full')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('captureMode:highlights')), findsNothing);
      expect(
          find.byKey(const ValueKey('gameSettingsEventMatrix')), findsNothing);
      // And a note explaining why Highlights is absent.
      expect(
          find.byKey(const ValueKey('noAutoClipEventsNote')), findsOneWidget);

      // Manual must be SELECTED, not merely present. `GameConfig.autoClip`
      // defaults to true and the mode used to be derived as
      // "autoClip ? highlights : manual" regardless of whether Highlights was
      // even offered — so a process-only game resolved to a card that isn't
      // on screen and BOTH visible radios rendered empty. The mode looked
      // unset on every such game.
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('captureMode:manual')),
              matching: find.byIcon(Icons.radio_button_checked)),
          findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('captureMode:full')),
              matching: find.byIcon(Icons.radio_button_checked)),
          findsNothing);
    });

    testWidgets('Full session card is offered for a live-API game too',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));
      expect(find.byKey(const ValueKey('captureMode:manual')), findsOneWidget);
      expect(
          find.byKey(const ValueKey('captureMode:highlights')), findsOneWidget);
      expect(find.byKey(const ValueKey('captureMode:full')), findsOneWidget);
    });

    testWidgets(
        'picking Full session writes recordFullSession and clears '
        'autoClip', (t) async {
      final calls = <AppSettings>[];
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      await t.tap(find.byKey(const ValueKey('captureMode:full')));
      await t.pump();

      final cfg = calls.last.configFor('league_of_legends');
      expect(cfg.recordFullSession, isTrue);
      expect(cfg.autoClip, isFalse);
      // The Highlights event matrix is hidden under Full session.
      expect(
          find.byKey(const ValueKey('gameSettingsEventMatrix')), findsNothing);
      expect(find.byKey(const ValueKey('fullSessionNote')), findsOneWidget);
    });
  });

  group('Buffer length', () {
    testWidgets('shows "Use default" when no override has been made yet',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(defaultBufferSeconds: 30),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(find.textContaining('Use default (30 s)'), findsOneWidget);
    });

    testWidgets(
        'picking 60 s writes the per-game override and fires '
        'onChanged', (t) async {
      final calls = <AppSettings>[];
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      await t.tap(find.byKey(const ValueKey('gameBufferDropdown')));
      await t.pumpAndSettle();
      await t.tap(find.text('60 s').last);
      await t.pumpAndSettle();

      expect(settings.configFor('league_of_legends').bufferSeconds, 60);
      expect(calls, isNotEmpty);
    });
  });

  group('Post-event delay', () {
    testWidgets('defaults to 5 s when no override has been made yet',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      final dropdown = t.widget<DropdownButtonFormField<int>>(
          find.byKey(const ValueKey('postEventDelayDropdown')));
      expect(dropdown.initialValue, 5);
      expect(
          find.textContaining(
              'Another event during this window extends the same clip.'),
          findsOneWidget);
    });

    testWidgets(
        'picking 8 s writes the per-game override and fires '
        'onChanged', (t) async {
      final calls = <AppSettings>[];
      final settings = AppSettings();
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (s) async => calls.add(s),
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      await t.tap(find.byKey(const ValueKey('postEventDelayDropdown')));
      await t.pumpAndSettle();
      await t.tap(find.text('8 s').last);
      await t.pumpAndSettle();

      expect(settings.configFor('league_of_legends').postEventSeconds, 8);
      expect(calls, isNotEmpty);
      expect(calls.last.configFor('league_of_legends').postEventSeconds, 8);
    });

    testWidgets('hidden for a process-detected game (no event matrix to delay)',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      expect(
          find.byKey(const ValueKey('postEventDelayDropdown')), findsNothing);
    });

    testWidgets('hidden under Manual only, reappears under Highlights',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(
          find.byKey(const ValueKey('postEventDelayDropdown')), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('captureMode:manual')));
      await t.pump();
      expect(
          find.byKey(const ValueKey('postEventDelayDropdown')), findsNothing);

      await t.tap(find.byKey(const ValueKey('captureMode:highlights')));
      await t.pump();
      expect(
          find.byKey(const ValueKey('postEventDelayDropdown')), findsOneWidget);
    });
  });

  group('No auto-clip events note (process-detected games)', () {
    testWidgets(
        'shown unconditionally in place of the Capture mode section, with '
        'no delay row', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      expect(
          find.byKey(const ValueKey('noAutoClipEventsNote')), findsOneWidget);
      expect(find.textContaining('no highlights to auto-clip'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('postEventDelayDropdown')), findsNothing);
    });

    testWidgets('never shown for a live-API game (League always has groups)',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      expect(find.byKey(const ValueKey('noAutoClipEventsNote')), findsNothing);
    });
  });

  group('Advanced options — Detection', () {
    testWidgets('reports Live Client API for League', (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_league],
        initialGameId: 'league_of_legends',
      )));

      await _openAdvanced(t);
      expect(find.text('Live Client API (automatic)'), findsOneWidget);
    });

    testWidgets('reports the process match for a process-detected game',
        (t) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [_valorant],
        initialGameId: 'valorant',
      )));

      await _openAdvanced(t);
      expect(find.text('Process: VALORANT-Win64-Shipping.exe'), findsOneWidget);
    });
  });

  // Removing a game is two decisions: forget it (cheap to undo — Add game
  // puts it back) and delete its clips (impossible to undo). The second is an
  // explicit opt-in, never a side effect of pressing the first.
  group('remove this game', () {
    const withClips = GameEntry(
      gameId: 'app:cs2',
      displayName: 'Counter-Strike 2',
      detection: {DetectionMethod.processWatch},
      active: false,
      clipCount: 6,
      totalSizeBytes: 250 * 1024 * 1024,
    );

    Future<void> openGame(WidgetTester t, GameEntry entry,
        {void Function(String, {required bool deleteClips})? onRemove}) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: AppSettings(),
        onChanged: (_) async {},
        displays: const [],
        gameEntries: [entry],
        onRemoveGame: onRemove,
      )));
      await t.tap(find.byKey(ValueKey('settingsGame:${entry.gameId}')));
      await t.pump();
    }

    testWidgets('is not offered when the caller cannot remove anything',
        (t) async {
      await openGame(t, _league);
      expect(find.byKey(const ValueKey('removeGameButton')), findsNothing);
    });

    testWidgets('keeps the clips unless the box is ticked', (t) async {
      String? removed;
      bool? deleted;
      await openGame(t, withClips, onRemove: (id, {required deleteClips}) {
        removed = id;
        deleted = deleteClips;
      });

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();
      expect(find.textContaining('Also delete 6 clips'), findsOneWidget);
      expect(find.textContaining('250 MB'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('removeGameConfirmButton')));
      await t.pumpAndSettle();

      expect(removed, 'app:cs2');
      expect(deleted, isFalse);
    });

    testWidgets('deletes the clips when it is', (t) async {
      bool? deleted;
      await openGame(t, withClips,
          onRemove: (id, {required deleteClips}) => deleted = deleteClips);

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('removeGameDeleteClips')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('removeGameConfirmButton')));
      await t.pumpAndSettle();

      expect(deleted, isTrue);
    });

    testWidgets('a game with no clips is not asked about deleting them',
        (t) async {
      await openGame(t, _league, onRemove: (id, {required deleteClips}) {});

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();

      expect(find.byKey(const ValueKey('removeGameDeleteClips')), findsNothing);
    });

    testWidgets('cancelling removes nothing', (t) async {
      var called = false;
      await openGame(t, withClips,
          onRemove: (id, {required deleteClips}) => called = true);

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();

      expect(called, isFalse);
    });

    // A ticked box that survived a cancel would arm the irreversible half of
    // the next removal without the user touching it.
    testWidgets('the delete box starts clear on every open', (t) async {
      bool? deleted;
      await openGame(t, withClips,
          onRemove: (id, {required deleteClips}) => deleted = deleteClips);

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('removeGameDeleteClips')));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();

      await t.tap(find.byKey(const ValueKey('removeGameButton')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('removeGameConfirmButton')));
      await t.pumpAndSettle();

      expect(deleted, isFalse);
    });
  });

  // A Wine/CrossOver game has no bundle icon to resolve and no Steam entry to
  // look up, so it sits on a letter monogram forever; a resolved icon can
  // also simply be the wrong one. Either way, the fix is to point at a file.
  group('the icon picker', () {
    const wineGame = GameEntry(
      gameId: 'app:penguinhotel_win64_shipping',
      displayName: 'PenguinHotel-Win64-Shipping',
      detection: {DetectionMethod.processWatch},
      processMatch: 'PenguinHotel-Win64-Shipping',
      active: true,
      clipCount: 0,
      totalSizeBytes: 0,
    );

    Future<void> openGame(WidgetTester t, AppSettings settings) async {
      await t.pumpWidget(_app(SettingsScreen(
        settings: settings,
        onChanged: (_) async {},
        displays: const [],
        gameEntries: const [wineGame],
      )));
      await t.tap(find.byKey(
          const ValueKey('settingsGame:app:penguinhotel_win64_shipping')));
      await t.pump();
    }

    testWidgets('offers a choice, and nothing to clear until one is made',
        (t) async {
      await openGame(t, AppSettings());

      expect(
          find.byKey(const ValueKey('chooseGameIconButton')), findsOneWidget);
      expect(find.byKey(const ValueKey('clearGameIconButton')), findsNothing);
      expect(find.textContaining('From the game, when Rewind can find one'),
          findsOneWidget);
    });

    testWidgets('a chosen icon can be cleared, and says it is yours',
        (t) async {
      final settings = AppSettings()
        ..setConfig(GameConfig(
          gameId: 'app:penguinhotel_win64_shipping',
          iconPath: '/tmp/penguin.png',
          iconIsUserChosen: true,
        ));
      await openGame(t, settings);

      expect(find.text('Your picture'), findsOneWidget);
      expect(
          t
              .widget<GameTileAvatar>(
                  find.byKey(const ValueKey('gameIconPreview')))
              .iconPath,
          '/tmp/penguin.png');

      await t.tap(find.byKey(const ValueKey('clearGameIconButton')));
      await t.pump();

      final cfg = settings.allConfigs
          .firstWhere((c) => c.gameId == 'app:penguinhotel_win64_shipping');
      expect(cfg.iconPath, isNull);
      expect(cfg.iconIsUserChosen, isFalse);
      expect(find.byKey(const ValueKey('clearGameIconButton')), findsNothing);
    });

    // Clear only undoes a USER pick: clearing a resolved icon would be
    // meaningless, since the next resolution puts it straight back.
    testWidgets('a resolved icon shows no Clear button', (t) async {
      final settings = AppSettings()
        ..setConfig(GameConfig(
          gameId: 'app:penguinhotel_win64_shipping',
          iconPath: '/tmp/resolved.icns',
        ));
      await openGame(t, settings);

      expect(find.byKey(const ValueKey('clearGameIconButton')), findsNothing);
    });
  });
}
