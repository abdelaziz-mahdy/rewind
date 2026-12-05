import 'ee_log_event.dart';

/// Version of the per-session history JSON written by
/// [WarframeSession.toJson]. Bump on any breaking change to the shape, and
/// document it in ARCHITECTURE.md ("Warframe session history").
const warframeHistorySchemaVersion = 1;

/// How a mission ended, as far as the log says.
enum MissionResult { succeeded, failed, aborted }

/// What kind of activity a [WarframeMission] was.
enum MissionKind {
  mission,

  /// A Mastery Rank test: logs `Mission Succeeded` like a mission, but is
  /// not one (no clip, no mission card).
  masteryTest,

  /// A hub visit (Fortuna, Cetus...). Dropped from history unless something
  /// mission-like happened in it; never clipped.
  hub,
}

/// One mission inside a [WarframeSession].
class WarframeMission {
  MissionKind kind = MissionKind.mission;

  /// The game's own title from `Mission name: ...`, when logged.
  String? displayName;

  /// `SolNodeNN` (or another node id) when the log named one.
  String? nodeId;

  /// The raw suffix of the node name (`InvasionDefender` for an invasion
  /// on the defending side), null when the name had none.
  String? variant;
  bool elite = false;
  String? voidTier;
  String? levelPath;

  /// The log's own `MT_...` mission type, when it printed one.
  String? logMissionType;

  final DateTime startedAt;
  DateTime? endedAt;
  MissionResult? result;
  bool rewardsGiven = false;
  bool extracted = false;
  int? defenseWaves;
  int rotationRewards = 0;

  WarframeMission({required this.startedAt, this.nodeId});
}

/// A `VoidProjections ... gets reward` line. One per squad member, so
/// [mine] tells the player's own pick apart: true/false when their account
/// id is known, null when it is not (never guessed).
class WarframeRelicReward {
  final DateTime at;
  final String item;
  final String accountId;
  final bool? mine;

  /// Index into [WarframeSession.missions], when a mission was open.
  final int? missionIndex;

  const WarframeRelicReward({
    required this.at,
    required this.item,
    required this.accountId,
    required this.mine,
    this.missionIndex,
  });
}

enum TradeStatus { pending, accepted, declined }

class WarframeTrade {
  final DateTime at;
  final String? partner;
  final List<String> offered;
  final List<String> received;
  final String description;
  TradeStatus status = TradeStatus.pending;

  WarframeTrade({
    required this.at,
    required this.partner,
    required this.offered,
    required this.received,
    required this.description,
  });
}

/// One game launch: everything between one `Current time:` header and the
/// game exiting (or the log being recreated).
class WarframeSession {
  final DateTime startedAtUtc;

  /// The game's local wall-clock start time — only used for file names.
  final DateTime startedAtLocal;

  /// The [EeLogLine.secs] of the header line, so later lines map to
  /// wall-clock time as `startedAtUtc + (secs - headerSecs)`.
  final double headerSecs;

  String? player;
  DateTime? endedAt;
  DateTime? lastLineAt;
  final List<WarframeMission> missions = [];
  final List<WarframeRelicReward> relicRewards = [];
  final List<WarframeTrade> trades = [];

  WarframeSession({
    required this.startedAtUtc,
    required this.startedAtLocal,
    required this.headerSecs,
  });

  /// `2026-11-29_14-25-55` from the local start time — the shared stem of
  /// the history file and the raw log backup.
  String get id => sessionStem(startedAtLocal);

  DateTime timeOf(double secs) => startedAtUtc
      .add(Duration(microseconds: ((secs - headerSecs) * 1e6).round()));

