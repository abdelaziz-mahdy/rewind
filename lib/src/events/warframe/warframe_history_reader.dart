import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../log/log.dart';

/// Reads back what `WarframeHistoryStore` wrote, for showing to the player.
/// Schema: ARCHITECTURE.md, "Warframe session history".
class WarframeSessionRecord {
  final DateTime startedAt;
  final DateTime? endedAt;
  final List<WarframeMissionRecord> missions;

  /// Relic picks of the whole squad; see [WarframeRewardRecord.mine].
  final List<WarframeRewardRecord> rewards;

  /// Accepted trades only.
  final List<WarframeTradeRecord> trades;

  const WarframeSessionRecord({
    required this.startedAt,
    this.endedAt,
    this.missions = const [],
    this.rewards = const [],
    this.trades = const [],
  });

  factory WarframeSessionRecord.fromJson(Map<String, dynamic> j) {
    List<Map<String, dynamic>> list(String key) =>
        [for (final e in j[key] as List? ?? const []) (e as Map).cast()];
    return WarframeSessionRecord(
      startedAt: _time(j['startedAt'])!,
      endedAt: _time(j['endedAt']) ?? _time(j['lastLineAt']),
      missions: [
        for (final m in list('missions')) WarframeMissionRecord.fromJson(m)
      ],
      rewards: [
        for (final r in list('relicRewards')) WarframeRewardRecord.fromJson(r)
      ],
      trades: [
        for (final t in list('trades'))
          if (t['status'] == 'accepted') WarframeTradeRecord.fromJson(t)
      ],
    );
  }

  bool get isEmpty => missions.isEmpty && rewards.isEmpty && trades.isEmpty;
}

class WarframeMissionRecord {
  /// "Lith (Earth)", "Mastery test".
  final String title;

  /// "Defense", when the log or the node list says.
  final String? type;
  final String? faction;

  /// `succeeded`, `failed`, `aborted`, or null when the log never said.
  final String? result;
  final Duration duration;

  const WarframeMissionRecord({
    required this.title,
    this.type,
    this.faction,
    this.result,
    this.duration = Duration.zero,
  });

  factory WarframeMissionRecord.fromJson(Map<String, dynamic> j) {
    final started = _time(j['startedAt']);
    final ended = _time(j['endedAt']);
    final mastery = j['kind'] == 'masteryTest';
    final logType = j['logMissionType'] as String?;
    return WarframeMissionRecord(
      title: mastery
          ? 'Mastery test'
          : j['displayName'] as String? ??
              j['nodeName'] as String? ??
              readableWarframeName(j['nodeId'] as String? ?? 'Mission'),
      type: mastery
          ? null
          : j['missionType'] as String? ??
              (logType == null ? null : _fromLogType(logType)),
      faction: j['faction'] as String?,
      result: j['result'] as String?,
      duration: started == null || ended == null
          ? Duration.zero
          : ended.difference(started),
    );
  }

  /// `MT_EXTERMINATION` -> `Extermination`.
  static String _fromLogType(String type) {
    final words = type.replaceFirst('MT_', '').replaceAll('_', ' ');
    return words.isEmpty ? words : words[0] + words.substring(1).toLowerCase();
  }
}

class WarframeRewardRecord {
  final String item;
  final String accountId;

  /// Null when the player's own account id was unknown at the time.
  final bool? mine;
  final int? missionIndex;

  const WarframeRewardRecord({
    required this.item,
    required this.accountId,
    this.mine,
    this.missionIndex,
  });

  factory WarframeRewardRecord.fromJson(Map<String, dynamic> j) =>
      WarframeRewardRecord(
        item: readableWarframeName(j['item'] as String),
        accountId: j['accountId'] as String,
        mine: j['mine'] as bool?,
        missionIndex: j['missionIndex'] as int?,
      );
}

class WarframeTradeRecord {
  final String? partner;
  final List<String> offered;
  final List<String> received;

  const WarframeTradeRecord({
    this.partner,
    this.offered = const [],
    this.received = const [],
  });

  factory WarframeTradeRecord.fromJson(Map<String, dynamic> j) =>
      WarframeTradeRecord(
        partner: j['partner'] as String?,
        offered: (j['offered'] as List? ?? const []).cast(),
        received: (j['received'] as List? ?? const []).cast(),
      );
}

DateTime? _time(Object? iso) =>
    iso is String ? DateTime.parse(iso).toLocal() : null;

/// `/Lotus/StoreItems/Types/Items/MiscItems/OrokinCell` -> `Orokin Cell`.
String readableWarframeName(String path) => path
    .split('/')
    .last
    .replaceAllMapped(RegExp(r'(?<=[a-z0-9])(?=[A-Z])'), (_) => ' ');

/// Every saved session with something in it, newest first. A file that
/// cannot be read is skipped, so one bad file never hides the rest.
Future<List<WarframeSessionRecord>> readWarframeHistory(
    Directory clipsDir) async {
  final dir = Directory(p.join(clipsDir.path, '.warframe', 'history'));
  if (!await dir.exists()) return const [];
  final sessions = <WarframeSessionRecord>[];
  await for (final f in dir.list()) {
    if (f is! File || p.extension(f.path) != '.json') continue;
    try {
      final session = WarframeSessionRecord.fromJson(
          jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      if (!session.isEmpty) sessions.add(session);
    } catch (e) {
      talker.warning('Skipped Warframe history ${p.basename(f.path)}: $e');
    }
  }
  return sessions..sort((a, b) => b.startedAt.compareTo(a.startedAt));
}

/// An account id that is probably the player's own, and how many relic
/// missions say so.
typedef WarframeAccountGuess = ({String id, int missions});

/// The log names everyone in the squad by account id and never says which is
/// the player. Squadmates change; the player is in every mission. So the
/// guess is the one id present in ALL relic missions, and there is none while
/// two ids still are (always the same friend) or after a single squad
/// mission. Only ever offered, never applied: a wrong id would clip someone
/// else's rewards.
WarframeAccountGuess? guessWarframeAccountId(
    Iterable<WarframeSessionRecord> sessions) {
  final squads = <Set<String>>[];
  for (final s in sessions) {
    final byMission = <int, Set<String>>{};
    for (final r in s.rewards) {
      final mission = r.missionIndex;
      if (mission == null) continue;
      (byMission[mission] ??= {}).add(r.accountId);
    }
    squads.addAll(byMission.values);
  }
  if (squads.isEmpty) return null;
  final everywhere = squads.reduce((a, b) => a.intersection(b));
  return everywhere.length == 1
      ? (id: everywhere.single, missions: squads.length)
      : null;
}
