import 'dart:convert';
import 'dart:io';

import 'ee_log_event.dart';
import 'ee_log_line.dart';
import 'warframe_history.dart';
import 'warframe_history_store.dart';

/// Parses a whole EE.log [text] into the sessions it holds (normally one
/// per file). The same assembler, classifier and tracker the live watcher
/// uses, so a re-parse and a live run agree line for line.
List<WarframeSession> parseEeLogText(String text, {String? ownAccountId}) {
  final tracker = WarframeSessionTracker(ownAccountId: ownAccountId);
  final assembler = EeLogLineAssembler();
  final sessions = <WarframeSession>[];
  void handle(EeLogLine line) {
    final event = classifyEeLogLine(line);
    if (event == null) return;
    final ended = tracker.apply(event);
    if (ended != null) sessions.add(ended);
  }

  for (final raw in const LineSplitter().convert(text)) {
    final line = assembler.add(raw);
    if (line != null) handle(line);
  }
  final last = assembler.flush();
  if (last != null) handle(last);
  final current = tracker.session;
  if (current != null) sessions.add(current);
  return sessions;
}

/// Rebuilds every `history/<stem>.json` from the raw backups in [store]
/// (`.log` and `.log.gz`), overwriting what is there. The re-parse entry
/// point for when the parser learns new lines; `tools/warframe_reparse.dart`
/// runs it from the command line. Returns how many sessions were written.
Future<int> rebuildWarframeHistory(
  WarframeHistoryStore store, {
  String? ownAccountId,
  SolNodeInfo? Function(String nodeId)? nodeInfo,
}) async {
  var written = 0;
  for (final file in await store.rawBackups()) {
    final bytes = await file.readAsBytes();
    final plain = file.path.endsWith('.gz') ? gzip.decode(bytes) : bytes;
    final text = utf8.decode(plain, allowMalformed: true);
    for (final session in parseEeLogText(text, ownAccountId: ownAccountId)) {
      await store.writeSession(session, nodeInfo: nodeInfo);
      written++;
    }
  }
  return written;
}
