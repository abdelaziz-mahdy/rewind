import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/clip/clip.dart';
import 'package:rewind/src/clip/clip_library.dart';
import 'package:rewind/src/clip/storage_manager.dart';
import 'package:rewind/src/coordinator/clip_coordinator.dart';
import 'package:rewind/src/events/game_event.dart';
import 'package:rewind/src/events/game_registry.dart';
import 'package:rewind/src/games/steam_icon_resolver.dart';
import 'package:rewind/src/obs/app_info.dart';
import 'package:rewind/src/settings/app_settings.dart';
import 'package:rewind/src/settings/game_config.dart';
import 'package:rewind/src/ui/shell.dart';
import 'package:rewind/src/ui/theme.dart';
import 'package:rewind/src/ui/widgets/session_card.dart';
import 'package:rewind/src/ui/widgets/nav_rail.dart';
import '../fakes/fake_capture_engine.dart';

Widget _app(Widget child) => MaterialApp(theme: rewindTheme(), home: child);

/// The League game hub's content (integration card, auto-clip switch, event
/// matrix, clip list) is tall enough that the default test viewport leaves
/// its clip list outside the lazy list's build extent — see
/// `game_hub_screen_test.dart`'s identical helper for the full explanation.
Future<void> _pumpTall(WidgetTester t, Widget child) async {
  t.view.physicalSize = const Size(1200, 4000);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(child);
}

