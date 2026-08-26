import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:rewind/src/clip/thumbnail_generator.dart';

void main() {
  group('FfmpegThumbnailGenerator with a lost session', () {
    // ffmpeg_kit evicts old sessions from its registry; getReturnCode then
    // throws PlatformException(SESSION_NOT_FOUND) even when ffmpeg itself
    // succeeded and wrote the file. The generator must fall back to the
    // artifact on disk instead of reporting failure.
    test('reports success when the thumbnail was written anyway', () async {
      final tmp = Directory.systemTemp.createTempSync('rewind_gen');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final thumbPath = p.join(tmp.path, '.thumbs', 'a.jpg');

      final generator = FfmpegThumbnailGenerator(
        execute: (args) async {
          File(args.last).writeAsBytesSync([1]); // ffmpeg wrote the artifact
          return Object();
        },
        returnCodeOf: (_) async => throw PlatformException(
          code: 'SESSION_NOT_FOUND',
        ),
      );

      expect(await generator.generate('a.mp4', thumbPath), isTrue);
    });

    test('reports failure when no thumbnail was written', () async {
      final tmp = Directory.systemTemp.createTempSync('rewind_gen');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final thumbPath = p.join(tmp.path, '.thumbs', 'a.jpg');

      final generator = FfmpegThumbnailGenerator(
        execute: (_) async => Object(),
        returnCodeOf: (_) async => throw PlatformException(
          code: 'SESSION_NOT_FOUND',
        ),
      );

      expect(await generator.generate('a.mp4', thumbPath), isFalse);
    });
  });

  test('thumbnailArguments seeks past the leader and writes one scaled frame',
      () {
    expect(
      thumbnailArguments('/clips/a.mp4', '/clips/.thumbs/a.jpg'),
      [
        '-ss',
        '1',
        '-i',
        '/clips/a.mp4',
        '-frames:v',
        '1',
        '-vf',
        'scale=640:-2',
        '-q:v',
        '3',
        '-y',
        '/clips/.thumbs/a.jpg',
      ],
    );
  });
}
