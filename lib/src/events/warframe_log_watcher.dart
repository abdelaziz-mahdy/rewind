import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../log/log.dart';
import '../settings/app_settings.dart';
import 'game_event.dart';
import 'game_event_source.dart';
import 'process_watcher_source.dart';
import 'warframe/ee_log_event.dart';
import 'warframe/ee_log_line.dart';
import 'warframe/ee_log_tailer.dart';
import 'warframe/sol_nodes.dart';
import 'warframe/warframe_history.dart';
import 'warframe/warframe_history_store.dart';
import 'warframe/warframe_log_locator.dart';

/// The catalog id Warframe is detected, configured and clipped under.
const warframeGameId = 'app:warframe';

/// The process needle: `Warframe.x64.exe` on Windows, and under CrossOver
/// the Wine process comm (`C:\...\Warframe.x64.exe`), whose basename is the
/// same. Never matches `Launcher.exe` beside it.
const warframeProcessMatch = 'Warframe.x64';

/// Raw backups are capped by count (a setting) AND by this many bytes.
const warframeRawLogMaxBytes = 200 * 1024 * 1024;

/// Warframe: process detection plus Warframe's own `EE.log`.
///
/// Sanctioned source (docs/COMPLIANCE.md rule 2): EE.log is the plain-text
/// log the game itself writes to the player's disk. This class only ever
/// opens it for READING on a timer; no memory access, no injection, no
/// packets, and nothing under the game's folders is ever written.
///
/// While the game runs it tails the log every [pollInterval] and:
///  1. records every session into a persisted, documented history
///     ([WarframeHistoryStore], schema in ARCHITECTURE.md);
///  2. keeps a raw copy of each session's log (setting
///     [AppSettings.keepWarframeRawLogs]), compressed when the session ends,
///     so history can be rebuilt when the parser improves;
///  3. emits [GameEventKind.missionComplete] (a real mission succeeded, not
///     a Mastery Rank test) and [GameEventKind.relicReward] (YOUR relic pick
///     — only when [AppSettings.warframeAccountId] is set, since EE.log does
///     not say which squad member you are).
///
/// Lines already in the file when it is first seen are history only: they
/// are recorded, never emitted (the League "44 MB lesson"). A file the game
/// recreates while we watch is live from its first byte.
///
/// [catchUp] records the log left on disk by a session Rewind wasn't
/// running for, before the next launch deletes it.
class WarframeLogWatcher implements GameEventSource {
  final AppSettings settings;
  final WarframeHistoryStore? store;
  final SolNodes? solNodes;
  final Duration pollInterval;
  final ProcessWatcherSource _process;
  final String? Function() _locate;

  WarframeLogWatcher({
    required this.settings,
    this.store,
    this.solNodes,
    this.pollInterval = const Duration(seconds: 2),
    ProcessLister? lister,
    String? Function()? locateLog,
  })  : _process = ProcessWatcherSource(
          gameId: warframeGameId,
          displayName: 'Warframe',
          processMatch: warframeProcessMatch,
          lister: lister,
        ),
        _locate = locateLog ?? locateWarframeLogOnThisMachine;

  /// A watcher persisting under `<clipsDir>/.warframe/`.
  factory WarframeLogWatcher.forClipsDir(
    AppSettings settings,
    Directory clipsDir, {
    ProcessLister? lister,
  }) {
    final root = Directory(p.join(clipsDir.path, '.warframe'));
    return WarframeLogWatcher(
      settings: settings,
      store: WarframeHistoryStore(root),
      solNodes: SolNodes(cacheDir: root),
      lister: lister,
    );
  }

  final _controller = StreamController<GameEvent>.broadcast();
  Timer? _timer;
  Future<void> _work = Future.value();

  String? _path;
  EeLogTailer? _tailer;
  final _assembler = EeLogLineAssembler();
  late WarframeSessionTracker _tracker = _newTracker();