  /// Serializes to the documented history schema (ARCHITECTURE.md).
  /// [nodeInfo] resolves a node id to its WFCD name/type/faction; null or
  /// a miss leaves those fields null, and the raw id is always kept.
  Map<String, dynamic> toJson(
      {SolNodeInfo? Function(String nodeId)? nodeInfo}) {
    String? iso(DateTime? t) => t?.toUtc().toIso8601String();
    return {
      'schemaVersion': warframeHistorySchemaVersion,
      'sessionId': id,
      'startedAt': iso(startedAtUtc),
      'endedAt': iso(endedAt),
      'lastLineAt': iso(lastLineAt),
      'player': player,
      'missions': [
        for (final m in missions)
          () {
            final info = m.nodeId == null ? null : nodeInfo?.call(m.nodeId!);
            return {
              'kind': m.kind.name,
              'displayName': m.displayName,
              'nodeId': m.nodeId,
              'variant': m.variant,
              'nodeName': info?.name,
              'missionType': info?.missionType,
              'faction': info?.faction,
              'logMissionType': m.logMissionType,
              'elite': m.elite,
              'voidTier': m.voidTier,
              'levelPath': m.levelPath,
              'startedAt': iso(m.startedAt),
              'endedAt': iso(m.endedAt),
              'result': m.result?.name,
              'rewardsGiven': m.rewardsGiven,
              'extracted': m.extracted,
              'defenseWaves': m.defenseWaves,
              'rotationRewards': m.rotationRewards,
            };
          }(),
      ],
      'relicRewards': [
        for (final r in relicRewards)
          {
            'at': iso(r.at),
            'item': r.item,
            'accountId': r.accountId,
            'mine': r.mine,
            'missionIndex': r.missionIndex,
          },
      ],
      'trades': [
        for (final t in trades)
          {
            'at': iso(t.at),
            'partner': t.partner,
            'offered': t.offered,
            'received': t.received,
            'status': t.status.name,
            'description': t.description,
          },
      ],
    };
  }
}

/// What a node id resolves to via WFCD's `solNodes.json`.
class SolNodeInfo {
  final String name;
  final String? missionType;
  final String? faction;
  const SolNodeInfo({required this.name, this.missionType, this.faction});
}

String _two(int n) => n.toString().padLeft(2, '0');

/// `2026-11-29_14-25-55` — sortable, filesystem-safe on every OS.
String sessionStem(DateTime local) => '${local.year}-${_two(local.month)}-'
    '${_two(local.day)}_${_two(local.hour)}-${_two(local.minute)}-'
    '${_two(local.second)}';

/// Folds [WarframeLogEvent]s into [WarframeSession]s. Pure: no IO, no
/// clocks — every time comes from the log itself.
///
/// [ownAccountId] is the player's own 24-hex account id (a user setting;
/// EE.log does not print it at login). Relic rewards are attributed with it
/// and recorded as `mine: null` when it is unknown — attribution fails
/// closed.
class WarframeSessionTracker {
  String? ownAccountId;
  WarframeSessionTracker({this.ownAccountId});

  WarframeSession? _session;
  WarframeMission? _open;
  _Pick? _pick;
  DateTime? _pickAt;
  String? _pickName;
  DateTime? _lastRotationAt;
  static const _rotationDedupe = Duration(seconds: 10);
  bool _dirty = false;

  WarframeSession? get session => _session;

  /// True once a change since the last [takeDirty] needs writing.
  bool takeDirty() {
    final d = _dirty;
    _dirty = false;
    return d;
  }

  /// The mission currently open (started, not yet back on the ship).
  WarframeMission? get currentMission => _open;

