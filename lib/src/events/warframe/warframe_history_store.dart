import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'warframe_history.dart';

/// Where Warframe session history and raw log backups live on disk.
///
/// Layout under [root] (`<recordings folder>/.warframe/`, documented in
/// ARCHITECTURE.md → "Warframe session history"):
///
/// ```text
/// .warframe/
///   history/<stem>.json      one parsed session (schema: WarframeSession)
///   raw/EE-<stem>.log        raw EE.log copy of the session being played
///   raw/EE-<stem>.log.gz     finished sessions, gzip-compressed
///   solNodes.json            cached WFCD node names
/// ```
///
/// `<stem>` is the game's local start time, `2026-11-29_14-25-55`.
///
/// Every history write is whole-file and atomic (temp file + rename), so a
/// reader never sees half a session, and writes are serialized so two
/// never interleave. Everything here is local; nothing is uploaded. Raw
/// logs contain the player's name and squadmates' account ids.
class WarframeHistoryStore {
  final Directory root;
  WarframeHistoryStore(this.root);

  Directory get historyDir => Directory(p.join(root.path, 'history'));
  Directory get rawDir => Directory(p.join(root.path, 'raw'));

  File historyFile(String stem) => File(p.join(historyDir.path, '$stem.json'));
  File rawLiveFile(String stem) => File(p.join(rawDir.path, 'EE-$stem.log'));
  File rawFinalFile(String stem) =>
      File(p.join(rawDir.path, 'EE-$stem.log.gz'));

  Future<void> _queue = Future.value();

  /// Runs [op] after every earlier store operation, and keeps the queue
  /// alive when one fails.
  Future<T> _serial<T>(Future<T> Function() op) {
    final next = _queue.then((_) => op());
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// Writes [session] as `history/<stem>.json`, replacing any earlier copy.
  Future<void> writeSession(WarframeSession session,
      {SolNodeInfo? Function(String nodeId)? nodeInfo}) {
    final text = const JsonEncoder.withIndent('  ')
        .convert(session.toJson(nodeInfo: nodeInfo));
    final target = historyFile(session.id);
    return _serial(() async {
      await historyDir.create(recursive: true);
      final tmp = File('${target.path}.tmp');
      await tmp.writeAsString('$text\n', flush: true);
      await tmp.rename(target.path);
    });
  }

  /// Whether a finished (compressed) raw backup already exists for [stem].
  Future<bool> hasFinalRaw(String stem) => rawFinalFile(stem).exists();

  /// Writes raw log bytes for [stem]: [truncate] starts the copy over (a
  /// read from byte 0 of EE.log), otherwise appends.
  Future<void> writeRaw(String stem, Uint8List bytes,
      {required bool truncate}) {
    return _serial(() async {
      await rawDir.create(recursive: true);
      await rawLiveFile(stem).writeAsBytes(bytes,
          mode: truncate ? FileMode.writeOnly : FileMode.append, flush: true);
    });
  }

  /// Compresses `EE-<stem>.log` to `EE-<stem>.log.gz` (atomically) and
  /// removes the uncompressed copy. No-op when there is nothing to finish.
  Future<void> finalizeRaw(String stem) => _serial(() => _finalize(stem));

  Future<void> _finalize(String stem) async {
    final live = rawLiveFile(stem);
    if (!await live.exists()) return;
    final out = rawFinalFile(stem);
    final tmp = File('${out.path}.tmp');
    final livePath = live.path;
    final tmpPath = tmp.path;
    // ~6 MB per session; compress off the UI isolate.
    await Isolate.run(() {
      final bytes = File(livePath).readAsBytesSync();
      File(tmpPath).writeAsBytesSync(gzip.encode(bytes), flush: true);
    });
    await tmp.rename(out.path);
    await live.delete();
  }

  /// Finalizes every uncompressed backup except [keepLive]'s — leftovers
  /// from a Rewind run that ended without finishing its session.
  Future<void> finalizeStaleRaw({String? keepLive}) => _serial(() async {
        for (final stem in await _rawStems(compressed: false)) {
          if (stem != keepLive) await _finalize(stem);
        }
      });

  /// Deletes the oldest compressed backups until at most [keepSessions]
  /// remain and they total at most [maxBytes]. History JSON is never
  /// pruned: it is small, and it is the point.
  Future<int> pruneRaw({required int keepSessions, required int maxBytes}) =>
      _serial(() async {
        final stems = await _rawStems(compressed: true); // oldest first
        final sizes = <String, int>{};
        var total = 0;
        for (final stem in stems) {
          final size = await rawFinalFile(stem).length();
          sizes[stem] = size;
          total += size;
        }
        var deleted = 0;
        var remaining = stems.length;
        for (final stem in stems) {
          if (remaining <= keepSessions && total <= maxBytes) break;
          await rawFinalFile(stem).delete();
          total -= sizes[stem]!;
          remaining--;
          deleted++;
        }
        return deleted;
      });

  static final _rawName = RegExp(r'^EE-(.+?)\.log(\.gz)?$');

  /// Session stems with a raw backup, oldest first (stems sort by time).
  Future<List<String>> _rawStems({required bool compressed}) async {
    final dir = rawDir;
    if (!await dir.exists()) return const [];
    final stems = <String>[];
    await for (final entry in dir.list()) {
      if (entry is! File) continue;
      final m = _rawName.firstMatch(p.basename(entry.path));
      if (m == null) continue;
      if ((m.group(2) != null) == compressed) stems.add(m.group(1)!);
    }
    return stems..sort();
  }

  /// Every raw backup file, oldest first — for re-parsing.
  Future<List<File>> rawBackups() async {
    final dir = rawDir;
    if (!await dir.exists()) return const [];
    final files = [
      await for (final e in dir.list())
        if (e is File && _rawName.hasMatch(p.basename(e.path))) e,
    ]..sort((a, b) => a.path.compareTo(b.path));
    return files;
  }
}
