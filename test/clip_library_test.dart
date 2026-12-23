import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/clip/clip.dart';
import 'package:rewind/src/clip/clip_library.dart';
import 'package:rewind/src/events/game_event.dart';

Future<File> _mp4(Directory dir, String name, [int bytes = 8]) async =>
    File(p.join(dir.path, name))..writeAsBytesSync(List.filled(bytes, 0));

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('rewind_lib'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('save/load round-trips clips', () async {
    final f = await _mp4(tmp, 'a.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: f.path,
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));
    await lib.save();
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all.single.path, f.path);
    expect(loaded.all.single.event, GameEventKind.manual);
  });

  test('reassignGameIds rewrites mapped clips, persists, and leaves the rest',
      () async {
    final a = await _mp4(tmp, 'a.mp4');
    final b = await _mp4(tmp, 'b.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: a.path,
          gameId: 'steam:431240',
          event: GameEventKind.achievement,
          createdAt: DateTime(2026, 8, 25),
          sizeBytes: 8))
      ..add(Clip(
          path: b.path,
          gameId: 'league_of_legends',
          event: GameEventKind.kill,
          createdAt: DateTime(2026, 8, 25),
          sizeBytes: 8));

    final changed = await lib.reassignGameIds((gameId) =>
        gameId == 'steam:431240' ? 'app:golf_with_your_friends' : null);

    expect(changed, 1);
    expect(lib.all.map((c) => c.gameId),
        unorderedEquals(['app:golf_with_your_friends', 'league_of_legends']));
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all.map((c) => c.gameId),
        unorderedEquals(['app:golf_with_your_friends', 'league_of_legends']),
        reason: 'the reassignment must be persisted to clips.json');
  });

  test('reassignGameIds with no matches does not rewrite the index', () async {
    final a = await _mp4(tmp, 'a.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: a.path,
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 8, 25),
          sizeBytes: 8));

    final changed = await lib.reassignGameIds((_) => null);

    expect(changed, 0);
    expect(File(p.join(tmp.path, 'clips.json')).existsSync(), isFalse,
        reason: 'no change means no save');
  });

  test('indexed file is not re-adopted when its stored path form differs',
      () async {
    final f = await _mp4(tmp, 'a.mp4');
    // Same physical file, non-canonical path form (extra ./ segment).
    final oddPath = p.join(tmp.path, '.', 'a.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: oddPath,
          gameId: 'league_of_legends',
          event: GameEventKind.pentaKill,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));
    await lib.save();
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all, hasLength(1), reason: 'must not double-add $f');
    expect(loaded.all.single.event, GameEventKind.pentaKill);
  });

  test('load drops entries whose file is gone', () async {
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: p.join(tmp.path, 'gone.mp4'),
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));
    await lib.save();
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all, isEmpty);
  });

  test('load adopts unknown .mp4 files as manual desktop clips', () async {
    await _mp4(tmp, 'stray.mp4', 32);
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all.single.gameId, 'desktop');
    expect(loaded.all.single.sizeBytes, 32);
  });

  test('deleteClip removes file, entry, and persists', () async {
    final f = await _mp4(tmp, 'a.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: f.path,
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));
    await lib.save();
    await lib.deleteClip(lib.all.single);
    expect(f.existsSync(), isFalse);
    expect((await ClipLibrary.load(tmp)).all, isEmpty);
  });

  group('a delete that can be undone', () {
    late File file;
    late ClipLibrary lib;
    late Clip clip;
    final deleted = <Clip>[];

    setUp(() async {
      deleted.clear();
      file = await _mp4(tmp, 'a.mp4');
      clip = Clip(
          path: file.path,
          gameId: 'league_of_legends',
          event: GameEventKind.pentaKill,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8);
      lib = ClipLibrary(clipsDir: tmp, onClipDeleted: deleted.add)..add(clip);
      await lib.beginDelete(clip);
    });

    test('hides the clip and keeps its file', () {
      expect(lib.all, isEmpty);
      expect(file.existsSync(), isTrue);
      expect(deleted, isEmpty);
    });

    test('undo brings back the very same clip, for good', () async {
      await lib.undoDelete(clip);
      expect(lib.all.single, same(clip));
      await lib.finishDelete(clip);
      expect(file.existsSync(), isTrue);
      final loaded = await ClipLibrary.load(tmp);
      expect(loaded.all.single.event, GameEventKind.pentaKill);
    });

    test('finishing removes the file', () async {
      await lib.finishDelete(clip);
      expect(file.existsSync(), isFalse);
      expect(deleted, [clip]);
      expect((await ClipLibrary.load(tmp)).all, isEmpty);
    });

    test('quitting before the end still deletes it at the next launch',
        () async {
      final loaded = await ClipLibrary.load(tmp, onClipDeleted: deleted.add);
      expect(loaded.all, isEmpty);
      expect(file.existsSync(), isFalse);
      expect(deleted, hasLength(1));
    });
  });

  test('deleteClip invokes onClipDeleted with the deleted clip', () async {
    final f = await _mp4(tmp, 'a.mp4');
    Clip? notified;
    final lib = ClipLibrary(clipsDir: tmp, onClipDeleted: (c) => notified = c)
      ..add(Clip(
          path: f.path,
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));
    await lib.save();
    final clip = lib.all.single;
    await lib.deleteClip(clip);
    expect(notified, same(clip));
  });

  test('load does not descend into .thumbs (stray .mp4 there is not adopted)',
      () async {
    // A real clip alongside a `.thumbs` subdirectory containing a
    // pathologically-named "clip" — proves the disk scan is non-recursive
    // and .thumbs never contributes phantom library entries.
    await _mp4(tmp, 'real.mp4');
    final thumbsDir = Directory(p.join(tmp.path, '.thumbs'))
      ..createSync(recursive: true);
    await _mp4(thumbsDir, 'stray.mp4');

    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all, hasLength(1));
    expect(loaded.all.single.path, p.join(tmp.path, 'real.mp4'));
  });

  test('add notifies listeners', () async {
    final lib = ClipLibrary(clipsDir: tmp);
    var notified = 0;
    lib.addListener(() => notified++);
    lib.add(Clip(
        path: 'x',
        gameId: 'desktop',
        event: GameEventKind.manual,
        createdAt: DateTime(2026, 7, 1),
        sizeBytes: 0));
    expect(notified, 1);
  });

  test('corrupt clips.json is backed up, library rebuilt from disk', () async {
    await _mp4(tmp, 'a.mp4');
    File(p.join(tmp.path, 'clips.json')).writeAsStringSync('{bad');
    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all, hasLength(1)); // adopted from disk scan
    expect(File(p.join(tmp.path, 'clips.json.bad')).existsSync(), isTrue);
  });

  test(
      'concurrent save() calls are serialized — none throws, the index ends '
      'valid (regression: two saves raced clips.json.tmp; the loser\'s '
      'rename threw PathNotFoundException, 2026-07-18 16:49)', () async {
    final f = await _mp4(tmp, 'a.mp4');
    final lib = ClipLibrary(clipsDir: tmp)
      ..add(Clip(
          path: f.path,
          gameId: 'desktop',
          event: GameEventKind.manual,
          createdAt: DateTime(2026, 7, 1),
          sizeBytes: 8));

    // Un-serialized, several of these race the SAME tmp path and the
    // rename of every loser throws. Serialized, all complete cleanly.
    await Future.wait([for (var i = 0; i < 8; i++) lib.save()]);

    final loaded = await ClipLibrary.load(tmp);
    expect(loaded.all, hasLength(1));
    expect(File(p.join(tmp.path, 'clips.json.tmp')).existsSync(), isFalse,
        reason: 'no orphaned tmp file after the writes settle');
  });

  // ClipLibrary adopts stray .mp4s so clips recorded before an index existed
  // (or recovered by hand) still show up. Its scan does NOT recurse, which is
  // what keeps match exports out: written beside the clips, a 764 MB export
  // was adopted as a manual DESKTOP clip — filed under the wrong game, and
  // counted against the storage limit as original footage, which evicted 18
  // real clips to make room for a duplicate.
  test('an export under exports/ is not adopted as a stray clip', () async {
    final exports = Directory('${tmp.path}/exports')..createSync();
    File('${exports.path}/rewind-1-full-match.mp4')
        .writeAsBytesSync(List.filled(64, 0));
    File('${tmp.path}/rewind-1.mp4').writeAsBytesSync(List.filled(8, 0));

    final lib = await ClipLibrary.load(tmp);

    expect(lib.all.map((c) => p.basename(c.path)), ['rewind-1.mp4']);
  });
}