  /// Applies [e]. Returns the session that just ENDED because [e] started
  /// a new one (so the caller can finalize it), else null.
  WarframeSession? apply(WarframeLogEvent e) {
    if (e is SessionStarted) {
      final ended = _session;
      _session = WarframeSession(
        startedAtUtc: e.utc,
        startedAtLocal: e.local,
        headerSecs: e.secs,
      );
      _open = null;
      _pick = null;
      _pickAt = null;
      _pickName = null;
      _dirty = true;
      return ended;
    }
    final s = _session;
    // Lines before any header (a log whose start we never saw) have no
    // wall-clock anchor; there is nothing honest to record them under.
    if (s == null) return null;
    final at = s.timeOf(e.secs);
    s.lastLineAt = at;

    switch (e) {
      case SessionStarted():
        break; // handled above
      case SessionEnded():
        _closeOpen(at);
        s.endedAt = at;
        _dirty = true;
      case LoggedIn(:final name):
        s.player = name;
        _dirty = true;
      case MissionSelected(
          :final nodeId,
          :final elite,
          :final hub,
          :final variant,
          :final voidTier
        ):
        _pick = nodeId == null && voidTier == null
            ? null
            : _Pick(nodeId, elite, voidTier, hub: hub, variant: variant);
        _pickAt = _pick == null ? null : at;
      case MissionLoading(
          :final nodeId,
          :final elite,
          :final hub,
          :final variant,
          :final joining
        ):
        // Loading a mission while sitting in a hub (Cetus, then a client
        // join, seen live) leaves the hub: close it, so neither its node
        // nor a win logged before any level line lands on the hub.
        if (_open?.kind == MissionKind.hub && !hub) _closeOpen(at);
        final current = _open;
        if (joining &&
            current != null &&
            current.kind == MissionKind.mission &&
            current.result == null &&
            (current.logMissionType != null || current.levelPath != null)) {
          _closeOpen(at); // dropped out; this is a new attempt
        }
        final open = _open;
        if (open != null && open.nodeId == null) {
          open.nodeId = nodeId;
          open.variant = variant;
          open.elite = elite;
          if (hub) open.kind = MissionKind.hub;
          _dirty = true;
        } else {
          _pick =
              _Pick(nodeId, elite, _pick?.voidTier, hub: hub, variant: variant);
          _pickAt ??= at;
        }
      case MissionNamed(:final name):
        final open = _open;
        if (open != null && open.displayName == null && open.result == null) {
          open.displayName = name;
          _dirty = true;
        } else {
          _pickName = name;
        }
      case GameRulesLoaded(:final rules):
        if (rules.contains('RankUp')) {
          // The test runs inside whatever level is loaded (the Dojo, in the
          // real log), so it marks the open visit rather than a new one.
          (_open ?? _openMission(at)).kind = MissionKind.masteryTest;
          _dirty = true;
        }
      case MissionLevelOpened(
          :final levelPath,
          :final launchNodeId,
          :final launchVariant,
          :final launchHub
        ):
        // Host_StartMatch and FrameworkCmd::OpenLevel both fire for one
        // launch, with the same path: that is the same mission. A
        // different path is a new level (Dojo, then a mission from it).
        final open = _open;
        final WarframeMission m;
        if (open != null && open.levelPath == levelPath) {
          m = open;
        } else {
          if (open != null) _closeOpen(at);
          m = _openMission(at)..levelPath = levelPath;
        }
        // The launch line names what is ACTUALLY loading; a pick that
        // disagrees is stale and loses.
        if (launchNodeId != null && m.nodeId != launchNodeId) {
          m
            ..nodeId = launchNodeId
            ..variant = launchVariant
            ..elite = launchVariant == 'EliteAlert';
        }
        if (launchHub) m.kind = MissionKind.hub;
        _dirty = true;
      case HubEntered():
        final open = _open;
        if (open != null && open.result == null) {
          open.kind = MissionKind.hub;
          _dirty = true;
        }
      case MissionNodeHint(:final nodeId, :final missionType):
        // Fills gaps only: the open mission (or, right after it ended
        // without a node, the last one) keeps anything already known.
        final m = _open ??
            (s.missions.isNotEmpty && s.missions.last.endedAt == null
                ? s.missions.last
                : null);
        if (m != null && m.kind == MissionKind.mission) {
          if (m.nodeId == null) {
            m.nodeId = nodeId;
            _dirty = true;
          }
          if (missionType != null && m.logMissionType == null) {
            m.logMissionType = missionType;
            _dirty = true;
          }
        }
      case MissionTypeStarted(:final missionType):
        // Only missions log this (verified live: 12 lines, every one in a
        // mission, none on the ship or in Cetus/Fortuna). A client joining
        // someone else's mission logs no level line at all, so with nothing
        // open this IS the mission's start.
        final open = _open ?? _openMission(at);
        if (open.logMissionType == null) {
          open.logMissionType = missionType;
          if (missionType == 'MT_MASTERY') open.kind = MissionKind.masteryTest;
          _dirty = true;
        }
      case MissionSucceeded():
        _end(at, MissionResult.succeeded);
      case MissionFailed():
        _end(at, MissionResult.failed);
      case MissionAborted():
        _end(at, MissionResult.aborted);
      case PlayersExtracting():
        (_open ?? _openMission(at, implicit: true)).extracted = true;
        _dirty = true;
      case MissionRewardsGiven():
        (_open ?? _openMission(at, implicit: true)).rewardsGiven = true;
        _dirty = true;
      case ReturnedToShip():
        _closeOpen(at);
        _pick = null;
        _pickAt = null;
        _pickName = null;
      case DefenseWave(:final wave):
        final m = _open ?? _openMission(at, implicit: true);
        if (wave > (m.defenseWaves ?? 0)) m.defenseWaves = wave;
        _dirty = true;
      case RotationReward():
        // One reward screen can log more than one marker (the swf load and
        // the HUD showing it): count markers seconds apart as one.
        final last = _lastRotationAt;
        _lastRotationAt = at;
        if (last != null && at.difference(last) < _rotationDedupe) break;
        (_open ?? _openMission(at, implicit: true)).rotationRewards++;
        _dirty = true;
      case RelicRewardLine(:final accountId, :final item):
        final own = ownAccountId?.trim().toLowerCase();
        final open = _open;
        s.relicRewards.add(WarframeRelicReward(
          at: at,
          item: item,
          accountId: accountId,
          mine: own == null || own.isEmpty ? null : own == accountId,
          missionIndex: open == null ? null : s.missions.indexOf(open),
        ));
        _dirty = true;
      case TradeProposed(
          :final partner,
          :final offered,
          :final received,
          :final description
        ):
        s.trades.add(WarframeTrade(
          at: at,
          partner: partner,
          offered: offered,
          received: received,
          description: description,
        ));
        _dirty = true;
      case DialogAnswered(:final accepted):
        // Answers the newest dialog; only a still-pending trade is ours.
        final pending = s.trades.isEmpty ? null : s.trades.last;
        if (pending != null && pending.status == TradeStatus.pending) {
          pending.status =
              accepted ? TradeStatus.accepted : TradeStatus.declined;
          _dirty = true;
        }
    }
    return null;
  }

