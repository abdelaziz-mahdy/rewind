import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../events/game_event.dart';
import 'clip.dart';
import 'duration_prober.dart';

/// Index of saved clips, persisted as clips.json inside the clips directory
/// and reconciled with what is actually on disk at load time.
class ClipLibrary extends ChangeNotifier {
  final Directory clipsDir;
  final List<Clip> _clips = [];

  /// Clips the user deleted a moment ago and can still take back: gone from
  /// [all], file untouched. The index lists them as `deleting`, so a quit
  /// inside that moment finishes the delete at the next [load] rather than
  /// finding an unknown video and adopting it as a new clip.
  final List<Clip> _deleting = [];

  /// Notified after a clip's file is deleted via [deleteClip] — both
  /// user-initiated deletion and `StorageManager`'s automatic pruning route
  /// through it — so callers can clean up related on-disk state, e.g. a
  /// cached thumbnail. A plain callback, not an injected `ThumbnailCache`,
  /// so this class stays free of any media_kit dependency.
  final void Function(Clip)? onClipDeleted;

  ClipLibrary({required this.clipsDir, this.onClipDeleted});

  List<Clip> get all => List.unmodifiable(_clips);
  int get totalBytes => _clips.fold(0, (sum, c) => sum + c.sizeBytes);

  File get _index => File(p.join(clipsDir.path, 'clips.json'));

  void add(Clip clip) {
    _clips.add(clip);
    notifyListeners();
  }

  void remove(Clip clip) {
    _clips.remove(clip);
    notifyListeners();
  }

  void setProtected(Clip clip, bool value) {
    clip.protected = value;
    notifyListeners();
  }

  /// Delete the file and its entry (user-initiated), then persist.
  Future<void> deleteClip(Clip clip) async {
    try {
      final f = File(clip.path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    onClipDeleted?.call(clip);
    remove(clip);
    await save();
  }

  /// First half of a delete the user can undo: hides [clip] and keeps its
  /// file until [finishDelete] or [undoDelete].
  Future<void> beginDelete(Clip clip) async {
    if (!_clips.remove(clip)) return;
    _deleting.add(clip);
    notifyListeners();
    await save();
  }

  /// Puts back a clip hidden by [beginDelete].
  Future<void> undoDelete(Clip clip) async {
    if (!_deleting.remove(clip)) return;
    _clips
      ..add(clip)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    notifyListeners();
    await save();
  }

  /// Deletes the file of a clip hidden by [beginDelete]. Does nothing if it
  /// was put back.
  Future<void> finishDelete(Clip clip) async {
    if (!_deleting.remove(clip)) return;
    await deleteClip(clip);
  }

  /// Tail of the write chain — every [save] appends to it, so index writes
  /// are strictly serialized. Two concurrent saves used to race the SAME
  /// tmp-file path: both wrote `clips.json.tmp`, the first renamed it away,
  /// and the second's rename threw PathNotFoundException (seen live
  /// 2026-07-18 16:49 under rapid hotkey presses).
  Future<void> _pendingSave = Future.value();

  /// Fills in [Clip.durationMs] for every clip that lacks one, then saves.
  ///
  /// Durations are read from the files themselves, so they can only be
  /// backfilled — a clip recorded before the field existed has no record of
  /// its length anywhere else. Bounded concurrency for the same reason
  /// thumbnails are (see ThumbnailCache.maxConcurrent): this runs at
  /// startup, potentially against hundreds of files, and must not compete
  /// with a game being captured.
  Future<void> backfillDurations(
    DurationProber prober, {
    int maxConcurrent = 2,
  }) async {
    final missing = _clips.where((c) => c.durationMs == null).toList();
    if (missing.isEmpty) return;

    var changed = false;
    for (var i = 0; i < missing.length; i += maxConcurrent) {
      final batch = missing.skip(i).take(maxConcurrent);
      final probed = await Future.wait(batch.map((c) async {
        final d = await prober.probe(c.path);
        return (clip: c, duration: d);
      }));
      for (final r in probed) {
        if (r.duration == null) continue;
        r.clip.durationMs = r.duration!.inMilliseconds;
        changed = true;
      }
    }
    if (!changed) return;
    notifyListeners();
    await save();
  }

  /// Re-homes clips whose gameId [mapper] resolves to a different id (null =
  /// leave unchanged), persisting only when something actually changed.
  /// Startup healing for `steam:<appid>` placeholder ids recorded before the
  /// appid could be mapped to a configured game (see `gameIdForSteamName`).
  /// Returns how many clips were reassigned.
  Future<int> reassignGameIds(String? Function(String gameId) mapper) async {
    var changed = 0;
    for (final clip in _clips) {
      final mapped = mapper(clip.gameId);
      if (mapped == null || mapped == clip.gameId) continue;
      clip.gameId = mapped;
      changed++;
    }
    if (changed > 0) {
      notifyListeners();
      await save();
    }
    return changed;
  }

  Future<void> save() {
    final next = _pendingSave.then((_) => _writeIndex());
    // Keep the chain usable even when a write fails — the NEXT save must
    // still run, not inherit this one's error.
    _pendingSave = next.catchError((_) {});
    return next;
  }

  Future<void> _writeIndex() async {
    await clipsDir.create(recursive: true);
    final tmp = File('${_index.path}.tmp');
    await tmp.writeAsString(const JsonEncoder.withIndent('  ').convert({
      'clips': [
        for (final c in _clips) c.toJson(),
        for (final c in _deleting) {...c.toJson(), 'deleting': true},
      ]
    }));
    await tmp.rename(_index.path);
  }

  /// Load the index and reconcile with disk: entries whose file vanished are
  /// dropped; .mp4 files with no entry are adopted as manual desktop clips.
  static Future<ClipLibrary> load(
    Directory clipsDir, {
    void Function(Clip)? onClipDeleted,
  }) async {
    final lib = ClipLibrary(clipsDir: clipsDir, onClipDeleted: onClipDeleted);
    final known = <String>{};
    final index = lib._index;
    if (await index.exists()) {
      try {
        final j = jsonDecode(await index.readAsString()) as Map;
        for (final e in (j['clips'] as List? ?? const [])) {
          final clip = Clip.fromJson((e as Map).cast<String, dynamic>());
          if (e['deleting'] == true) {
            try {
              File(clip.path).deleteSync();
            } on FileSystemException {
              // Already gone, or locked: a locked one is listed again below.
            }
            onClipDeleted?.call(clip);
            continue;
          }
          if (File(clip.path).existsSync()) {
            lib._clips.add(clip);
            // Canonicalize so the disk scan below recognizes the same file
            // even when the stored path differs in form (relative, ./, case).
            known.add(p.canonicalize(clip.path));
          }
        }
      } catch (_) {
        // Rebuild purely from the disk scan: discard anything a partially
        // parsed index already contributed.
        lib._clips.clear();
        known.clear();
        try {
          await index.rename('${index.path}.bad');
        } catch (_) {}
      }
    }
    if (await clipsDir.exists()) {
      await for (final f in clipsDir.list()) {
        if (f is File &&
            p.extension(f.path).toLowerCase() == '.mp4' &&
            !known.contains(p.canonicalize(f.path))) {
          final stat = f.statSync();
          lib._clips.add(Clip(
            path: f.path,
            gameId: 'desktop',
            event: GameEventKind.manual,
            createdAt: stat.modified,
            sizeBytes: stat.size,
          ));
        }
      }
    }
    lib._clips.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return lib;
  }
}
