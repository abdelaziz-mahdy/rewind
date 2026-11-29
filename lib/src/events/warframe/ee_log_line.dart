/// One logical line of Warframe's `EE.log`.
///
/// The on-disk format is `<secs> <Channel> [<Level>]: <message>`, where
/// `<secs>` is seconds since the game process started (e.g.
/// `16.938 Sys [Info]: Logged in ...`). A physical line WITHOUT that header
/// continues the previous logical line: multi-line dialogs (the trade
/// confirmation is the one that matters) and a few engine dumps are written
/// that way, so [EeLogLineAssembler] joins them back with `\n`.
///
/// Pure Dart (no Flutter imports) so `tools/warframe_reparse.dart` can run
/// it with plain `dart run`.
class EeLogLine {
  /// Seconds since the game process started.
  final double secs;

  /// `Sys`, `Script`, `Game`, `Net`, `AI`, ... kept as written.
  final String channel;

  /// `Info`, `Warning`, `Error`, `Diag`.
  final String level;

  /// Everything after `]: `, continuation lines joined with `\n`.
  final String message;

  const EeLogLine({
    required this.secs,
    required this.channel,
    required this.level,
    required this.message,
  });

  static final _header =
      RegExp(r'^(\d+(?:\.\d+)?) ([^\[\]\r\n]+?) \[([A-Za-z]+)\]: ?(.*)$');

  /// Parses one PHYSICAL line, or null when it has no header (a
  /// continuation line, or garbage).
  static EeLogLine? tryParse(String raw) {
    final line = _trimEol(raw);
    final m = _header.firstMatch(line);
    if (m == null) return null;
    final secs = double.tryParse(m.group(1)!);
    if (secs == null) return null;
    return EeLogLine(
      secs: secs,
      channel: m.group(2)!,
      level: m.group(3)!,
      message: m.group(4)!,
    );
  }

  EeLogLine _withContinuation(String raw) => EeLogLine(
        secs: secs,
        channel: channel,
        level: level,
        message: '$message\n${_trimEol(raw)}',
      );

  static String _trimEol(String s) => s.replaceAll(RegExp(r'[\r\n]+$'), '');

  @override
  String toString() => 'EeLogLine($secs $channel [$level]: $message)';
}

/// Joins physical lines into [EeLogLine]s.
///
/// A logical line is only COMPLETE once the next header line arrives (a
/// continuation could still follow), so [add] returns the PREVIOUS line when
/// a new one starts, and [flush] hands over the last one at end of input
/// (end of file, or the watcher stopping). Live latency is one log line,
/// which in practice is milliseconds: the game logs constantly.
class EeLogLineAssembler {
  EeLogLine? _pending;

  /// Feeds one physical line; returns a completed logical line, if any.
  EeLogLine? add(String raw) {
    final parsed = EeLogLine.tryParse(raw);
    if (parsed == null) {
      // A continuation with nothing to continue (the very first bytes of a
      // read, or a stray blank) is dropped.
      final pending = _pending;
      if (pending != null && raw.trim().isNotEmpty) {
        _pending = pending._withContinuation(raw);
      }
      return null;
    }
    final done = _pending;
    _pending = parsed;
    return done;
  }

  /// Returns (and clears) the line still waiting for a possible
  /// continuation.
  EeLogLine? flush() {
    final done = _pending;
    _pending = null;
    return done;
  }

  /// Drops any pending line: a new file starts a new stream.
  void reset() => _pending = null;
}