  /// Opens a mission at [at]. [implicit]: nothing marked its start (a line
  /// that only happens inside a mission arrived with none open), so the
  /// pick's time is the best start we have.
  WarframeMission _openMission(DateTime at, {bool implicit = false}) {
    final s = _session!;
    final pick = _pick;
    final start = implicit ? (_pickAt ?? at) : at;
    final m = WarframeMission(startedAt: start, nodeId: pick?.nodeId)
      ..elite = pick?.elite ?? false
      ..voidTier = pick?.voidTier
      ..variant = pick?.variant
      ..displayName = _pickName;
    if (pick?.hub ?? false) m.kind = MissionKind.hub;
    _pickName = null;
    s.missions.add(m);
    _open = m;
    _dirty = true;
    return m;
  }

  void _end(DateTime at, MissionResult result) {
    final m = _open ?? _openMission(at, implicit: true);
    // The first verdict stands: a late "Mission Succeeded" echo after an
    // abort must not flip it.
    m.result ??= result;
    m.endedAt ??= at;
    _dirty = true;
  }

  void _closeOpen(DateTime at) {
    final m = _open;
    if (m == null) return;
    _open = null;
    _dirty = true;
    if (_isEmptyVisit(m)) {
      // A level that turned out to be a hub (Dojo, relay): nothing
      // mission-like happened, so it is not history. Relic rewards point at
      // missions by index, so only a TRAILING visit can be dropped safely —
      // which is the only kind there is, since it was the open one.
      _session!.missions.remove(m);
      return;
    }
    m.endedAt ??= at;
  }

  /// A visit that is not history: a hub where nothing mission-like
  /// happened, or a level with no node, mission type, outcome or relic
  /// reward pointing at it (the Dojo).
  bool _isEmptyVisit(WarframeMission m) {
    final index = _session!.missions.indexOf(m);
    if (_session!.relicRewards.any((r) => r.missionIndex == index)) {
      return false;
    }
    if (m.kind == MissionKind.hub) return m.result == null;
    return m.kind == MissionKind.mission &&
        m.nodeId == null &&
        m.displayName == null &&
        m.logMissionType == null &&
        m.result == null &&
        !m.rewardsGiven &&
        !m.extracted &&
        m.defenseWaves == null &&
        m.rotationRewards == 0;
  }
}

class _Pick {
  final String? nodeId;
  final bool elite;
  final String? voidTier;
  final bool hub;
  final String? variant;
  const _Pick(this.nodeId, this.elite, this.voidTier,
      {this.hub = false, this.variant});
}
