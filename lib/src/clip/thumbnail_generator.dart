import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/services.dart' show PlatformException;

import '../log/log.dart';

/// Seam for producing a thumbnail image on disk from a video file. Kept
/// abstract so tests never touch the real FFmpeg binaries (not present in
/// the test host process). Tests exercise a `FakeThumbnailGenerator`
/// against this interface instead.
abstract class ThumbnailGenerator {
  /// Writes a thumbnail image for the video at [videoPath] to [thumbPath].
  /// Returns whether it succeeded. Must never throw — a broken/unsupported
  /// video is a normal, expected outcome, not an app-crashing one.
  Future<bool> generate(String videoPath, String thumbPath);
}

/// The FFmpeg argument list for a thumbnail grab: seek 1 s in (past any
/// black leader frame — every Rewind clip is far longer than that; the
/// replay buffer is ≥15 s), decode one frame, scale to a 640-wide preview
/// (aspect preserved; -2 keeps the height even, which some JPEG paths
/// insist on). Pure so tests pin the exact command.
List<String> thumbnailArguments(String videoPath, String thumbPath) => [
      '-ss',
      '1',
      '-i',
      videoPath,
      '-frames:v',
      '1',
      '-vf',
      'scale=640:-2',
      '-q:v',
      '3',
      '-y',
      thumbPath,
    ];

/// FFmpeg-backed [ThumbnailGenerator] (`ffmpeg_kit_flutter_new`) — replaced
/// the media_kit headless-Player approach, which needed a whole pile of
/// hard-won workarounds (an off-screen VideoController purely as a render
/// target, subscribe-before-open duration races, blind seeks when mpv
/// wouldn't report a duration, stale-frame sleeps — see CLAUDE.md's
/// media_kit gotchas for the archaeology). One decoded frame via ffmpeg has
/// none of those failure modes and needs no mpv at all.
class FfmpegThumbnailGenerator implements ThumbnailGenerator {
  /// Runs ffmpeg with the given arguments and returns the session handle.
  /// Injectable so tests never touch the real FFmpeg plugin (absent in the
  /// test host); typed `Object` to keep ffmpeg_kit types out of the seam.
  final Future<Object> Function(List<String> args) _execute;

  /// Looks up the session's exit code (null while unknown). Throws
  /// `PlatformException(SESSION_NOT_FOUND)` when ffmpeg_kit has evicted the
  /// session from its registry — see [generate] for the fallback.
  final Future<int?> Function(Object session) _returnCodeOf;

  FfmpegThumbnailGenerator({
    Future<Object> Function(List<String> args)? execute,
    Future<int?> Function(Object session)? returnCodeOf,
  })  : _execute = execute ?? _executeReal,
        _returnCodeOf = returnCodeOf ?? _returnCodeOfReal;

  static Future<Object> _executeReal(List<String> args) =>
      FFmpegKit.executeWithArguments(args);

  static Future<int?> _returnCodeOfReal(Object session) async =>
      (await (session as FFmpegSession).getReturnCode())?.getValue();

  @override
  Future<bool> generate(String videoPath, String thumbPath) async {
    try {
      await File(thumbPath).parent.create(recursive: true);
      final session = await _execute(thumbnailArguments(videoPath, thumbPath));
      // `getReturnCode()` looks the session back up by id, and ffmpeg_kit
      // evicts old sessions from its own registry once enough have run —
      // the lookup then throws SESSION_NOT_FOUND. That says nothing about
      // this video (ffmpeg itself may well have succeeded), so retry once,
      // then fall through to the file-exists check below as the verdict —
      // the artifact on disk is the ground truth, and returning false here
      // would negative-cache a thumbnail that actually exists (seen live
      // 2026-08-25: four clips stuck on placeholders for a whole session
      // with their JPEGs sitting in .thumbs). The real cure for the
      // eviction is running fewer at once (see ThumbnailCache.
      // maxConcurrent); this is the belt to those braces.
      int? code;
      var lookupLost = false;
      for (var attempt = 1; attempt <= 2 && code == null; attempt++) {
        try {
          code = await _returnCodeOf(session);
        } on PlatformException catch (err) {
          talker.warning('Thumbnail: ffmpeg session lookup failed '
              '(${err.code}) for $videoPath — attempt $attempt of 2.');
          lookupLost = attempt == 2;
          if (!lookupLost) {
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
        }
      }
      if (!lookupLost) {
        final ok = code != null && ReturnCode(code).isValueSuccess();
        if (!ok) {
          talker.warning('Thumbnail: ffmpeg failed for $videoPath');
          return false;
        }
      }
      // ffmpeg can exit 0 having written nothing for a sub-second/corrupt
      // file — verify the artifact exists before reporting success.
      final written = await File(thumbPath).exists();
      if (!written) {
        talker.warning('Thumbnail: ffmpeg wrote no file for $videoPath');
      }
      return written;
    } catch (err, stack) {
      talker.handle(err, stack);
      return false;
    }
  }
}