void main() {
  late Directory tmp;
  late ClipLibrary library;
  late ClipCoordinator coordinator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('rewind_shell');
    library = ClipLibrary(clipsDir: tmp);
    coordinator = ClipCoordinator(
      registry: GameRegistry(sources: []),
      library: library,
      storage: StorageManager(library),
      settings: AppSettings(),
      outDir: tmp.path,
      engine: FakeCaptureEngine(),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Shell shell({
    String? error,
    ValueNotifier<bool>? bufferActive,
    VoidCallback? onOpenClipsFolder,
    List<AppInfo> capturableApps = const [],
    Future<void> Function(AppSettings)? onSettingsChanged,
    void Function(String bundleId)? onSetCaptureApp,
    List<AppInfo> Function()? listApps,
    SteamIconResolver? steamResolver,
    ValueNotifier<String?>? updateAvailable,
  }) =>
      Shell(
        coordinator: coordinator,
        library: library,
        captureError: error,
        // Idle by default: an un-paused buffer keeps the recorder cluster's
        // pulsing dot ticking forever, which would hang `pumpAndSettle`
        // (matches recorder_cluster_test.dart's own note on the same
        // widget).
        bufferActive: bufferActive ?? ValueNotifier<bool>(false),
        hotkeyLabel: 'Alt+F10',
        capturableApps: capturableApps,
        onSettingsChanged: onSettingsChanged ?? (_) async {},
        onOpenClipsFolder: onOpenClipsFolder ?? () {},
        onSetCaptureApp: onSetCaptureApp,
        listApps: listApps,
        steamResolver: steamResolver,
        updateAvailable: updateAvailable,
      );

  // A minimal on-disk Steam layout for one game; returns its steamapps dir.
  Directory fakeSteamGame(String appId, String name, String installDir) {
    final root = Directory('${tmp.path}/steamhome')..createSync();
    final steamapps = Directory('${root.path}/steamapps')
      ..createSync(recursive: true);
    File('${steamapps.path}/appmanifest_$appId.acf').writeAsStringSync(
        '"AppState"{"appid" "$appId" "name" "$name" "installdir" "$installDir"}');
    final lc = Directory('${root.path}/appcache/librarycache/$appId')
      ..createSync(recursive: true);
    File('${lc.path}/icon.jpg').writeAsBytesSync(const [1, 2, 3, 4]);
    return steamapps;
  }

  Clip clip(String path, String gameId, GameEventKind event, DateTime createdAt,
          {int sizeBytes = 1024}) =>
      Clip(
          path: '${tmp.path}/$path.mp4',
          gameId: gameId,
          event: event,
          createdAt: createdAt,
          sizeBytes: sizeBytes);

  Finder navItem(String id) => find.byKey(ValueKey('navItem:$id'));
  Finder navGame(String gameId) => find.byKey(ValueKey('navGame:$gameId'));

  // The event-kind filter chips can show the same uppercase badge text as a
  // clip tile (e.g. a "PENTA KILL" chip alongside a clip's "PENTA KILL"
  // badge) — scope badge assertions to the list itself to avoid ambiguity.
  Finder inList(Finder f) =>
      find.descendant(of: find.byKey(const ValueKey('clipsList')), matching: f);

  testWidgets('defaults to the All Clips destination showing the empty state',
      (t) async {
    await t.pumpWidget(_app(shell()));
    // The first-run state teaches the buffer rather than describing it.
    expect(find.textContaining('Rewind is already rolling'), findsOneWidget);
    expect(find.textContaining('Alt+F10'), findsWidgets);
    expect(find.text('All clips'), findsNothing); // empty state, no header
  });

  // macOS's "Reduce motion" arrives as MediaQuery.disableAnimations. Flutter
  // honours it for its own route transitions but not for an AnimatedSwitcher
  // we built ourselves — and this one fades AND slides the whole content
  // area, the largest movement the app makes.
  testWidgets('reduce-motion swaps destinations with no transition', (t) async {
    Widget wrap({required bool reduce}) => MediaQuery(
          data: MediaQueryData(
            size: const Size(1400, 900),
            disableAnimations: reduce,
          ),
          child: _app(shell()),
        );

    await t.pumpWidget(wrap(reduce: true));
    final switcher =
        t.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher).first);
    expect(switcher.duration, Duration.zero);

    await t.pumpWidget(wrap(reduce: false));
    expect(
      t.widget<AnimatedSwitcher>(find.byType(AnimatedSwitcher).first).duration,
      isNot(Duration.zero),
    );
  });

  testWidgets('capture error reads UNAVAILABLE on the recorder chip',
      (t) async {
    // The chip prints its state only on the EXPANDED rail; below
    // navRailCompactBelow it collapses to the ring alone.
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(_app(shell(error: 'libobs init failed')));
    expect(find.text('ARMED'), findsNothing);
    expect(find.text('UNAVAILABLE'), findsOneWidget);
  });

  testWidgets('pausing the buffer flips the chip from ARMED to PAUSED',
      (t) async {
    // The chip prints its state only on the EXPANDED rail; below
    // navRailCompactBelow it collapses to the ring alone.
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final active = ValueNotifier<bool>(true);
    await t.pumpWidget(_app(shell(bufferActive: active)));
    expect(find.text('ARMED'), findsOneWidget);
    active.value = false;
    await t.pump();
    expect(find.text('ARMED'), findsNothing);
    expect(find.text('PAUSED'), findsOneWidget);
  });

  testWidgets('the recorder stays visible on the Settings destination',
      (t) async {
    // Settings takes over the whole window, and used to take the recorder
    // with it: opening Settings mid-match hid the REC state entirely until
    // the user navigated back. That is the one screen most likely to be
    // opened DURING a game. It keeps its own sidebar and no rail — the
    // recorder chip is handed to that sidebar instead.
    await t.pumpWidget(_app(shell()));
    expect(find.byKey(const ValueKey('recorderButton')), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('navItem:settings')));
    await t.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const ValueKey('settingsScreen')), findsOneWidget);
    expect(find.byKey(const ValueKey('navRail')), findsNothing);
    expect(find.byKey(const ValueKey('recorderButton')), findsOneWidget);
  });

  testWidgets('capture error shows banner and disables Save', (t) async {
    await t.pumpWidget(_app(shell(error: 'libobs init failed')));
    expect(find.textContaining('libobs init failed'), findsOneWidget);
    // Save lives in the recorder popover now (see RecorderButton's doc).
    await t.tap(find.byKey(const ValueKey('recorderButton')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final btn =
        t.widget<FilledButton>(find.byKey(const ValueKey('deckSaveClip')));
    expect(btn.onPressed, isNull);
  });

  group('permission banner button', () {
    // Migrated from the old status_strip_test.dart: the permission banner
    // (`_ErrorBanner`) moved from the deck to the top of the content area
    // (see shell.dart), but its "coach the user to System Settings" button
    // is unchanged.
    testWidgets('present for a permission-related capture error', (t) async {
      await t
          .pumpWidget(_app(shell(error: 'Screen recording permission denied')));
      expect(
        find.text('Open Screen Recording Settings'),
        Platform.isMacOS ? findsOneWidget : findsNothing,
      );
    });

    testWidgets('absent for a non-permission capture error', (t) async {
      await t.pumpWidget(_app(shell(error: 'libobs init failed')));
      expect(find.text('Open Screen Recording Settings'), findsNothing);
    });
  });

  testWidgets('a save error shows a SnackBar with the message', (t) async {
    await t.pumpWidget(_app(shell()));
    coordinator.lastSaveError.value = 'disk full';
    await t.pump(); // schedule the SnackBar
    await t.pump(); // let it animate in
    expect(find.text("Couldn't save that clip."), findsOneWidget);
  });

  testWidgets('a paused-buffer notice reads as an explanation, not a failure',
      (t) async {
    await t.pumpWidget(_app(shell()));
    coordinator.lastSaveNotice.value =
        'Nothing to clip yet — Rewind only records while a game is running.';
    await t.pump();
    await t.pump();

    expect(find.byKey(const ValueKey('saveNoticeToast')), findsOneWidget);
    expect(find.textContaining('Nothing to clip yet'), findsOneWidget);
    // The red "Couldn't save clip: ..." wording belongs to real failures.
    expect(find.text("Couldn't save that clip."), findsNothing);
  });

  testWidgets('the notice offers turning "only record while playing" off',
      (t) async {
    await t.pumpWidget(_app(shell()));
    expect(coordinator.settings.captureOnlyInGame, isTrue,
        reason: 'the setting that causes the notice must start on');

    coordinator.lastSaveNotice.value = 'Nothing to clip yet.';
    await t.pump(); // schedule the SnackBar
    // Bounded pump, not pumpAndSettle: the SnackBar animates in, and tapping
    // mid-animation misses the button (it is still fading through an
    // AnimatedOpacity that does not hit test).
    await t.pump(const Duration(milliseconds: 500));

    await t.tap(find.text('Always record'));
    await t.pump();
    expect(coordinator.settings.captureOnlyInGame, isFalse,
        reason: 'the toast must fix the cause, not just describe it');
  });

  testWidgets('a second identical failure shows the SnackBar again', (t) async {
    await t.pumpWidget(_app(shell()));

    coordinator.lastSaveError.value = 'disk full';
    await t.pump();
    await t.pump();
    expect(find.text("Couldn't save that clip."), findsOneWidget);

    // Let the first SnackBar fully dismiss, then repeat the exact failure the
    // way ClipCoordinator._reportSaveError does — null, then the same
    // message — since a plain re-set of an equal value is a no-op on
    // ValueNotifier and would never reach the listener.
    await t.pump(const Duration(seconds: 5));
    coordinator.lastSaveError.value = null;
    coordinator.lastSaveError.value = 'disk full';
    await t.pump();
    await t.pump();
    expect(find.text("Couldn't save that clip."), findsOneWidget);
  });

  testWidgets(
      'a save error still shows its SnackBar while on a non-All-Clips '
      'destination — the listener lives in the Shell, not the old '
      'per-screen HomeScreen', (t) async {
    await t.pumpWidget(_app(shell()));
    await t.tap(navItem('settings'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));

    coordinator.lastSaveError.value = 'disk full';
    await t.pump();
    await t.pump();
    expect(find.text("Couldn't save that clip."), findsOneWidget);
  });

  testWidgets('the Logs rail item opens the custom Logs screen', (t) async {
    await t.pumpWidget(_app(shell()));
    await t.tap(navItem('logs'));
    await t.pumpAndSettle();
    // Rewind's own logs viewer (its AppBar title), not the third-party
    // TalkerScreen.
    expect(find.widgetWithText(AppBar, 'Logs'), findsOneWidget);
  });

  testWidgets('rendering the shell does not pre-seed a game config', (t) async {
    // Merely showing "Buffering · N s" must not insert a 'desktop' (or any
    // other) row into settings — that would leak into Settings' per-game
    // section before a game has ever actually been configured.
    await t.pumpWidget(_app(shell()));
    expect(coordinator.settings.allConfigs, isEmpty);
  });

  group('rail', () {
    testWidgets('lists directory entries with clip counts', (t) async {
      // Labels and counts only exist on the EXPANDED rail; below
      // navRailCompactBelow it collapses to icons (see NavRail.compact).
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      coordinator.settings.setConfig(GameConfig(gameId: 'app:cs2'));
      library.add(
          clip('a', 'app:cs2', GameEventKind.manual, DateTime(2026, 7, 1)));
      library.add(
          clip('b', 'app:cs2', GameEventKind.manual, DateTime(2026, 7, 2)));
      library.add(
          clip('c', 'desktop', GameEventKind.manual, DateTime(2026, 7, 3)));
      await t.pumpWidget(_app(shell()));

      expect(navGame('app:cs2'), findsOneWidget);
      expect(
          find.descendant(
              of: navGame('app:cs2'), matching: find.text('Counter-Strike 2')),
          findsOneWidget);
      expect(find.descendant(of: navGame('app:cs2'), matching: find.text('2')),
          findsOneWidget);
      expect(navGame('desktop'), findsOneWidget);
      expect(find.descendant(of: navGame('desktop'), matching: find.text('1')),
          findsOneWidget);
    });

    testWidgets('selecting a game filters the content to that game', (t) async {
      library.add(
          clip('a', 'desktop', GameEventKind.manual, DateTime(2026, 7, 1)));
      library.add(clip('b', 'league_of_legends', GameEventKind.pentaKill,
          DateTime(2026, 7, 2)));
      await _pumpTall(t, _app(shell()));

      // All Clips (the default destination) shows a session card per game.
      expect(inList(find.byType(SessionCard)), findsNWidgets(2));

      await t.tap(navGame('league_of_legends'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.text('League of Legends'), findsWidgets);
      // The hub scopes to one game: League's single session card remains,
      // the desktop one is filtered out entirely.
      expect(inList(find.byType(SessionCard)), findsOneWidget);
      expect(inList(find.text('1 clip')), findsOneWidget);
    });

    testWidgets('All Clips destination shows every game\'s clips', (t) async {
      library.add(
          clip('a', 'desktop', GameEventKind.manual, DateTime(2026, 7, 1)));
      library.add(clip('b', 'league_of_legends', GameEventKind.pentaKill,
          DateTime(2026, 7, 2)));
      await t.pumpWidget(_app(shell()));

      // Switch away to a game, then back to All Clips, to prove the
      // destination genuinely restores the full library rather than staying
      // filtered.
      await t.tap(navGame('league_of_legends'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      await t.tap(navItem('allClips'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(inList(find.byType(SessionCard)), findsNWidgets(2));
    });

    testWidgets('the Settings destination renders the embedded SettingsScreen',
        (t) async {
      await t.pumpWidget(_app(shell()));
      expect(find.text('Instant replay'), findsNothing);

      await t.tap(navItem('settings'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      // Capture is the default page; Hotkeys is reachable alongside it in
      // the sidebar (only the selected page's content is built at a time).
      expect(find.text('Instant replay'), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsTab:Hotkey')), findsOneWidget);
    });

    testWidgets(
        'Settings is full-page: it replaces the rail entirely, and the '
        'close button returns to whatever destination was showing before',
        (t) async {
      await t.pumpWidget(_app(shell()));
      expect(find.byType(NavRail), findsOneWidget);

      await t.tap(navItem('settings'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.byType(NavRail), findsNothing);

      await t.tap(find.byKey(const ValueKey('settingsCloseButton')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.byType(NavRail), findsOneWidget);
      // Back on All Clips (the default destination, and the one showing
      // right before Settings was opened here).
      expect(find.text('Instant replay'), findsNothing);
    });

    testWidgets(
        'the close button returns to the game hub that was showing before '
        'Settings was opened, not always All Clips', (t) async {
      library.add(clip('a', 'league_of_legends', GameEventKind.pentaKill,
          DateTime(2026, 7, 2)));
      await t.pumpWidget(_app(shell()));

      await t.tap(navGame('league_of_legends'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('gameHubScreen:league_of_legends')),
          findsOneWidget);

      await t.tap(navItem('settings'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(find.byType(NavRail), findsNothing);

      await t.tap(find.byKey(const ValueKey('settingsCloseButton')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('gameHubScreen:league_of_legends')),
          findsOneWidget);
    });

    testWidgets(
        "tapping the hub's capture summary card opens Settings directly on "
        "that game's MY GAMES page, and the close button returns to the hub",
        (t) async {
      library.add(clip('a', 'league_of_legends', GameEventKind.pentaKill,
          DateTime(2026, 7, 2)));
      await _pumpTall(t, _app(shell()));

      await t.tap(navGame('league_of_legends'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const ValueKey('gameHubScreen:league_of_legends')),
          findsOneWidget);

      await t.tap(find.byKey(const ValueKey('captureSummaryCard')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      // Settings is full-page (the rail is gone), landed directly on
      // League's MY GAMES page — its description line only ever renders on
      // a per-game page, never the GENERAL Capture page.
      expect(find.byType(NavRail), findsNothing);
      expect(find.textContaining('Overrides for this game'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('settingsCloseButton')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const ValueKey('gameHubScreen:league_of_legends')),
          findsOneWidget);
    });

    testWidgets('a newer version adds a rail row; none adds nothing',
        (t) async {
      // Wide enough for the full rail: the compact one shows icons only.
      t.view.physicalSize = const Size(1400, 900);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final update = ValueNotifier<String?>(null);
      await t.pumpWidget(_app(shell(updateAvailable: update)));
      expect(navItem('update'), findsNothing);

      update.value = '9.9.9';
      await t.pump();
      expect(find.text('Get Rewind 9.9.9'), findsOneWidget);

      await t.tap(navItem('settings'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.byKey(const ValueKey('settingsTab:About')));
      await t.pump();
      expect(find.byKey(const ValueKey('getUpdateButton')), findsOneWidget);
    });

    testWidgets('the Supported Games screen renders for + Add game', (t) async {
      await t.pumpWidget(_app(shell()));
      await t.tap(navItem('addGame'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(find.text('Supported games'), findsOneWidget);
    });
  });

  group('detected game banner', () {
    Finder banner(String gameId) =>
        find.byKey(ValueKey('detectedGameBanner:$gameId'));

    testWidgets(
        'appears for a catalog game detected running with no GameConfig yet',
        (t) async {
      coordinator.activeGameIds.value = {'app:cs2'};
      await t.pumpWidget(_app(shell()));

      expect(banner('app:cs2'), findsOneWidget);
      expect(
          find.textContaining('Counter-Strike 2 is running'), findsOneWidget);
    });

    testWidgets('absent once the game already has a GameConfig', (t) async {
      coordinator.settings.setConfig(GameConfig(gameId: 'app:cs2'));
      coordinator.activeGameIds.value = {'app:cs2'};
      await t.pumpWidget(_app(shell()));

      expect(banner('app:cs2'), findsNothing);
    });

    testWidgets('absent when no catalog game is running', (t) async {
      await t.pumpWidget(_app(shell()));
      expect(find.textContaining(' is running'), findsNothing);
    });

    testWidgets(
        'Record configures the game, sets the matching capture app, and '
        'opens its hub', (t) async {
      final settingsCalls = <AppSettings>[];
      String? capturedBundleId;
      coordinator.activeGameIds.value = {'app:cs2'};
      await t.pumpWidget(_app(shell(
        capturableApps: const [
          AppInfo(bundleId: 'com.valve.cs2', name: 'Counter-Strike 2', pid: 7),
        ],
        onSettingsChanged: (s) async => settingsCalls.add(s),
        onSetCaptureApp: (bundleId) => capturedBundleId = bundleId,
      )));

      await t
          .tap(find.byKey(const ValueKey('detectedGameBannerRecord:app:cs2')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(coordinator.settings.allConfigs.any((c) => c.gameId == 'app:cs2'),
          isTrue);
      expect(settingsCalls, isNotEmpty);
      expect(capturedBundleId, 'com.valve.cs2');
      expect(
          find.byKey(const ValueKey('gameHubScreen:app:cs2')), findsOneWidget);
    });

    testWidgets(
        'Record does not touch the capture app when nothing currently '
        'running matches the game', (t) async {
      String? capturedBundleId;
      coordinator.activeGameIds.value = {'app:cs2'};
      await t.pumpWidget(_app(shell(
        onSetCaptureApp: (bundleId) => capturedBundleId = bundleId,
      )));

      await t
          .tap(find.byKey(const ValueKey('detectedGameBannerRecord:app:cs2')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));

      expect(capturedBundleId, isNull);
      expect(coordinator.settings.allConfigs.any((c) => c.gameId == 'app:cs2'),
          isTrue);
    });

    testWidgets('dismiss hides the banner for that game only', (t) async {
      coordinator.activeGameIds.value = {'app:cs2', 'app:dota2'};
      await t.pumpWidget(_app(shell()));

      await t
          .tap(find.byKey(const ValueKey('detectedGameBannerDismiss:app:cs2')));
      await t.pump();

      expect(banner('app:cs2'), findsNothing);
      expect(banner('app:dota2'), findsOneWidget);
    });

    testWidgets(
        'appears for a running Steam game that Steam confirms, with its real '
        'name', (t) async {
      final steamapps = fakeSteamGame('3241660', 'R.E.P.O.', 'REPO');
      await _pumpTall(
          t,
          _app(shell(
            listApps: () => const [AppInfo(bundleId: '', name: 'REPO', pid: 1)],
            steamResolver: SteamIconResolver(
              cacheDir: Directory('${tmp.path}/icons'),
              steamappsRoots: () => [steamapps],
            ),
          )));

      expect(banner('app:repo'), findsOneWidget);
      expect(find.textContaining('R.E.P.O. is running'), findsOneWidget);
    });

    testWidgets('does NOT appear for a running non-game (no Steam manifest)',
        (t) async {
      final steamapps = fakeSteamGame('3241660', 'R.E.P.O.', 'REPO');
      await _pumpTall(
          t,
          _app(shell(
            // explorer.exe is bundle-less like a Wine game but has no Steam
            // manifest — the old "bundle-less = a game" guess would have
            // suggested it; Steam confirmation must not.
            listApps: () =>
                const [AppInfo(bundleId: '', name: 'explorer', pid: 2)],
            steamResolver: SteamIconResolver(
              cacheDir: Directory('${tmp.path}/icons'),
              steamappsRoots: () => [steamapps],
            ),
          )));

      expect(find.textContaining(' is running'), findsNothing);
    });

    testWidgets('Steam banner Record learns the game and opens its hub',
        (t) async {
      final steamapps = fakeSteamGame('3241660', 'R.E.P.O.', 'REPO');
      final settingsCalls = <AppSettings>[];
      await _pumpTall(
          t,
          _app(shell(
            listApps: () => const [AppInfo(bundleId: '', name: 'REPO', pid: 1)],
            steamResolver: SteamIconResolver(
              cacheDir: Directory('${tmp.path}/icons'),
              steamappsRoots: () => [steamapps],
            ),
            onSettingsChanged: (s) async => settingsCalls.add(s),
          )));

      await t
          .tap(find.byKey(const ValueKey('detectedGameBannerRecord:app:repo')));
      await t.pump();

      expect(settingsCalls, isNotEmpty);
      final cfg = coordinator.settings.configFor('app:repo');
      expect(cfg.processMatch, 'REPO');
      expect(cfg.displayName, 'R.E.P.O.');
      expect(cfg.iconPath, isNotNull);
      expect(navGame('app:repo'), findsOneWidget);
    });
  });
}
