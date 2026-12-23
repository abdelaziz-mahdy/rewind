import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/clip/clip.dart';
import 'package:rewind/src/clip/clip_library.dart';
import 'package:rewind/src/clip/match_stats.dart';
import 'package:rewind/src/clip/storage_manager.dart';
import 'package:rewind/src/coordinator/clip_coordinator.dart';
import 'package:rewind/src/events/game_event.dart';
import 'package:rewind/src/events/game_registry.dart';
import 'package:rewind/src/events/process_watcher_source.dart';
import 'package:rewind/src/obs/app_info.dart';
import 'package:rewind/src/settings/app_settings.dart';
import 'package:rewind/src/settings/game_config.dart';
import 'fakes/fake_capture_engine.dart';
import 'fakes/fake_clip_sounds.dart';
import 'fakes/fake_game_source.dart';
import 'fakes/fake_process_lister.dart';

void main() {
  late Directory tmp;
  late FakeCaptureEngine engine;
  late FakeGameSource league;
  // The League CLIENT catalog entry's stand-in: same shape as the real
  // `app:league_of_legends` ProcessWatcherSource built by source_builder.dart
  // (countsAsPlaying: false) — used by the playingGameIds group below to
  // prove a client-only activation never resumes the buffer.
  late FakeGameSource leagueClient;
  // Matches FakeCaptureEngine's "Stub App One" (bundleId com.rewind.stub.one)
  // — used by the auto-switch-capture tests below.
  late FakeProcessLister gameLister;
  late ProcessWatcherSource game;
  // A source whose processMatch matches no entry in
  // FakeCaptureEngine.apps — used by the "no matching window yet" test.
  late FakeProcessLister noMatchLister;
  late ProcessWatcherSource noMatchGame;
  late GameRegistry registry;
  late ClipLibrary library;
  late AppSettings settings;
  late ClipCoordinator coordinator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('rewind_test');
    engine = FakeCaptureEngine();
    league = FakeGameSource('league_of_legends', 'League of Legends');
    leagueClient = FakeGameSource(
        'app:league_of_legends', 'League of Legends (Client)', false);
    gameLister = FakeProcessLister();
    game = ProcessWatcherSource(
      gameId: 'app:stub_game',
      displayName: 'Stub Game',
      processMatch: 'stub.one',
      lister: gameLister,
    );
    noMatchLister = FakeProcessLister();
    noMatchGame = ProcessWatcherSource(
      gameId: 'app:no_match_game',
      displayName: 'No Match Game',
      processMatch: 'totally-unmatched-app',
      lister: noMatchLister,
    );
    registry = GameRegistry(sources: [league, leagueClient, game, noMatchGame]);
    library = ClipLibrary(clipsDir: tmp);
    settings = AppSettings();
    coordinator = ClipCoordinator(
      registry: registry,
      library: library,
      storage: StorageManager(library),
      settings: settings,
      outDir: tmp.path,
      engine: engine,
      // Real-time knobs shrunk so tests exercise the burst debounce and the
      // file-completeness settle without real-world waits.
      burstQuiet: const Duration(milliseconds: 60),
      fileSettleInterval: const Duration(milliseconds: 5),
      // Zero: the legacy tests below fire genuinely sequential manual saves
      // (two presses = two clips). Coalescing has its own group, with a
      // coordinator that keeps a real window.
      manualCoalesceWindow: Duration.zero,
    )..start(supervise: false); // subscribes to streams, no periodic timer
    // Auto-switch's retry loop (Task 15) uses a real Timer at the default
    // 2 s interval; a "no match" activation (e.g. noMatchGame below) would
    // otherwise leave one ticking after the test completes. dispose()
    // cancels it.
    addTearDown(coordinator.dispose);
  });

  /// Waits out the burst debounce (60 ms) plus save + file-settle latency
  /// after emitting events. Generous margin — these are real wall-clock
  /// timers, so a tight bound flakes under load.
  Future<void> settleBurst() async =>
      Future<void>.delayed(const Duration(milliseconds: 400));

  tearDown(() {
    // On Windows a lingering file handle (mux writer / in-flight settle read)
    // can make deleteSync throw errno 32 ("in use"); the OS reclaims the temp
    // dir regardless, so don't let cleanup flake the test.
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // best-effort cleanup
    }
  });

  test('hotkey with no active game saves a desktop/manual clip', () async {
    await coordinator.onHotkey();
    expect(library.all, hasLength(1));
    expect(library.all.single.gameId, 'desktop');
    expect(library.all.single.event, GameEventKind.manual);
    expect(File(library.all.single.path).existsSync(), isTrue);
  });

  test('game activation applies per-game buffer length', () async {
    settings
        .setConfig(GameConfig(gameId: 'league_of_legends', bufferSeconds: 60));
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero); // let activity stream deliver
    expect(engine.lastBufferSeconds, 60);
    expect(coordinator.activeGame.value, 'league_of_legends');
  });

  test('deactivation restores default buffer and clears active game', () async {
    settings
        .setConfig(GameConfig(gameId: 'league_of_legends', bufferSeconds: 60));
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);
    expect(coordinator.activeGame.value, 'league_of_legends');

    league.running = false;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);
    expect(engine.lastBufferSeconds, settings.defaultBufferSeconds);
    expect(coordinator.activeGame.value, isNull);
  });

  test('enabled event auto-saves a clip tagged with the event kind', () async {
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);

    // _save() does async file-size work after the event is received, so wait
    // for the library to actually record the clip rather than a fixed delay.
    final saved = Completer<void>();
    library.addListener(() {
      if (!saved.isCompleted) saved.complete();
    });
    league.emit(GameEventKind.kill);
    await saved.future;

    // library.addListener fires on add(), which happens *before*
    // library.save() finishes writing clips.json.tmp. Without waiting for
    // that write to land, tearDown's directory delete below can race it and
    // throw a PathNotFoundException from inside _save's try block (harmless
    // — caught and logged — but noisy and nondeterministic under `flutter
    // test`'s parallel isolates). Poll with a bound so a genuine regression
    // still fails fast instead of hanging.
    final clipsJson = File('${tmp.path}/clips.json');
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (!clipsJson.existsSync() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }

    expect(library.all, hasLength(1));
    expect(library.all.single.gameId, 'league_of_legends');
    expect(library.all.single.event, GameEventKind.kill);
  });

  group('achievement events (Steam)', () {
    test(
        'an achievement event for a NEVER-configured gameId still auto-clips '
        '— GameConfig\'s default enabledEvents covers it with no '
        'coordinator special-case', () async {
      final steamSource = FakeGameSource('steam:730', 'Counter-Strike 2')
        ..running = true;
      final steamRegistry = GameRegistry(sources: [steamSource]);
      final steamCoordinator = ClipCoordinator(
        registry: steamRegistry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        burstQuiet: const Duration(milliseconds: 60),
      )..start(supervise: false);
      addTearDown(steamCoordinator.dispose);

      steamSource.running = true;
      await steamRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);

      final saved = Completer<void>();
      library.addListener(() {
        if (!saved.isCompleted) saved.complete();
      });
      steamSource.emitEvent(GameEvent(
        gameId: 'steam:730',
        kind: GameEventKind.achievement,
        meta: const {'label': 'Winner Winner', 'appId': 730},
      ));
      await saved.future;

      expect(library.all, hasLength(1));
      expect(library.all.single.gameId, 'steam:730');
      expect(library.all.single.event, GameEventKind.achievement);
    });

    test(
        'the achievement\'s label (GameEvent.meta[\'label\']) threads '
        'through onto Clip.eventLabel', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      final saved = Completer<void>();
      library.addListener(() {
        if (!saved.isCompleted) saved.complete();
      });
      league.emitEvent(GameEvent(
        gameId: 'league_of_legends',
        kind: GameEventKind.achievement,
        meta: const {'label': 'Speed Run Master', 'appId': 1},
      ));
      await saved.future;

      expect(library.all.single.eventLabel, 'Speed Run Master');
    });

    test('a non-achievement clip carries no eventLabel', () async {
      await coordinator.onHotkey();
      expect(library.all.single.eventLabel, isNull);
    });
  });

  test('disabled event kind does not save', () async {
    settings.setConfig(GameConfig(
      gameId: 'league_of_legends',
      enabledEvents: {GameEventKind.manual},
    ));
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);

    league.emit(GameEventKind.kill);
    await Future<void>.delayed(Duration.zero);

    expect(library.all, isEmpty);
  });

  test('autoClip=false suppresses event saves but hotkey still works',
      () async {
    settings
        .setConfig(GameConfig(gameId: 'league_of_legends', autoClip: false));
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);

    league.emit(GameEventKind.kill);
    await Future<void>.delayed(Duration.zero);
    expect(library.all, isEmpty);

    await coordinator.onHotkey();
    expect(library.all, hasLength(1));
    expect(library.all.single.gameId, 'league_of_legends');
    expect(library.all.single.event, GameEventKind.manual);
  });

  test('a manual save notifies lastManualSave with the indexed clip', () async {
    expect(coordinator.lastManualSave.value, isNull);
    await coordinator.onHotkey();
    expect(coordinator.lastManualSave.value, isNotNull);
    expect(coordinator.lastManualSave.value!.event, GameEventKind.manual);
  });

  test('an event save does NOT notify lastManualSave — no toast spam mid-game',
      () async {
    league.running = true;
    await registry.tickNow();
    await Future<void>.delayed(Duration.zero);

    final saved = Completer<void>();
    library.addListener(() {
      if (!saved.isCompleted) saved.complete();
    });
    league.emit(GameEventKind.kill);
    await saved.future;

    expect(library.all, hasLength(1));
    expect(coordinator.lastManualSave.value, isNull);
  });

  test('failed save adds nothing to the library', () async {
    engine.failSave = true;
    await coordinator.onHotkey();
    expect(library.all, isEmpty);
  });

  test('failed save surfaces the engine error via lastSaveError', () async {
    engine.failSave = true;
    await coordinator.onHotkey();
    expect(coordinator.lastSaveError.value, contains('fake save failure'));
  });

  test('a save after a failure clears lastSaveError', () async {
    engine.failSave = true;
    await coordinator.onHotkey();
    expect(coordinator.lastSaveError.value, isNotNull);

    engine.failSave = false;
    await coordinator.onHotkey();
    expect(coordinator.lastSaveError.value, isNull);
  });

  test('two consecutive identical failures both notify listeners', () async {
    // ValueNotifier dedups equal values, so without the coordinator's
    // null-then-set trick, a second failure with the same message would
    // never notify — no second SnackBar, reproducing "pressed it and
    // nothing happened" for a user who keeps hitting a still-broken save.
    engine.failSave = true;
    var errorNotifications = 0;
    coordinator.lastSaveError.addListener(() {
      if (coordinator.lastSaveError.value != null) errorNotifications++;
    });

    await coordinator.onHotkey();
    await coordinator.onHotkey();

    expect(errorNotifications, 2);
  });

  group('burst debounce (no drops, no spam)', () {
    test('a burst of events becomes ONE clip labeled with the BEST event',
        () async {
      // A fight: kill, then a double, then the penta. One clip, badged
      // pentaKill — never a burst of 44 MB dumps (the 2026-07-14 incident)
      // and never a dropped follow-up kill (the old cooldown's flaw).
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      league.emit(GameEventKind.kill);
      league.emit(GameEventKind.doubleKill);
      league.emit(GameEventKind.pentaKill);
      // Nothing saves while the action is hot...
      expect(engine.calls.where((c) => c == 'save'), isEmpty);

      await settleBurst();
      expect(engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(library.all.single.event, GameEventKind.pentaKill);
      expect(library.all.single.killCount, 1);
    });

    test('a fresh event RESETS the quiet timer (clip extends with action)',
        () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      league.emit(GameEventKind.kill);
      // Keep the action alive across two would-be quiet windows.
      await Future<void>.delayed(const Duration(milliseconds: 40));
      league.emit(GameEventKind.kill);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      league.emit(GameEventKind.kill);
      expect(engine.calls.where((c) => c == 'save'), isEmpty,
          reason: 'still extending — no save mid-action');

      await settleBurst();
      expect(engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(library.all.single.killCount, 3,
          reason: 'every kill of the burst lands in the ONE clip');
    });

    test('the manual hotkey saves immediately, burst pending or not', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      int saves() => engine.calls.where((c) => c == 'save').length;

      league.emit(GameEventKind.kill);
      final before = saves();
      await coordinator.onHotkey();

      // A save landed DURING the hotkey call — that is what "immediately"
      // means here. Deliberately not "exactly one save exists by now": the
      // burst's own 60 ms timer is real wall-clock, and onHotkey does real
      // file IO, so on a slow machine the burst can legitimately flush while
      // the manual save is still writing. That raced with the assertion on
      // Windows CI and failed the suite twice; it says nothing about whether
      // the manual save waited for the burst, which is the actual claim.
      expect(saves(), greaterThan(before));

      await settleBurst(); // pending burst still flushes on its own
      expect(saves(), 2, reason: 'the manual save and the burst, once each');
    });

    test(
        'game deactivation flushes a pending burst before the buffer moves '
        'on', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      league.emit(GameEventKind.kill);
      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(library.all.single.event, GameEventKind.kill);
    });
  });

  group(
      'configurable post-event delay (production path, no burstQuiet '
      'override)', () {
    // These build a fully standalone coordinator (own registry/source/
    // engine/library/settings) rather than reusing the outer `coordinator`,
    // which always injects a fixed 60 ms `burstQuiet` test override (see
    // setUp above) — that override wins everywhere and would mask the
    // per-game/default settings path these tests exercise. Real wall-clock
    // waits, same approach as `settleBurst` above, just sized for whole
    // seconds since [GameConfig.postEventSeconds] is an int.
    ({
      ClipCoordinator coordinator,
      GameRegistry registry,
      FakeGameSource source,
      FakeCaptureEngine engine,
      ClipLibrary library,
      AppSettings settings,
    }) buildHarness() {
      final harnessTmp = Directory.systemTemp.createTempSync('rewind_delay');
      addTearDown(() {
        try {
          harnessTmp.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort cleanup, same as the outer tearDown
        }
      });
      final harnessEngine = FakeCaptureEngine();
      final harnessSource = FakeGameSource('delay_game', 'Delay Game');
      final harnessRegistry = GameRegistry(sources: [harnessSource]);
      final harnessLibrary = ClipLibrary(clipsDir: harnessTmp);
      final harnessSettings = AppSettings();
      final harnessCoordinator = ClipCoordinator(
        registry: harnessRegistry,
        library: harnessLibrary,
        storage: StorageManager(harnessLibrary),
        settings: harnessSettings,
        outDir: harnessTmp.path,
        engine: harnessEngine,
        fileSettleInterval: const Duration(milliseconds: 5),
        // burstQuiet deliberately omitted: production path, resolves via
        // settings.postEventSecondsFor(gameId).
      )..start(supervise: false);
      return (
        coordinator: harnessCoordinator,
        registry: harnessRegistry,
        source: harnessSource,
        engine: harnessEngine,
        library: harnessLibrary,
        settings: harnessSettings,
      );
    }

    test('default (5 s) quiet window: no save at 4.2 s, saved by 5.8 s',
        () async {
      final h = buildHarness();
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.emit(GameEventKind.kill);

      await Future<void>.delayed(const Duration(milliseconds: 4200));
      expect(h.engine.calls.where((c) => c == 'save'), isEmpty,
          reason: 'the 5 s default quiet window has not elapsed yet');

      await Future<void>.delayed(const Duration(milliseconds: 1600));
      expect(h.engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(h.library.all.single.event, GameEventKind.kill);
    });

    test('a per-game override (3 s) is honored instead of the 5 s default',
        () async {
      final h = buildHarness();
      h.settings
          .setConfig(GameConfig(gameId: 'delay_game', postEventSeconds: 3));
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.emit(GameEventKind.kill);

      await Future<void>.delayed(const Duration(milliseconds: 2200));
      expect(h.engine.calls.where((c) => c == 'save'), isEmpty,
          reason: 'the 3 s override has not elapsed yet');

      await Future<void>.delayed(const Duration(milliseconds: 1600));
      expect(h.engine.calls.where((c) => c == 'save'), hasLength(1));
    });

    test('a second event inside the (per-game) window restarts the timer',
        () async {
      final h = buildHarness();
      h.settings
          .setConfig(GameConfig(gameId: 'delay_game', postEventSeconds: 2));
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.emit(GameEventKind.kill);
      // Re-emit before the 2 s window would elapse — extends the burst.
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      h.source.emit(GameEventKind.kill);
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      expect(h.engine.calls.where((c) => c == 'save'), isEmpty,
          reason: 'still extending — the timer restarted on the 2nd event');

      await Future<void>.delayed(const Duration(milliseconds: 1000));
      expect(h.engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(h.library.all.single.killCount, 2,
          reason: 'both kills of the extended burst land in the ONE clip');
    });

    test(
        'the age-guard uses the dynamic (per-game) quiet value, not a '
        'hardcoded one', () async {
      // bufferSeconds=8, postEventSeconds=2, fixed margin=5s (see
      // ClipCoordinator._burstAgeMargin) => guard threshold = 1 s. A stale
      // hardcoded 8 s quiet (the OLD default) would make the threshold
      // negative and flush on the VERY FIRST event — proving this test
      // actually observes the per-game value, not a leftover constant.
      final h = buildHarness();
      h.settings.setConfig(GameConfig(
        gameId: 'delay_game',
        bufferSeconds: 8,
        postEventSeconds: 2,
      ));
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.emit(GameEventKind.kill);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(h.engine.calls.where((c) => c == 'save'), isEmpty,
          reason: 'the first event alone must not trip the age guard');

      // The burst's first event is now ~1.3 s old — past the 1 s threshold.
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      h.source.emit(GameEventKind.doubleKill);

      // The age guard flushes immediately (well before the 2 s quiet timer,
      // scheduled at ~1.3 s, would otherwise fire at ~3.3 s).
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(h.engine.calls.where((c) => c == 'save'), hasLength(1));
      expect(h.library.all.single.event, GameEventKind.doubleKill);
    });
  });

  test('successful save persists the library index', () async {
    await coordinator.onHotkey();
    expect(File('${tmp.path}/clips.json').existsSync(), isTrue);
  });

  test('a reported path with no file on disk (stub mode) is not indexed',
      () async {
    engine.writeFile = false;
    final noGrace = ClipCoordinator(
      registry: GameRegistry(sources: []),
      library: library,
      storage: StorageManager(library),
      settings: settings,
      outDir: tmp.path,
      engine: engine,
      // Zero grace: this test's missing file is deliberate, not mux lag —
      // don't spend the real-time bounded wait on it.
      indexFileGrace: Duration.zero,
    )..start(supervise: false);
    await noGrace.onHotkey();
    expect(library.all, isEmpty);
    expect(File('${tmp.path}/clips.json').existsSync(), isFalse);
  });

  test(
      'a file that lands shortly AFTER the save reports its path is still '
      'indexed (mux lag)', () async {
    // The 2026-07-14 incident: the shim reported paths before the mux
    // helper finished writing; every clip was silently dropped from the
    // library while its file appeared moments later.
    engine.writeFile = false;
    final pending = coordinator.onHotkey();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    // The file lands late, inside the grace window.
    final path = engine.lastSavedPath!;
    File(path).writeAsBytesSync(const [0, 1, 2]);
    await pending;
    expect(library.all, hasLength(1));
    expect(library.all.single.path, path);
  });

  group('onClipIndexed hook', () {
    test('fires with the newly-indexed clip after a successful save', () async {
      final indexed = <Clip>[];
      final withHook = ClipCoordinator(
        registry: registry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        onClipIndexed: (c) async => indexed.add(c),
      )..start(supervise: false);

      await withHook.onHotkey();

      expect(indexed, hasLength(1));
      expect(indexed.single, same(library.all.single));
    });

    test('does not fire when the save fails', () async {
      final indexed = <Clip>[];
      engine.failSave = true;
      final withHook = ClipCoordinator(
        registry: registry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        onClipIndexed: (c) async => indexed.add(c),
      )..start(supervise: false);

      await withHook.onHotkey();

      expect(indexed, isEmpty);
    });

    test('a null hook (the default) is simply not called', () async {
      // No onClipIndexed passed to the outer `coordinator` from setUp —
      // this just proves a save with no hook configured still succeeds.
      await coordinator.onHotkey();
      expect(library.all, hasLength(1));
    });
  });

  group('toggleRecording', () {
    test('starts with isRecording false and no start time', () {
      expect(coordinator.isRecording.value, isFalse);
      expect(coordinator.recordingStartedAt.value, isNull);
    });

    test('a full start/stop cycle adds a recording clip', () async {
      await coordinator.toggleRecording();
      expect(coordinator.isRecording.value, isTrue);
      expect(coordinator.recordingStartedAt.value, isNotNull);
      expect(engine.calls, contains('startRecording'));
      expect(library.all, isEmpty); // nothing saved until stop

      await coordinator.toggleRecording();
      expect(coordinator.isRecording.value, isFalse);
      expect(coordinator.recordingStartedAt.value, isNull);
      expect(engine.calls, contains('stopRecording'));
      expect(library.all, hasLength(1));
      expect(library.all.single.gameId, 'desktop');
      expect(library.all.single.event, GameEventKind.recording);
      expect(File(library.all.single.path).existsSync(), isTrue);
    });

    test('start attributes the recording to the active game', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      await coordinator.toggleRecording();
      await coordinator.toggleRecording();

      expect(library.all.single.gameId, 'league_of_legends');
    });

    test('failRecording surfaces an error and leaves isRecording false',
        () async {
      engine.failRecording = true;
      await coordinator.toggleRecording();
      expect(coordinator.isRecording.value, isFalse);
      expect(coordinator.lastSaveError.value, isNotNull);
      expect(library.all, isEmpty);
    });

    test('a failed stop still clears isRecording (engine-side session ended)',
        () async {
      await coordinator.toggleRecording(); // start succeeds
      expect(coordinator.isRecording.value, isTrue);

      engine.failRecording = true;
      await coordinator.toggleRecording(); // stop fails
      expect(coordinator.isRecording.value, isFalse);
      expect(coordinator.recordingStartedAt.value, isNull);
      expect(coordinator.lastSaveError.value, isNotNull);
      expect(library.all, isEmpty);
    });

    test('toggling with no capture backend (dev mode) no-ops safely', () async {
      final devCoordinator = ClipCoordinator(
        registry: GameRegistry(sources: const []),
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        // engine: null — dev mode
      )..start(supervise: false);

      await devCoordinator.toggleRecording();
      expect(devCoordinator.isRecording.value, isFalse);
      expect(library.all, isEmpty);
    });
  });

  group('full-session recording (GameConfig.recordFullSession)', () {
    Future<void> waitForClip() async {
      final done = Completer<void>();
      void listener() {
        if (library.all.isNotEmpty && !done.isCompleted) done.complete();
      }

      library.addListener(listener);
      if (library.all.isNotEmpty && !done.isCompleted) done.complete();
      await done.future.timeout(const Duration(seconds: 2));
      library.removeListener(listener);
    }

    test('records the whole session for an opted-in game, grouped with it',
        () async {
      settings.setConfig(
          GameConfig(gameId: 'league_of_legends', recordFullSession: true));

      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(engine.calls, contains('startRecording'));
      expect(coordinator.isRecording.value, isTrue);
      final sessionAt = coordinator.sessionStartedAtFor('league_of_legends');
      expect(sessionAt, isNotNull);
      expect(library.all, isEmpty); // buffer clips separate; nothing yet

      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      await waitForClip();

      expect(engine.calls, contains('stopRecording'));
      expect(coordinator.isRecording.value, isFalse);
      final vod = library.all.single;
      expect(vod.gameId, 'league_of_legends');
      expect(vod.event, GameEventKind.recording);
      // Grouped with the match it recorded.
      expect(vod.sessionAt, isNotNull);
      expect(vod.sessionAt, sessionAt);
      expect(File(vod.path).existsSync(), isTrue);
    });

    test('does NOT record when the game has not opted in', () async {
      settings.setConfig(
          GameConfig(gameId: 'league_of_legends', recordFullSession: false));
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.calls, isNot(contains('startRecording')));
      expect(coordinator.isRecording.value, isFalse);
    });

    test('does NOT record a client/launcher activation (countsAsPlaying false)',
        () async {
      settings.setConfig(
          GameConfig(gameId: 'app:league_of_legends', recordFullSession: true));
      leagueClient.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.calls, isNot(contains('startRecording')));
      expect(coordinator.isRecording.value, isFalse);
    });

    test('a manual recording in progress blocks an auto-session (one slot)',
        () async {
      settings.setConfig(
          GameConfig(gameId: 'league_of_legends', recordFullSession: true));
      await coordinator.toggleRecording(); // manual start
      expect(coordinator.isRecording.value, isTrue);
      final startCalls =
          engine.calls.where((c) => c == 'startRecording').length;

      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // No second startRecording — the manual recording owns the slot.
      expect(
          engine.calls.where((c) => c == 'startRecording').length, startCalls);
      // And the game exiting must not stop the user's manual recording.
      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.isRecording.value, isTrue);
    });
  });

  group('activeGameIds', () {
    test('starts empty', () {
      expect(coordinator.activeGameIds.value, isEmpty);
    });

    test('activation adds the game', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.activeGameIds.value, {'league_of_legends'});
    });

    test('deactivation removes the game', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.activeGameIds.value, {'league_of_legends'});

      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.activeGameIds.value, isEmpty);
    });

    test('two simultaneously-active games are both tracked (cross-game)',
        () async {
      league.running = true;
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(
        coordinator.activeGameIds.value,
        {'league_of_legends', 'app:stub_game'},
      );
    });

    test('deactivating one active game leaves the other tracked', () async {
      league.running = true;
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.activeGameIds.value, {'app:stub_game'});
    });

    test(
        'activeGame (single) still tracks only the most recent activation, '
        'independent of activeGameIds', () async {
      league.running = true;
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.activeGameIds.value, hasLength(2));
      expect(coordinator.activeGame.value, isNotNull);
    });
  });

  group('playingGameIds', () {
    test('starts empty', () {
      expect(coordinator.playingGameIds.value, isEmpty);
    });

    test(
        'a client-only activation (countsAsPlaying: false) is excluded, '
        'even though it still shows up in activeGameIds', () async {
      leagueClient.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.activeGameIds.value, {'app:league_of_legends'});
      expect(coordinator.playingGameIds.value, isEmpty);
    });

    test('a vendor (match-live) activation is included', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.playingGameIds.value, {'league_of_legends'});
    });

    test('a process-detected game is included', () async {
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.playingGameIds.value, {'app:stub_game'});
    });

    test(
        'client active + match ends: still not playing (the client alone '
        'never counted)', () async {
      leagueClient.running = true;
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.playingGameIds.value, {'league_of_legends'});
      expect(coordinator.activeGameIds.value,
          {'app:league_of_legends', 'league_of_legends'});

      // Match ends; the client (lobby/post-game) is still open.
      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.playingGameIds.value, isEmpty);
      expect(coordinator.activeGameIds.value, {'app:league_of_legends'});
    });

    test('both client and match end: playingGameIds is empty', () async {
      leagueClient.running = true;
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      leagueClient.running = false;
      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.playingGameIds.value, isEmpty);
      expect(coordinator.activeGameIds.value, isEmpty);
    });
  });

  group('manual clip attribution', () {
    // League detects as two merged ids, and `activeGame` is only whichever
    // activated LAST. When the client won that race, every manual clip taken
    // during a match was filed under the client with the client's activation
    // stamp — its own group in the library, separate from the match it came
    // from (observed live 2026-07-24).
    test('a manual save during a match belongs to the MATCH, not the client',
        () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      // The client activates after the match — the losing order.
      leagueClient.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.activeGame.value, 'app:league_of_legends');

      await coordinator.onHotkey();

      final clip = library.all.last;
      expect(clip.gameId, 'league_of_legends');
      expect(
          clip.sessionAt, coordinator.sessionStartedAtFor('league_of_legends'));
    });

    test('with only the client open, a manual save stays on the client',
        () async {
      leagueClient.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      await coordinator.onHotkey();

      expect(library.all.last.gameId, 'app:league_of_legends');
    });

    test('an unrelated running game never steals a manual save', () async {
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      leagueClient.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.activeGame.value, 'app:league_of_legends');

      await coordinator.onHotkey();

      expect(library.all.last.gameId, 'app:league_of_legends',
          reason: 'only a MERGED sibling of the active game may take over');
    });
  });

  group('session stamping (Clip.sessionAt)', () {
    test(
        'clips saved during one activation share the activation stamp; a '
        'desktop save carries none', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      await coordinator.onHotkey();
      await coordinator.onHotkey();
      expect(library.all, hasLength(2));
      final stamps = library.all.map((c) => c.sessionAt).toSet();
      expect(stamps, hasLength(1), reason: 'same match -> same stamp');
      expect(stamps.single, isNotNull);

      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      await coordinator.onHotkey(); // desktop now
      final desktopClip = library.all.firstWhere((c) => c.gameId == 'desktop');
      expect(desktopClip.sessionAt, isNull);
    });

    test('a new activation gets a fresh stamp (one session per match)',
        () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      await coordinator.onHotkey();
      final first = library.all.single.sessionAt;

      league.running = false;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      await coordinator.onHotkey();

      final second =
          library.all.firstWhere((c) => c.sessionAt != first).sessionAt;
      expect(second, isNotNull);
      expect(second, isNot(first));
    });
  });

  group('match K/D (MatchStatsStore)', () {
    test('kills and deaths during an active game accrue to its session',
        () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emit(GameEventKind.kill);
      localLeague.emit(GameEventKind.kill);
      localLeague.emit(GameEventKind.death);
      await Future<void>.delayed(Duration.zero);

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.kills, 2);
      expect(s.deaths, 1);
    });

    test('a match-end event records the win/loss outcome without clipping',
        () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      // Victory/defeat are in League's default event matrix, but a match's
      // clips shouldn't be counted here — disable auto-clip so this asserts
      // ONLY the outcome recording, independent of the clip path.
      final settings = AppSettings();
      settings
          .setConfig(GameConfig(gameId: 'league_of_legends', autoClip: false));
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emit(GameEventKind.victory);
      await Future<void>.delayed(Duration.zero);

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.result, MatchResult.win);
      expect(localLib.all, isEmpty); // no clip from a match-end event
    });

    test(
        'every routed event kind (kills, deaths, objectives, aces) is '
        'stamped for the player timeline, not just kill/death', () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emit(GameEventKind.kill);
      localLeague.emit(GameEventKind.dragonKill);
      localLeague.emit(GameEventKind.ace);
      localLeague.emit(GameEventKind.death);
      await Future<void>.delayed(Duration.zero);

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.events.map((e) => e.kind).toList(), [
        GameEventKind.kill,
        GameEventKind.dragonKill,
        GameEventKind.ace,
        GameEventKind.death,
      ]);
      // Only kill/death actually bump counts — objectives/aces are stamped
      // for the timeline but don't inflate K/D.
      expect(s.kills, 1);
      expect(s.deaths, 1);
    });

    test('a matchInfo event records champion/teams/mode, never a clip',
        () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emitEvent(GameEvent(
        gameId: 'league_of_legends',
        kind: GameEventKind.matchInfo,
        meta: const {
          'gameMode': 'Arena',
          'champion': 'Ahri',
          'allies': [
            {'championName': 'Lux', 'championKey': null, 'riotId': 'Mate#EUW'}
          ],
          'enemies': [
            {'championName': 'Zed', 'championKey': null, 'riotId': 'Foe#EUW'}
          ],
        },
      ));
      await settleBurst();

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.champion, 'Ahri');
      expect(s.gameMode, 'Arena');
      expect(s.allies,
          [const MatchPlayer(championName: 'Lux', riotId: 'Mate#EUW')]);
      expect(s.enemies,
          [const MatchPlayer(championName: 'Zed', riotId: 'Foe#EUW')]);
      expect(engine.calls.where((cc) => cc == 'save'), isEmpty);
    });

    // The restart-resume check only knows the previous match's stats were
    // moving recently — not that it's the SAME match. A League client that
    // keeps polling after a match ends can hold that record "fresh" long
    // enough for the NEXT match to be resumed onto it, which overwrites the
    // old match's champion and sums both K/Ds into one card, so the earlier
    // match disappears from the library (observed live 2026-07-24: a Singed
    // match started 19:14 was consumed by the Master Yi match at 19:37).
    ({
      ClipCoordinator coordinator,
      GameRegistry registry,
      FakeGameSource source,
      MatchStatsStore stats
    }) buildResumeHarness(
        {required String priorChampion, required DateTime priorStart}) {
      final statsStore = MatchStatsStore(dir: tmp);
      statsStore.recordMatchInfo('league_of_legends', priorStart,
          champion: priorChampion, gameMode: 'Arena');
      statsStore.recordKill('league_of_legends', priorStart);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);
      return (
        coordinator: c,
        registry: localRegistry,
        source: localLeague,
        stats: statsStore,
      );
    }

    GameEvent matchInfo(String champion, {DateTime? startedAt}) => GameEvent(
          gameId: 'league_of_legends',
          kind: GameEventKind.matchInfo,
          meta: {
            'gameMode': 'Arena',
            'champion': champion,
            if (startedAt != null)
              'matchStartedAt': startedAt.toIso8601String(),
          },
        );

    // The champion comparison below cannot separate two matches played on
    // the SAME champion back to back. League's Live Client Data API reports
    // `gameTime`, which resets every match, so the watcher can say when the
    // match actually began — that is the real identity.
    test(
        'a reported match start re-keys a resumed session even when the '
        'champion is identical', () async {
      final priorStart = DateTime.now().subtract(const Duration(minutes: 40));
      final h =
          buildResumeHarness(priorChampion: 'Singed', priorStart: priorStart);

      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(
          h.coordinator.sessionStartedAtFor('league_of_legends'), priorStart);

      // A NEW Singed match, three minutes in.
      final realStart = DateTime.now().subtract(const Duration(minutes: 3));
      h.source.emitEvent(matchInfo('Singed', startedAt: realStart));
      await settleBurst();

      expect(h.stats.statsFor('league_of_legends', priorStart)!.kills, 1,
          reason: 'the old match keeps its own scoreline');
      expect(h.coordinator.sessionStartedAtFor('league_of_legends'), realStart);
      expect(
          h.stats.statsFor('league_of_legends', realStart)!.champion, 'Singed');
    });

    test(
        'a reported match start within the identity window leaves a genuine '
        'mid-match resume alone', () async {
      final priorStart = DateTime.now().subtract(const Duration(minutes: 8));
      final h =
          buildResumeHarness(priorChampion: 'Singed', priorStart: priorStart);

      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // Same match: `gameTime` resolves its start a couple of seconds off
      // the stamp the interrupted session was keyed on.
      h.source.emitEvent(matchInfo('Singed',
          startedAt: priorStart.add(const Duration(seconds: 2))));
      await settleBurst();

      expect(
          h.coordinator.sessionStartedAtFor('league_of_legends'), priorStart);
      expect(h.stats.statsFor('league_of_legends', priorStart)!.kills, 1);
    });

    test(
        'a resumed session whose champion turns out DIFFERENT splits off a '
        'new match instead of consuming the old one', () async {
      final priorStart = DateTime.now().subtract(const Duration(minutes: 20));
      final h =
          buildResumeHarness(priorChampion: 'Singed', priorStart: priorStart);

      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(h.coordinator.sessionStartedAtFor('league_of_legends'), priorStart,
          reason: 'the prior match still looks live, so it is resumed');

      h.source.emitEvent(matchInfo('Master Yi'));
      await settleBurst();

      final prior = h.stats.statsFor('league_of_legends', priorStart)!;
      expect(prior.champion, 'Singed', reason: 'the old card must survive');
      expect(prior.kills, 1);

      final fresh = h.coordinator.sessionStartedAtFor('league_of_legends')!;
      expect(fresh, isNot(priorStart));
      expect(
          h.stats.statsFor('league_of_legends', fresh)!.champion, 'Master Yi');
    });

    test('a resumed session with the SAME champion keeps accumulating',
        () async {
      final priorStart = DateTime.now().subtract(const Duration(minutes: 20));
      final h =
          buildResumeHarness(priorChampion: 'Singed', priorStart: priorStart);

      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      h.source.emitEvent(matchInfo('Singed'));
      await settleBurst();

      expect(
          h.coordinator.sessionStartedAtFor('league_of_legends'), priorStart);
      expect(h.stats.statsFor('league_of_legends', priorStart)!.kills, 1);
    });

    test(
        'a matchInfo event with legacy bare champion-name strings still '
        'parses (defensive: real sources always send the object shape)',
        () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emitEvent(GameEvent(
        gameId: 'league_of_legends',
        kind: GameEventKind.matchInfo,
        meta: const {
          'allies': ['Lux'],
          'enemies': ['Zed']
        },
      ));
      await settleBurst();

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.allies, [const MatchPlayer(championName: 'Lux')]);
      expect(s.enemies, [const MatchPlayer(championName: 'Zed')]);
    });

    test('a statsUpdate event records the live stat line, never a clip',
        () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      final sessionStart = c.sessionStartedAtFor('league_of_legends')!;

      localLeague.emitEvent(GameEvent(
        gameId: 'league_of_legends',
        kind: GameEventKind.statsUpdate,
        meta: const {
          'assists': 4,
          'creepScore': 63,
          'wardScore': 8.0,
          'items': [
            {'itemId': 1001, 'slot': 0},
          ],
        },
      ));
      await settleBurst();

      final s = statsStore.statsFor('league_of_legends', sessionStart)!;
      expect(s.assists, 4);
      expect(s.creepScore, 63);
      expect(s.wardScore, 8.0);
      expect(s.items, [const MatchItemSlot(itemId: 1001, slot: 0)]);
      expect(engine.calls.where((cc) => cc == 'save'), isEmpty);
    });

    test(
        'app restart mid-match resumes the interrupted session instead of '
        'splitting the match into two cards', () async {
      final oldStart = DateTime.now().subtract(const Duration(minutes: 10));
      final statsStore = MatchStatsStore(dir: tmp);
      // The persisted trace of the interrupted match: started 10 min ago,
      // still being updated seconds before this (new) app instance came up.
      statsStore.recordEvent(
          'league_of_legends', oldStart, GameEventKind.kill, DateTime.now());
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(c.sessionStartedAtFor('league_of_legends'), oldStart);
    });

    test(
        'a previous match that went quiet before the resume window gets a '
        'fresh session, not a resume', () async {
      final oldStart = DateTime.now().subtract(const Duration(minutes: 30));
      final statsStore = MatchStatsStore(dir: tmp);
      statsStore.recordEvent('league_of_legends', oldStart, GameEventKind.kill,
          DateTime.now().subtract(const Duration(minutes: 10)));
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);

      final stamp = c.sessionStartedAtFor('league_of_legends')!;
      expect(stamp, isNot(oldStart));
      expect(DateTime.now().difference(stamp).inSeconds, lessThan(5));
    });

    test(
        'only the first activation after launch may resume — deactivating '
        'and re-activating starts a genuinely new session', () async {
      final oldStart = DateTime.now().subtract(const Duration(minutes: 10));
      final statsStore = MatchStatsStore(dir: tmp);
      statsStore.recordEvent(
          'league_of_legends', oldStart, GameEventKind.kill, DateTime.now());
      final localLib = ClipLibrary(clipsDir: tmp);
      final localLeague = FakeGameSource('league_of_legends', 'League');
      final localRegistry = GameRegistry(sources: [localLeague]);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: AppSettings(),
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(c.sessionStartedAtFor('league_of_legends'), oldStart);

      localLeague.running = false;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);
      localLeague.running = true;
      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // The stats store still says "updated moments ago" (the resumed
      // session's own kill), but this is a NEW match, not a restart.
      expect(c.sessionStartedAtFor('league_of_legends'), isNot(oldStart));
    });

    test('a death never triggers a clip save (not in enabledEvents)', () async {
      final statsStore = MatchStatsStore(dir: tmp);
      final c = ClipCoordinator(
        registry: registry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        matchStats: statsStore,
      )..start(supervise: false);
      addTearDown(c.dispose);

      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      league.emit(GameEventKind.death);
      await settleBurst();
      expect(engine.calls.where((cc) => cc == 'save'), isEmpty);
    });
  });

  group('kill counts on clips (Clip.killCount)', () {
    test('a buffer save counts the player kills inside its buffer window',
        () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // Three kills land (well within the default 30 s buffer window),
      // then the user saves manually.
      league.emit(GameEventKind.kill);
      league.emit(GameEventKind.kill);
      league.emit(GameEventKind.kill);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      await coordinator.onHotkey();
      final manual =
          library.all.firstWhere((c) => c.event == GameEventKind.manual);
      expect(manual.killCount, 3);
    });

    test('a manual recording counts kills across its whole session', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      await coordinator.toggleRecording(); // start
      league.emit(GameEventKind.kill);
      league.emit(GameEventKind.kill);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await coordinator.toggleRecording(); // stop + save

      final rec =
          library.all.firstWhere((c) => c.event == GameEventKind.recording);
      expect(rec.killCount, 2);
    });

    test('desktop clips with no game events carry killCount 0', () async {
      await coordinator.onHotkey();
      expect(library.all.single.killCount, 0);
    });

    test('killCount round-trips through JSON', () {
      final clip = Clip(
        path: 'x',
        gameId: 'league_of_legends',
        event: GameEventKind.kill,
        createdAt: DateTime(2026, 7, 14),
        sizeBytes: 1,
        killCount: 4,
      );
      expect(Clip.fromJson(clip.toJson()).killCount, 4);
    });
  });

  group('auto-switch capture', () {
    test(
        'playingGameIds notifies BEFORE auto-switch aims capture — the '
        'ordering main.dart\'s applyBufferPolicy (buffer/capture resume) and '
        '_autoSwitchCaptureFor (aim) rely on (Task 27)', () async {
      // Mirrors main.dart's `coordinator.playingGameIds.addListener(() {...
      // applyBufferPolicy(); })`, which resumes the capture session BEFORE
      // the game's activation handler goes on to call _autoSwitchCaptureFor.
      // playingGameIds is a synchronous ValueNotifier, so this listener
      // fires exactly where main.dart's real one would — proving the
      // ordering holds regardless of whichever listener resumes capture.
      coordinator.playingGameIds.addListener(() {
        if (coordinator.playingGameIds.value.isNotEmpty) {
          engine.calls.add('resumeCapture');
        }
      });

      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      final resumeIndex = engine.calls.indexOf('resumeCapture');
      final aimIndex =
          engine.calls.indexOf('setCaptureApp:com.rewind.stub.one');
      expect(resumeIndex, greaterThanOrEqualTo(0));
      expect(aimIndex, greaterThan(resumeIndex));
    });

    test(
        'activation with a matching running app switches capture without '
        'persisting the choice', () async {
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, ['com.rewind.stub.one']);
      expect(settings.captureAppBundleId, isNull);
    });

    test(
        'activation with a matching running app captures its icon onto '
        'GameConfig.iconPath for the rail logo', () async {
      engine.apps = [
        const AppInfo(
          bundleId: 'com.rewind.stub.one',
          name: 'Stub App One',
          pid: 1001,
          iconPath: '/Applications/Stub App One.app/icon.icns',
        ),
        ...engine.apps.where((a) => a.bundleId != 'com.rewind.stub.one'),
      ];
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(settings.configFor('app:stub_game').iconPath,
          '/Applications/Stub App One.app/icon.icns');
    });

    test('never overwrites an already-captured iconPath', () async {
      settings.setConfig(GameConfig(
          gameId: 'app:stub_game', iconPath: '/already/captured.icns'));
      engine.apps = [
        const AppInfo(
          bundleId: 'com.rewind.stub.one',
          name: 'Stub App One',
          pid: 1001,
          iconPath: '/Applications/Stub App One.app/icon.icns',
        ),
        ...engine.apps.where((a) => a.bundleId != 'com.rewind.stub.one'),
      ];
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(settings.configFor('app:stub_game').iconPath,
          '/already/captured.icns');
    });

    test(
        'League never has its app icon auto-captured: it IS Riot\'s '
        'official logo, which Riot policy forbids using', () async {
      // The catalog's process-watch half of League (see game_directory.
      // dart's doc on the two League gameIds) is what auto-switch acts on —
      // the vendor half has no OS process to match, so this is the only
      // path that could ever pick up an icon for it.
      final leagueLister = FakeProcessLister()..names = ['LeagueClientUx.exe'];
      final leagueWatch = ProcessWatcherSource(
        gameId: 'app:league_of_legends',
        displayName: 'League of Legends',
        processMatch: 'LeagueClientUx',
        lister: leagueLister,
      );
      final localRegistry = GameRegistry(sources: [leagueWatch]);
      final localEngine = FakeCaptureEngine()
        ..apps = [
          const AppInfo(
            bundleId: 'com.riotgames.LeagueClientUx',
            name: 'League of Legends',
            pid: 2001,
            iconPath: '/Applications/League of Legends.app/icon.icns',
          ),
        ];
      final localLib = ClipLibrary(clipsDir: tmp);
      final c = ClipCoordinator(
        registry: localRegistry,
        library: localLib,
        storage: StorageManager(localLib),
        settings: settings,
        outDir: tmp.path,
        engine: localEngine,
      )..start(supervise: false);
      addTearDown(c.dispose);

      await localRegistry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(localEngine.captureAppCalls, ['com.riotgames.LeagueClientUx']);
      expect(settings.configFor('app:league_of_legends').iconPath, isNull);
    });

    test('deactivation reverts capture to null when no persisted choice',
        () async {
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(engine.captureAppCalls, ['com.rewind.stub.one']);

      gameLister.names = [];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, ['com.rewind.stub.one', null]);
    });

    test('deactivation reverts capture to the persisted choice when set',
        () async {
      settings.captureAppBundleId = 'com.persisted.app';
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      gameLister.names = [];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(
          engine.captureAppCalls, ['com.rewind.stub.one', 'com.persisted.app']);
    });

    test(
        'a Wine game (empty bundleId, added live via addNewSources) '
        'auto-switches to display capture (null), never an empty target',
        () async {
      // Wine games enumerate with an empty bundle id — no SCK app-capture
      // target exists (see AppInfo.bundleId) — and this one was picked
      // mid-session, so its source is adopted live rather than present
      // at construction.
      engine.apps = [
        ...engine.apps,
        const AppInfo(
            bundleId: '', name: 'PenguinHotel-Win64-Shipping', pid: 9),
      ];
      final wineLister = FakeProcessLister()
        ..names = [r'Z:\games\PenguinHotel-Win64-Shipping.exe'];
      registry.addNewSources([
        ProcessWatcherSource(
          gameId: 'app:penguinhotel_win64_shipping',
          displayName: 'PenguinHotel-Win64-Shipping',
          processMatch: 'PenguinHotel-Win64-Shipping',
          lister: wineLister,
        ),
      ]);

      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, [null],
          reason: 'must revert to display capture, not target ""');
      expect(
          coordinator.autoSwitchedAppName.value, 'PenguinHotel-Win64-Shipping');
    });

    test(
        'a Wine game WITH a window id auto-switches to WINDOW capture, and '
        'its exit reverts via the normal setCaptureApp path', () async {
      engine.apps = [
        ...engine.apps,
        const AppInfo(
            bundleId: '', name: 'WindowedWine', pid: 11, windowId: 4242),
      ];
      final wineLister = FakeProcessLister()..names = [r'C:\WindowedWine.exe'];
      registry.addNewSources([
        ProcessWatcherSource(
          gameId: 'app:windowedwine',
          displayName: 'WindowedWine',
          processMatch: 'WindowedWine',
          lister: wineLister,
        ),
      ]);

      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureWindowCalls, [4242]);
      expect(engine.captureAppCalls, isEmpty,
          reason: 'window capture — the display must not leak into clips');
      expect(coordinator.autoSwitchedAppName.value, 'WindowedWine');

      // Exit reverts through setCaptureApp(persisted) — which the shim
      // defines as also clearing the window target.
      wineLister.names = [];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(engine.captureAppCalls, [null]);
      expect(coordinator.autoSwitchedAppName.value, isNull);
    });

    test(
        'captureWineAppWindow starts window capture booked like an '
        'auto-switch (label set)', () {
      coordinator.captureWineAppWindow(
        const AppInfo(
            bundleId: '',
            name: 'PenguinHotel-Win64-Shipping',
            pid: 9,
            windowId: 777),
        gameId: 'app:penguinhotel_win64_shipping',
      );
      expect(engine.captureWindowCalls, [777]);
      expect(
          coordinator.autoSwitchedAppName.value, 'PenguinHotel-Win64-Shipping');
    });

    test('autoSwitchCapture=false makes activation not switch capture',
        () async {
      settings.autoSwitchCapture = false;
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, isEmpty);
    });

    test('no matching capturable app makes no capture switch call', () async {
      noMatchLister.names = ['totally-unmatched-app.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, isEmpty);
    });

    test(
        'a game without a processMatch (e.g. League) does not switch '
        'capture', () async {
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, isEmpty);
    });

    test(
        'prefers the ON-SCREEN match over a hidden one (native League: bind '
        'to the in-match window, not the client/lobby)', () async {
      // Both windows match processMatch "stub.one" by bundle id; the hidden
      // lobby is enumerated FIRST, the visible game second. Auto-switch must
      // bind capture to the visible one — binding to the hidden lobby is
      // exactly the "recorded the wrong screen" bug.
      engine.apps = const [
        AppInfo(
          bundleId: 'com.rewind.stub.one.lobby',
          name: 'Stub App One',
          pid: 5001,
          onScreen: false,
        ),
        AppInfo(
          bundleId: 'com.rewind.stub.one.game',
          name: 'Stub App One',
          pid: 5002,
          onScreen: true,
        ),
      ];
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, ['com.rewind.stub.one.game']);
    });

    test(
        'falls back to the first match when NONE is on-screen (window not '
        'visible yet, or an older shim without visibility)', () async {
      engine.apps = const [
        AppInfo(
            bundleId: 'com.rewind.stub.one.a',
            name: 'A',
            pid: 6001,
            onScreen: false),
        AppInfo(
            bundleId: 'com.rewind.stub.one.b',
            name: 'B',
            pid: 6002,
            onScreen: false),
      ];
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(engine.captureAppCalls, ['com.rewind.stub.one.a']);
    });

    test('sets autoSwitchedAppName to the matched app on activation switch',
        () async {
      expect(coordinator.autoSwitchedAppName.value, isNull);

      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.autoSwitchedAppName.value, 'Stub App One');
    });

    test('clears autoSwitchedAppName when the auto-switched game deactivates',
        () async {
      gameLister.names = ['stub.one.exe'];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(coordinator.autoSwitchedAppName.value, 'Stub App One');

      gameLister.names = [];
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(coordinator.autoSwitchedAppName.value, isNull);
    });
  });

  group('auto-switch retry (League two-app split, Task 15)', () {
    // Mirrors the real League client/game split (see CLAUDE.md and
    // LeagueEventWatcher's doc): the client is hidden once a match starts,
    // so binding capture to it records black frames. The vendor watcher's
    // processMatch ("GameClient") must match only the game app, never the
    // client, and must tolerate the game app's window enumerating slightly
    // after the vendor watcher activates.
    const clientBundleId = 'com.riotgames.LeagueofLegends.LeagueClientUx';
    const gameBundleId = 'com.riotgames.LeagueofLegends.GameClient';
    const clientApp = AppInfo(
      bundleId: clientBundleId,
      name: 'League of Legends',
      pid: 7001,
      onScreen: false,
    );
    const gameApp = AppInfo(
      bundleId: gameBundleId,
      name: 'LeagueofLegends',
      pid: 7002,
      onScreen: true,
    );

    ({
      ClipCoordinator coordinator,
      GameRegistry registry,
      FakeGameSource source,
      FakeCaptureEngine engine,
    }) buildHarness({Duration interval = const Duration(milliseconds: 15)}) {
      final harnessTmp = Directory.systemTemp.createTempSync('rewind_retry');
      addTearDown(() {
        try {
          harnessTmp.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort cleanup, same as the outer tearDown
        }
      });
      final harnessEngine = FakeCaptureEngine();
      final harnessSource = FakeGameSource(
          'league_of_legends', 'League of Legends', true, 'GameClient');
      final harnessRegistry = GameRegistry(sources: [harnessSource]);
      final harnessLibrary = ClipLibrary(clipsDir: harnessTmp);
      final harnessSettings = AppSettings();
      final harnessCoordinator = ClipCoordinator(
        registry: harnessRegistry,
        library: harnessLibrary,
        storage: StorageManager(harnessLibrary),
        settings: harnessSettings,
        outDir: harnessTmp.path,
        engine: harnessEngine,
        autoSwitchRetryInterval: interval,
      )..start(supervise: false);
      addTearDown(harnessCoordinator.dispose);
      return (
        coordinator: harnessCoordinator,
        registry: harnessRegistry,
        source: harnessSource,
        engine: harnessEngine,
      );
    }

    test(
        'activation with BOTH the (hidden) client and the (on-screen) game '
        'app switches capture to the game app', () async {
      final h = buildHarness();
      h.engine.apps = const [clientApp, gameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(h.engine.captureAppCalls, [gameBundleId]);
    });

    test(
        'the needle does not match the client alone — no switch, a retry '
        'is scheduled instead', () async {
      final h = buildHarness();
      h.engine.apps = const [clientApp]; // game app not up yet
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(h.engine.captureAppCalls, isEmpty);
    });

    test(
        'a match that appears later (loading screen) is picked up on a '
        'subsequent retry tick', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(h.engine.captureAppCalls, isEmpty);

      // The game app's window enumerates mid-loading-screen, before the
      // next retry tick.
      h.engine.apps = const [clientApp, gameApp];
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(h.engine.captureAppCalls, [gameBundleId]);
    });

    test(
        'retry is cancelled on deactivation — no switch after the match '
        'ends, even if a match arrives later', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp]; // never matches while active
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.running = false;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // Arrives after the game already ended — must not be picked up.
      h.engine.apps = const [clientApp, gameApp];
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureAppCalls, isEmpty);
    });

    test(
        'the retry loop never gives up while the game stays active — a '
        'window appearing far past any counted budget is still picked up',
        () async {
      final h = buildHarness(interval: const Duration(milliseconds: 5));
      h.engine.apps = const [clientApp]; // never matches
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      // Far more than the old 15/60-attempt budgets would have tolerated
      // (a real League Arena loading screen outlived the 30 s budget and
      // the whole next match recorded black — the hunt is now bounded by
      // deactivation, which the following test pins, not by a count).
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(h.engine.captureAppCalls, isEmpty,
          reason: 'still hunting, nothing matched yet');

      h.engine.apps = const [clientApp, gameApp];
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.engine.captureAppCalls, isNotEmpty,
          reason: 'the late-appearing on-screen game app is captured');
    });

    test(
        'an on-screen match with a real window id is captured as a WINDOW '
        '(display-agnostic), not via app capture', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 5));
      const windowedGameApp = AppInfo(
        bundleId: gameBundleId,
        name: 'LeagueofLegends',
        pid: 7002,
        onScreen: true,
        windowId: 4242,
      );
      h.engine.apps = const [clientApp, windowedGameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      expect(h.engine.captureWindowCalls, [4242],
          reason: 'SCK app capture anchors to one display and records '
              'black for a fullscreen game on any other display — the '
              'on-screen window is the display-agnostic target');
      expect(h.engine.captureAppCalls, isEmpty);
    });

    const fullscreenGameApp = AppInfo(
      bundleId: gameBundleId,
      name: 'LeagueofLegends',
      pid: 7002,
      onScreen: true,
      windowId: 4242,
      displayUuid: 'display-1',
    );

    test(
        'a FULLSCREEN match is captured as its WINDOW, so a clip never shows '
        'notifications or the desktop', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp, fullscreenGameApp];
      h.engine.perfStatsJsonValue = '{"capture_width":1660}';
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls, [4242]);
      expect(h.engine.captureDisplayCalls, isEmpty);
      expect(h.engine.captureAppCalls, isEmpty);
    });

    test(
        'a fullscreen window that delivers no frames falls back to its display',
        () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp, fullscreenGameApp];
      h.engine.perfStatsJsonValue = '{"capture_width":0}';
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls, [4242]);
      expect(h.engine.captureDisplayCalls, ['display-1'],
          reason: 'switched once, and stays there');
      expect(h.engine.captureAppCalls, [null],
          reason: 'clears the window target so the display route wins');

      // A new window (loading screen to gameplay) gets its own chance.
      h.engine.perfStatsJsonValue = '{"capture_width":1660}';
      h.engine.apps = const [
        AppInfo(
          bundleId: gameBundleId,
          name: 'LeagueofLegends',
          pid: 7002,
          onScreen: true,
          windowId: 4243,
          displayUuid: 'display-1',
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(h.engine.captureWindowCalls, [4242, 4243]);
    });

    test('a fullscreen window that stays black falls back to its display',
        () async {
      final h = buildHarness(interval: const Duration(milliseconds: 8));
      h.engine.apps = const [clientApp, fullscreenGameApp];
      h.engine.perfStatsJsonValue = '{"capture_width":1660,"capture_luma":0}';
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 400));

      expect(h.engine.captureWindowCalls, [4242]);
      expect(h.engine.captureDisplayCalls, ['display-1']);
    });

    test('short black spells are fine; a lasting one falls back', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 40));
      Future<void> show(int luma, int ms) {
        h.engine.perfStatsJsonValue =
            '{"capture_width":1660,"capture_luma":$luma}';
        return Future<void>.delayed(Duration(milliseconds: ms));
      }

      h.engine.apps = const [clientApp, fullscreenGameApp];
      h.source.running = true;
      final black = show(0, 200);
      await h.registry.tickNow();
      await black;
      await show(40, 120);
      await show(0, 200);
      expect(h.engine.captureDisplayCalls, isEmpty);

      // The game moved to another window and left this one up, black.
      await show(0, 1200);
      expect(h.engine.captureDisplayCalls, ['display-1']);
    });

    test('another window seen for a single tick is not followed', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 400));
      const cover = AppInfo(
        bundleId: gameBundleId,
        name: 'LeagueofLegends',
        pid: 7002,
        onScreen: true,
        windowId: 9999,
        displayUuid: 'display-1',
      );
      h.engine.apps = const [clientApp, fullscreenGameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(h.engine.captureWindowCalls, [4242]);

      h.engine.apps = const [clientApp, cover];
      await Future<void>.delayed(const Duration(milliseconds: 150));
      h.engine.apps = const [clientApp, fullscreenGameApp];
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(h.engine.captureWindowCalls, [4242]);

      h.engine.apps = const [clientApp, cover];
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(h.engine.captureWindowCalls, [4242, 9999],
          reason: 'a window that stays is the game having moved');
    });

    test(
        'a suspended or unknown capture source never triggers the display '
        'fallback', () async {
      for (final stats in ['{"capture_width":-1}', '{}', null]) {
        final h = buildHarness(interval: const Duration(milliseconds: 20));
        h.engine.apps = const [clientApp, fullscreenGameApp];
        h.engine.perfStatsJsonValue = stats;
        h.source.running = true;
        await h.registry.tickNow();
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(h.engine.captureDisplayCalls, isEmpty, reason: '$stats');
      }
    });

    test(
        'a live window binding is never downgraded to app capture when the '
        'game stops reporting a window', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [
        clientApp,
        AppInfo(
          bundleId: gameBundleId,
          name: 'LeagueofLegends',
          pid: 7002,
          onScreen: true,
          windowId: 4242,
          displayUuid: 'display-1',
        ),
      ];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(h.engine.captureWindowCalls, [4242]);

      // The game moves/resizes mid-match: no covering window, nothing
      // on-screen. App capture here is the known-black route.
      h.engine.apps = const [
        clientApp,
        AppInfo(
          bundleId: gameBundleId,
          name: 'LeagueofLegends',
          pid: 7002,
          onScreen: false,
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureAppCalls, isEmpty);
      expect(h.engine.captureWindowCalls, [4242]);
    });

    // Native League does not keep the window it starts a match with: the
    // game process creates a fresh display-covering window as it moves
    // from loading screen to gameplay (verified live 2026-07-24, pid
    // 84990 — window 21595 and its replacement 21724 both present, both
    // reporting on-screen, only the newer one rendering). A one-shot bind
    // made at activation therefore ends up pointed at a dead surface, and
    // SCK window capture on a dead window emits pure black for the rest of
    // the match (whole session's clips came out YAVG=16.0). The aim has to
    // be re-checked for as long as the game runs.
    const windowedGameApp = AppInfo(
      bundleId: gameBundleId,
      name: 'LeagueofLegends',
      pid: 7002,
      onScreen: true,
      windowId: 4242,
    );

    test('the game replacing its window mid-match is re-aimed at the new one',
        () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp, windowedGameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);
      expect(h.engine.captureWindowCalls, [4242]);

      // Loading screen ends; the game swaps in a new window.
      h.engine.apps = const [
        clientApp,
        AppInfo(
          bundleId: gameBundleId,
          name: 'LeagueofLegends',
          pid: 7002,
          onScreen: true,
          windowId: 5555,
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls, [4242, 5555]);
    });

    test('a stable window is not re-bound on every supervision tick', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 5));
      h.engine.apps = const [clientApp, windowedGameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls, [4242],
          reason: 're-binding an unchanged target would tear down and '
              'rebuild the SCK stream every couple of seconds');
    });

    test('re-aiming stops when the game exits', () async {
      final h = buildHarness(interval: const Duration(milliseconds: 20));
      h.engine.apps = const [clientApp, windowedGameApp];
      h.source.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.source.running = false;
      await h.registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      h.engine.apps = const [
        clientApp,
        AppInfo(
          bundleId: gameBundleId,
          name: 'LeagueofLegends',
          pid: 7002,
          onScreen: true,
          windowId: 5555,
        ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls, [4242]);
    });

    // League detects as TWO merged game ids — the catalog process watch
    // (`app:league_of_legends`, countsAsPlaying false, the client) and the
    // vendor watcher (`league_of_legends`, the live match) — so each runs
    // its own supervision loop. Once those loops stopped terminating on a
    // successful bind, they re-aimed over each other every couple of
    // seconds: a live match rebuilt the SCK stream 60 times in 90 s
    // (2026-07-24 19:37). The client's loop must idle while the match
    // holds the aim, then take over once the match ends.
    ({
      GameRegistry registry,
      FakeGameSource client,
      FakeGameSource game,
      FakeCaptureEngine engine
    }) buildSiblingHarness() {
      final harnessTmp = Directory.systemTemp.createTempSync('rewind_sibling');
      addTearDown(() {
        try {
          harnessTmp.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort cleanup, same as the outer tearDown
        }
      });
      final harnessEngine = FakeCaptureEngine();
      final client = FakeGameSource('app:league_of_legends',
          'League of Legends (Client)', false, 'LeagueClientUx');
      final game = FakeGameSource(
          'league_of_legends', 'League of Legends', true, 'GameClient');
      final harnessRegistry = GameRegistry(sources: [client, game]);
      final harnessLibrary = ClipLibrary(clipsDir: harnessTmp);
      final harnessCoordinator = ClipCoordinator(
        registry: harnessRegistry,
        library: harnessLibrary,
        storage: StorageManager(harnessLibrary),
        settings: AppSettings(),
        outDir: harnessTmp.path,
        engine: harnessEngine,
        autoSwitchRetryInterval: const Duration(milliseconds: 20),
      )..start(supervise: false);
      addTearDown(harnessCoordinator.dispose);
      return (
        registry: harnessRegistry,
        client: client,
        game: game,
        engine: harnessEngine,
      );
    }

    const clientWindowApp = AppInfo(
      bundleId: clientBundleId,
      name: 'League of Legends LeagueClientUx',
      pid: 7001,
      onScreen: true,
      windowId: 1111,
    );

    test(
        "the client's loop does not re-aim over the live match it shares a "
        'game with', () async {
      final h = buildSiblingHarness();
      h.engine.apps = const [clientWindowApp, windowedGameApp];
      h.client.running = true;
      h.game.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // The client activates first in the same tick (holder still null, so
      // its bind is legitimate), the match immediately overrides it — and
      // then nothing more happens for as long as both stay up.
      expect(h.engine.captureWindowCalls, [1111, 4242]);
    });

    // The merged-id rule above only stops League's client stomping League's
    // own match. With a DIFFERENT game being played and League's client
    // merely open, the two loops re-aimed over each other nine times in
    // three seconds on a real machine (2026-08-08 10:50:24-27), rebuilding
    // the ScreenCaptureKit stream every time — heard as an audio glitch.
    test('a launcher never steals the aim from a DIFFERENT game being played',
        () async {
      final harnessTmp = Directory.systemTemp.createTempSync('rewind_steal');
      addTearDown(() {
        try {
          harnessTmp.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort
        }
      });
      final harnessEngine = FakeCaptureEngine();
      // League's client: open, but not something you are playing.
      final client = FakeGameSource('app:league_of_legends',
          'League of Legends (Client)', false, 'LeagueClientUx');
      // An unrelated game, actually being played.
      final other = FakeGameSource('app:big_walk', 'Big Walk', true, 'BigWalk');
      final harnessRegistry = GameRegistry(sources: [other, client]);
      final harnessLibrary = ClipLibrary(clipsDir: harnessTmp);
      final harnessCoordinator = ClipCoordinator(
        registry: harnessRegistry,
        library: harnessLibrary,
        storage: StorageManager(harnessLibrary),
        settings: AppSettings(),
        outDir: harnessTmp.path,
        engine: harnessEngine,
        autoSwitchRetryInterval: const Duration(milliseconds: 20),
      )..start(supervise: false);
      addTearDown(harnessCoordinator.dispose);

      harnessEngine.apps = const [
        clientWindowApp,
        AppInfo(
          bundleId: 'com.example.bigwalk',
          name: 'BigWalk',
          pid: 8002,
          onScreen: true,
          windowId: 5555,
        ),
      ];
      other.running = true;
      client.running = true;
      await harnessRegistry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // The played game holds the aim, and the client's loop — which keeps
      // running for as long as the client is open — never takes it.
      expect(harnessEngine.captureWindowCalls.last, 5555);
      expect(harnessEngine.captureWindowCalls.where((w) => w == 1111).length,
          lessThanOrEqualTo(1),
          reason: 'at most the one bind made before the game claimed the aim');
    });

    // Two REAL games at once: the one you just launched wins, once. Both
    // count as playing, so without the fresh-activation rule their loops
    // would trade the aim every tick exactly like the launcher case above.
    test('a second game takes the aim on activation, then nobody trades it',
        () async {
      final harnessTmp = Directory.systemTemp.createTempSync('rewind_twogames');
      addTearDown(() {
        try {
          harnessTmp.deleteSync(recursive: true);
        } on FileSystemException {
          // best-effort
        }
      });
      final harnessEngine = FakeCaptureEngine();
      final first = FakeGameSource('app:first', 'First', true, 'FirstGame');
      final second = FakeGameSource('app:second', 'Second', true, 'SecondGame');
      final harnessRegistry = GameRegistry(sources: [first, second]);
      final harnessLibrary = ClipLibrary(clipsDir: harnessTmp);
      final harnessCoordinator = ClipCoordinator(
        registry: harnessRegistry,
        library: harnessLibrary,
        storage: StorageManager(harnessLibrary),
        settings: AppSettings(),
        outDir: harnessTmp.path,
        engine: harnessEngine,
        autoSwitchRetryInterval: const Duration(milliseconds: 20),
      )..start(supervise: false);
      addTearDown(harnessCoordinator.dispose);

      harnessEngine.apps = const [
        AppInfo(
            bundleId: 'com.example.first',
            name: 'FirstGame',
            pid: 9001,
            onScreen: true,
            windowId: 6001),
        AppInfo(
            bundleId: 'com.example.second',
            name: 'SecondGame',
            pid: 9002,
            onScreen: true,
            windowId: 6002),
      ];

      first.running = true;
      await harnessRegistry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(harnessEngine.captureWindowCalls.last, 6001);

      // The second game launches: it takes the aim, once.
      second.running = true;
      await harnessRegistry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(harnessEngine.captureWindowCalls.last, 6002);
      // And then the aim stops moving, however long both stay up — the
      // failure this guards is a rebind every tick, not the count itself.
      final settled = harnessEngine.captureWindowCalls.length;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(harnessEngine.captureWindowCalls.length, settled,
          reason: 'no further rebinds while both games run');
    });

    test("the client's loop takes the aim back once the match ends", () async {
      final h = buildSiblingHarness();
      h.engine.apps = const [clientWindowApp, windowedGameApp];
      h.client.running = true;
      h.game.running = true;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.engine.captureWindowCalls.last, 4242);

      h.game.running = false;
      await h.registry.tickNow();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(h.engine.captureWindowCalls.last, 1111);
    });
  });

  group('manual hotkey coalescing', () {
    ClipCoordinator coalescing({Duration window = const Duration(seconds: 3)}) {
      return ClipCoordinator(
        registry: registry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        fileSettleInterval: const Duration(milliseconds: 5),
        manualCoalesceWindow: window,
      );
    }

    test('rapid presses produce ONE clip — the rest are absorbed', () async {
      final c = coalescing();
      // Three presses in the same instant, like hammering the key after a
      // big play — one clip, and every returned future completes.
      await Future.wait([c.onHotkey(), c.onHotkey(), c.onHotkey()]);
      expect(library.all, hasLength(1));
    });

    test('a press after the window elapses saves a second clip', () async {
      final c = coalescing(window: const Duration(milliseconds: 40));
      await c.onHotkey();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await c.onHotkey();
      expect(library.all, hasLength(2));
    });

    test('a FAILED save does not swallow the retry press', () async {
      final c = coalescing();
      engine.failSave = true;
      await c.onHotkey();
      expect(library.all, isEmpty);

      // Immediate retry — inside the window, but the failure cleared it.
      engine.failSave = false;
      await c.onHotkey();
      expect(library.all, hasLength(1));
    });
  });

  // libobs can stop the replay output underneath the app — a capture source
  // breaking, another screen-capture client taking over — and it reports this
  // to nobody. The only symptom was saveClip returning "buffer not running",
  // logged once per lost clip and invisible in the UI: the recorder chip kept
  // reading ARMED while eight consecutive kills across three matches were
  // dropped (observed 2026-07-26).
  group('the replay buffer dying underneath us', () {
    test('a "buffer not running" save restarts the buffer', () async {
      engine.saveFailsBufferNotRunning = true;
      engine.calls.clear();

      await coordinator.onHotkey();

      expect(engine.calls, contains('start'),
          reason: 'a dead buffer must be restarted, not just logged');
      expect(coordinator.captureDown.value, isFalse,
          reason: 'the restart succeeded, so capture is live again');
    });

    test('a buffer that will not restart leaves captureDown set', () async {
      engine.saveFailsBufferNotRunning = true;
      engine.startBufferFails = true;

      await coordinator.onHotkey();

      expect(coordinator.captureDown.value, isTrue,
          reason: 'the UI must be able to stop claiming to be armed');
    });

    // "Only record while playing" with no game up, and a manual tray pause,
    // both surface the SAME "buffer not running" message from the shim. A
    // buffer stopped on purpose is not a failure, and restarting it defeats
    // the setting the user chose — it burns the CPU and battery that setting
    // exists to save.
    test('a deliberately paused buffer is left alone', () async {
      engine.saveFailsBufferNotRunning = true;
      coordinator.bufferShouldBeRunning = ValueNotifier<bool>(false);
      engine.calls.clear();

      await coordinator.onHotkey();

      expect(engine.calls, isNot(contains('start')),
          reason: 'a paused buffer must not be resurrected');
      expect(coordinator.captureDown.value, isFalse,
          reason: 'paused is not "capture is down"');
    });

    // Pressing Clip at the desktop, with "only record while playing" on and
    // no game up, is the app working exactly as configured. It used to raise
    // the same red "Couldn't save clip: buffer not running" as a real
    // failure, in the shim's words.
    test('a deliberately paused buffer explains itself instead of failing',
        () async {
      engine.saveFailsBufferNotRunning = true;
      coordinator.bufferShouldBeRunning = ValueNotifier<bool>(false);

      await coordinator.onHotkey();

      expect(coordinator.lastSaveError.value, isNull,
          reason: 'a setting doing its job is not an error');
      final notice = coordinator.lastSaveNotice.value;
      expect(notice, isNotNull);
      expect(notice, contains('only records while a game is running'));
      expect(notice!.toLowerCase(), isNot(contains('buffer not running')),
          reason: "the shim's wording is not the user's");
    });

    // The final value being null is not enough: ValueNotifier notifies
    // synchronously, so setting the error and clearing it afterwards still
    // flashed a red "Couldn't save clip: buffer not running" on screen a
    // frame before the calm explanation replaced it.
    test('a paused buffer never notifies an error, even transiently', () async {
      engine.saveFailsBufferNotRunning = true;
      coordinator.bufferShouldBeRunning = ValueNotifier<bool>(false);
      var errorNotifications = 0;
      coordinator.lastSaveError.addListener(() {
        if (coordinator.lastSaveError.value != null) errorNotifications++;
      });

      await coordinator.onHotkey();

      expect(errorNotifications, 0,
          reason: 'the red toast must never be shown, not even for a frame');
      expect(coordinator.lastSaveNotice.value, isNotNull);
    });

    test('a real save failure still reports an error, not a notice', () async {
      engine.failSave = true;

      await coordinator.onHotkey();

      expect(coordinator.lastSaveError.value, isNotNull);
      expect(coordinator.lastSaveNotice.value, isNull);
    });

    test('an ordinary save failure is NOT treated as a dead buffer', () async {
      // Disk full, index write error, a mux helper hiccup: restarting the
      // buffer neither helps nor is it safe to imply capture was down.
      engine.failSave = true;
      engine.calls.clear();

      await coordinator.onHotkey();

      expect(engine.calls, isNot(contains('start')));
      expect(coordinator.captureDown.value, isFalse);
    });
  });

  group('audible feedback (ClipSounds)', () {
    late FakeClipSounds sounds;

    ClipCoordinator withSounds({
      Duration coalesce = Duration.zero,
      bool playFeedbackSounds = true,
    }) {
      sounds = FakeClipSounds();
      settings.playFeedbackSounds = playFeedbackSounds;
      return ClipCoordinator(
        registry: registry,
        library: library,
        storage: StorageManager(library),
        settings: settings,
        outDir: tmp.path,
        engine: engine,
        fileSettleInterval: const Duration(milliseconds: 5),
        manualCoalesceWindow: coalesce,
        sounds: sounds,
      )..start(supervise: false);
    }

    test('manual save success plays saveSucceeded exactly once', () async {
      final c = withSounds();
      await c.onHotkey();
      expect(sounds.calls, ['saveSucceeded']);
    });

    test(
        'a coalesced burst of presses (the SAVE COMPLETION, not the press) '
        'still plays exactly one sound', () async {
      final c = withSounds(coalesce: const Duration(seconds: 3));
      await Future.wait([c.onHotkey(), c.onHotkey(), c.onHotkey()]);
      expect(sounds.calls, ['saveSucceeded']);
    });

    test('manual save failure plays saveFailed (not saveSucceeded)', () async {
      final c = withSounds();
      engine.failSave = true;
      await c.onHotkey();
      expect(sounds.calls, ['saveFailed']);
    });

    test('an auto-clip event save plays nothing', () async {
      final c = withSounds();
      league.running = true;
      await registry.tickNow();
      await Future<void>.delayed(Duration.zero);

      final saved = Completer<void>();
      library.addListener(() {
        if (!saved.isCompleted) saved.complete();
      });
      league.emit(GameEventKind.kill);
      await saved.future;

      expect(sounds.calls, isEmpty);
      expect(c.activeGame.value, 'league_of_legends'); // sanity: it ran
    });

    test('playFeedbackSounds off plays nothing for a manual save', () async {
      final c = withSounds(playFeedbackSounds: false);
      await c.onHotkey();
      expect(sounds.calls, isEmpty);
    });

    test('a manual record start then stop plays each sound once', () async {
      final c = withSounds();
      await c.toggleRecording();
      expect(sounds.calls, ['recordingStarted']);

      await c.toggleRecording();
      expect(sounds.calls, ['recordingStarted', 'recordingStopped']);
    });

    test('playFeedbackSounds off plays nothing for a record start/stop',
        () async {
      final c = withSounds(playFeedbackSounds: false);
      await c.toggleRecording();
      await c.toggleRecording();
      expect(sounds.calls, isEmpty);
    });
  });
}