  // Raw backup bookkeeping for the file being tailed.
  BytesBuilder _rawBuf = BytesBuilder(copy: false);
  bool _rawStarted = false;
  String? _rawStem;
  final Set<String> _rawClosed = {};
  static const _rawBufCap = 16 * 1024 * 1024;

  bool _nodesRequested = false;

  @override
  String get gameId => warframeGameId;

  @override
  String get displayName => 'Warframe';

  @override
  String get processMatch => warframeProcessMatch;

  @override
  bool get countsAsPlaying => true;

  @override
  Future<bool> isGameRunning() => _process.isGameRunning();

  @override
  Stream<GameEvent> events() => _controller.stream;

  @override
  Future<void> start() async {
    if (_timer != null) return;
    _timer = Timer.periodic(pollInterval, (_) => unawaited(pollNow()));
    await pollNow();
  }

  /// The game exited: drain the last lines, then finish the session.
  @override
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    await _serial(() async {
      await _drain();
      for (final raw in _tailer?.flushPartial() ?? const <String>[]) {
        _feed(raw, live: true);
      }
      final last = _assembler.flush();
      if (last != null) _handle(last, live: true);
      await _finishCurrentSession();
    });
  }

  /// One poll, exactly what the timer runs. Visible for tests.
  Future<void> pollNow() => _serial(() async {
        await _drain();
        await _writeIfDirty();
      });

  /// Records the log a previous game session left on disk (Rewind wasn't
  /// running for it, or quit before it ended) and tidies raw backups. Never
  /// emits events. Call once at startup.
  Future<void> catchUp() async {
    await pollNow();
    if (!await isGameRunning()) {
      await _serial(() async {
        final last = _assembler.flush();
        if (last != null) _handle(last, live: false);
        await _finishCurrentSession();
      });
    }
    final s = store;
    if (s != null) {
      await s.finalizeStaleRaw(
          keepLive: _rawClosed.contains(_rawStem) ? null : _rawStem);
      await _pruneRaw();
    }
  }

  Future<void> _serial(Future<void> Function() op) {
    final next = _work.then((_) => op());
    _work = next.catchError((Object err, StackTrace st) {
      talker.handle(err, st);
    });
    return _work;
  }

  WarframeSessionTracker _newTracker() =>
      WarframeSessionTracker(ownAccountId: settings.warframeAccountId);

  Future<void> _drain() async {
    final path = _path ??= _locate();
    if (path == null) return;
    final tailer = _tailer ??= EeLogTailer(path);
    while (true) {
      final read = await tailer.poll();
      if (read == null) break;
      if (read.newFile) {
        final last = _assembler.flush();
        if (last != null) _handle(last, live: true);
        await _finishCurrentSession();
        _assembler.reset();
        _tracker = _newTracker();
      }
      _tracker.ownAccountId = settings.warframeAccountId;
      for (final raw in read.lines) {
        _feed(raw, live: !read.backlog);
      }
      await _backupRaw(read);
      if (read.raw.length < tailer.maxReadBytes) break; // caught up
    }
  }

  void _feed(String raw, {required bool live}) {
    final line = _assembler.add(raw);
    if (line != null) _handle(line, live: live);
  }

  void _handle(EeLogLine line, {required bool live}) {
    final event = classifyEeLogLine(line);
    if (event == null) return;
    final ended = _tracker.apply(event);
    if (ended != null) unawaited(_finishSession(ended));
    if (event is SessionStarted) _requestNodeNames();
    if (live) _emitFor(event);
  }

  void _emitFor(WarframeLogEvent event) {
    switch (event) {
      case MissionSucceeded():
        final m = _tracker.currentMission;
        if (m == null || m.kind != MissionKind.mission) return;
        final info = m.nodeId == null ? null : solNodes?.lookup(m.nodeId!);
        final label = m.displayName ?? info?.name ?? m.nodeId;
        talker.info('Warframe: mission succeeded (${label ?? 'unknown node'})');
        _controller.add(GameEvent(
          gameId: gameId,
          kind: GameEventKind.missionComplete,
          meta: {
            'nodeId': m.nodeId,
            if (label != null) 'label': label,
          },
        ));
      case RelicRewardLine(:final item):
        final reward = _tracker.session?.relicRewards.lastOrNull;
        // Fail closed: unknown account id means we can't tell whose pick
        // this is, and a squadmate's pick is not a moment of yours.
        if (reward == null || reward.mine != true) return;
        talker.info('Warframe: relic reward ($item)');
        _controller.add(GameEvent(
          gameId: gameId,
          kind: GameEventKind.relicReward,
          meta: {'item': item, 'label': prettyWarframeItem(item)},
        ));
      default:
        break;
    }
  }

  void _requestNodeNames() {
    final nodes = solNodes;
    if (nodes == null || _nodesRequested) return;
    _nodesRequested = true;
    unawaited(nodes.ensureLoaded().then((_) => _serial(() async {
          final s = _tracker.session;
          if (s != null) await _writeSession(s);
        })));
  }

  Future<void> _writeIfDirty() async {
    final s = _tracker.session;
    if (s == null || !_tracker.takeDirty()) return;
    await _writeSession(s);
  }

  Future<void> _writeSession(WarframeSession s) async {
    try {
      await store?.writeSession(s, nodeInfo: solNodes?.lookup);
    } catch (err, st) {
      talker.handle(err, st);
    }
  }

  Future<void> _finishCurrentSession() async {
    final s = _tracker.session;
    if (s == null) return;
    _tracker.takeDirty();
    await _finishSession(s);
  }

  Future<void> _finishSession(WarframeSession s) async {
    await _writeSession(s);
    final st = store;
    if (st == null || _rawClosed.contains(s.id)) return;
    _rawClosed.add(s.id);
    try {
      await st.finalizeRaw(s.id);
      await _pruneRaw();
    } catch (err, stack) {
      talker.handle(err, stack);
    }
  }

  Future<void> _pruneRaw() async {
    final st = store;
    if (st == null) return;
    final deleted = await st.pruneRaw(
      keepSessions: settings.warframeRawLogKeepSessions,
      maxBytes: warframeRawLogMaxBytes,
    );
    if (deleted > 0) talker.info('Warframe: pruned $deleted raw log(s)');
  }

  /// Mirrors what was just read into `raw/EE-<stem>.log`. Bytes from the
  /// start of the file are buffered until the `Current time:` header names
  /// the session; a session that already has a finished backup (a log
  /// re-read after a Rewind restart) is not copied again.
  Future<void> _backupRaw(EeLogRead read) async {
    final st = store;
    if (st == null || !settings.keepWarframeRawLogs) return;
    if (read.startOffset == 0) {
      _rawBuf = BytesBuilder(copy: false);
      _rawStarted = false;
      _rawStem = null;
    }
    final stem = _tracker.session?.id;
    if (!_rawStarted) {
      _rawBuf.add(read.raw);
      if (stem == null) {
        if (_rawBuf.length > _rawBufCap) {
          _rawBuf = BytesBuilder(copy: false); // not a log we understand
          _rawStarted = true;
        }
        return;
      }
      _rawStarted = true;
      _rawStem = stem;
      if (_rawClosed.contains(stem) || await st.hasFinalRaw(stem)) {
        _rawClosed.add(stem);
        _rawBuf = BytesBuilder(copy: false);
        return;
      }
      await st.writeRaw(stem, _rawBuf.takeBytes(), truncate: true);
      return;
    }
    final current = _rawStem;
    if (current == null || _rawClosed.contains(current)) return;
    if (read.raw.isNotEmpty) {
      await st.writeRaw(current, read.raw, truncate: false);
    }
  }
}

/// `/Lotus/StoreItems/Types/Recipes/WarframeRecipes/SarynPrimeBlueprint` ->
/// `SarynPrimeBlueprint`: the last path segment, for clip labels.
String prettyWarframeItem(String storeItem) {
  final slash = storeItem.lastIndexOf('/');
  return slash < 0 ? storeItem : storeItem.substring(slash + 1);
}
