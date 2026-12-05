import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// One [EeLogTailer.poll] worth of new log content.
class EeLogRead {
  /// Complete physical lines (no trailing newline). A partial trailing line
  /// is held back until its newline arrives.
  final List<String> lines;

  /// The exact bytes read this poll, partial line included — what the raw
  /// backup appends.
  final Uint8List raw;

  /// Byte offset [raw] starts at. 0 means "this is the start of the file":
  /// a raw backup must be rewritten, not appended to.
  final int startOffset;

  /// The file was recreated or truncated since the last poll. [lines] come
  /// from the NEW file, from its first byte.
  final bool newFile;

  /// These lines were already in the file when the tailer first saw it.
  /// They are history to record, never live events to act on (the League
  /// "44 MB lesson": replaying a backlog as live events clips a disaster).
  final bool backlog;

  const EeLogRead({
    required this.lines,
    required this.raw,
    required this.startOffset,
    required this.newFile,
    required this.backlog,
  });
}

/// Tails Warframe's `EE.log`, which the game DELETES AND RECREATES at every
/// launch.
///
/// - First sight of the file: reads it from byte 0 but flags those lines
///   [EeLogRead.backlog] up to the size it had at that moment, so history
///   can be rebuilt while nothing is emitted as live.
/// - Recreated (different head bytes) or truncated (size below our offset):
///   restarts at byte 0 of the NEW file, and those lines are LIVE — every
///   byte of a file created after we started watching is new.
/// - A partial trailing line waits for its newline.
///
/// Recreation is detected by comparing the first [fingerprintBytes] bytes,
/// not an inode: `dart:io`'s `FileStat` exposes none. The head includes the
/// `Current time:` line with seconds, so two launches never share it.
///
/// Reads at most [maxReadBytes] per poll so a large backlog is processed
/// over a few polls instead of in one big allocation.
class EeLogTailer {
  final String path;
  final int maxReadBytes;
  final int fingerprintBytes;

  EeLogTailer(
    this.path, {
    this.maxReadBytes = 4 * 1024 * 1024,
    this.fingerprintBytes = 4096,
  });

  Uint8List? _fingerprint;
  int _offset = 0;
  int _seedEnd = 0;
  final BytesBuilder _partial = BytesBuilder(copy: false);

  /// Visible for tests.
  int get offset => _offset;

  /// Reads whatever is new. Null when the file is missing or nothing
  /// changed. Never throws: IO errors read as "nothing new".
  Future<EeLogRead?> poll() async {
    RandomAccessFile? raf;
    try {
      final file = File(path);
      if (!await file.exists()) return null;
      raf = await file.open();
      final size = await raf.length();
      final headLen = size < fingerprintBytes ? size : fingerprintBytes;
      await raf.setPosition(0);
      final head = await raf.read(headLen);

      var newFile = false;
      final known = _fingerprint;
      if (known == null) {
        _fingerprint = head;
        _offset = 0;
        _seedEnd = size;
      } else if (size < _offset || !_samePrefix(known, head)) {
        newFile = true;
        _fingerprint = head;
        _offset = 0;
        _seedEnd = 0;
        _partial.clear();
      } else if (head.length > known.length) {
        _fingerprint = head; // grew past the old, shorter fingerprint
      }

      if (size <= _offset) {
        return newFile
            ? EeLogRead(
                lines: const [],
                raw: Uint8List(0),
                startOffset: 0,
                newFile: true,
                backlog: false)
            : null;
      }

      final start = _offset;
      final want = size - start;
      await raf.setPosition(start);
      final bytes = await raf.read(want < maxReadBytes ? want : maxReadBytes);
      _offset = start + bytes.length;

      return EeLogRead(
        lines: _splitLines(bytes),
        raw: bytes,
        startOffset: start,
        newFile: newFile,
        backlog: start < _seedEnd,
      );
    } catch (_) {
      return null;
    } finally {
      await raf?.close();
    }
  }

  /// Hands over a trailing partial line (the game exited mid-write).
  List<String> flushPartial() {
    final rest = _partial.takeBytes();
    if (rest.isEmpty) return const [];
    return [utf8.decode(rest, allowMalformed: true)];
  }

  static bool _samePrefix(Uint8List a, Uint8List b) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<String> _splitLines(Uint8List bytes) {
    final lastNl = bytes.lastIndexOf(0x0A);
    if (lastNl < 0) {
      _partial.add(bytes);
      return const [];
    }
    final head = _partial.takeBytes();
    final complete = BytesBuilder(copy: false)
      ..add(head)
      ..add(Uint8List.sublistView(bytes, 0, lastNl));
    if (lastNl + 1 < bytes.length) {
      _partial.add(Uint8List.fromList(bytes.sublist(lastNl + 1)));
    }
    final text = utf8.decode(complete.takeBytes(), allowMalformed: true);
    return text.split('\n');
  }
}
