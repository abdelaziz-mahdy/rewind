import 'dart:convert';

import 'ee_log_line.dart';

/// Something [classifyEeLogLine] recognized in a Warframe `EE.log` line.
///
/// The patterns are reimplemented from the open-source Merframe parser
/// (github.com/akshualy/Merframe, `crates/wf-log/src/event.rs` and
/// `run.rs`, GPL-3.0 like Rewind): prior art for WHICH strings the game
/// writes, not copied code. Every pattern reads the game's own log, which
/// is rule 2 of docs/COMPLIANCE.md ("official log files the game writes to
/// disk for the user"). No memory, no hooks, no packets.
///
/// Mission/reward strings are as Merframe documents them. They were NOT yet
/// confirmed against a real mission log from this project's maintainer when
/// first written (only login and level loads were), which is why the
/// watcher records them into history but does not auto-clip on them yet.
sealed class WarframeLogEvent {
  /// Seconds since the game process started (the line's own timestamp).
  final double secs;
  const WarframeLogEvent(this.secs);
}

/// `Sys [Diag]: Current time: <local> [UTC: <utc>]` — the first useful line
/// of every game launch. Anchors [secs] to wall-clock time.
class SessionStarted extends WarframeLogEvent {
  final DateTime utc;

  /// The local wall-clock time as the game printed it, as a naive
  /// (`isUtc: false`) DateTime. Used only for human-readable file names.
  final DateTime local;
  const SessionStarted(super.secs, {required this.utc, required this.local});
}

/// `Main Shutdown Complete.` — the game exited cleanly.
class SessionEnded extends WarframeLogEvent {
  const SessionEnded(super.secs);
}

/// `Logged in <name>`. EE.log carries NO account id here (verified on a
/// real log), only the display name.
class LoggedIn extends WarframeLogEvent {
  final String name;
  const LoggedIn(super.secs, this.name);
}

/// `Set squad mission: {json}` — the player picked a node. An empty payload
/// clears the selection ([nodeId] null).
class MissionSelected extends WarframeLogEvent {
  final String? nodeId;
  final bool elite;

  /// The pick is a hub (`SolarisUnitedHub1_HUB` = Fortuna), not a mission.
  final bool hub;

  /// The raw suffix after the node id (`InvasionDefender`, `EliteAlert`,
  /// `ActiveMission`...), null when there is none.
  final String? variant;
  final String? voidTier;
  const MissionSelected(super.secs,
      {this.nodeId,
      this.elite = false,
      this.hub = false,
      this.variant,
      this.voidTier});
}

/// `Host loading {json}` / `Client loaded {json}` / `Client joining mission
/// in-progress: {json}` — names the node when joining someone else's squad,
/// where no [MissionSelected] is logged.
class MissionLoading extends WarframeLogEvent {
  final String nodeId;
  final bool elite;
  final bool hub;
  final String? variant;
  final bool host;

  /// WE are joining a mission already in progress (a client's LOAD_LEVEL).
  /// While a started mission is still open without a verdict, this is a
  /// rejoin after a drop: a new attempt (seen live).
  final bool joining;
  const MissionLoading(super.secs,
      {required this.nodeId,
      required this.elite,
      this.hub = false,
      this.variant,
      this.joining = false,
      required this.host});
}

/// `Lobby::Host_StartMatch: launching level for X (<path>)` or
/// `FrameworkCmd::OpenLevel - <path>` (the ship itself is excluded).
class MissionLevelOpened extends WarframeLogEvent {
  final String levelPath;

  /// From Host_StartMatch's "launching level for <name> (": the node it
  /// names (`SolNode26`, `CetusHub4`), its raw suffix, and whether that is
  /// a hub (`CetusHub4_HUB`). Cetus logs no json pick at all (seen live),
  /// so this is the only node it gets. Null for `FrameworkCmd::OpenLevel`.
  final String? launchNodeId;
  final String? launchVariant;
  final bool launchHub;
  const MissionLevelOpened(super.secs, this.levelPath,
      {this.launchNodeId, this.launchVariant, this.launchHub = false});
}

/// `Init town game rules - hub level name: CetusHub4_HUB` (seen live): the
/// level that just loaded is a hub.
class HubEntered extends WarframeLogEvent {
  const HubEntered(super.secs);
}

/// `ThemedSquadOverlay.lua: Mission name: VENUS JUNCTION (Earth)` — the
/// game's own display title for the mission about to launch, e.g.
/// `Telesto (Saturn) - INVASION (Grineer)` (verified on a real log). Logged
/// just BEFORE the level opens. Covers nodes WFCD has no entry for
/// (junctions are `EarthToVenusJunction`, not a SolNode id).
class MissionNamed extends WarframeLogEvent {
  final String name;
  const MissionNamed(super.secs, this.name);
}

/// `Loading game rules: <rules>`. `LotusRankUpGameRules` marks a Mastery
/// Rank test, which ALSO logs `Mission Succeeded` + `GiveMissionRewards`
/// (verified on a real log) and must not count as a mission.
class GameRulesLoaded extends WarframeLogEvent {
  final String rules;
  const GameRulesLoaded(super.secs, this.rules);
}

/// `MISSION_SCORE SolNode26 0x0009FD3E` (Sys, right after a success) and
/// `SyncAutoPopulatedConsumables for mission MT_DEFENSE with location
/// SolNode26` (during load), both seen on a real log. Fallbacks that name
/// the node when nothing earlier did; never a mission start on their own.
class MissionNodeHint extends WarframeLogEvent {
  final String nodeId;
  final String? missionType;
  const MissionNodeHint(super.secs, {required this.nodeId, this.missionType});
}

/// `OnStateStarted, mission type=<MT_...>`.
class MissionTypeStarted extends WarframeLogEvent {
  final String missionType;
  const MissionTypeStarted(super.secs, this.missionType);
}

/// A line ending `Mission Succeeded`.
class MissionSucceeded extends WarframeLogEvent {
  const MissionSucceeded(super.secs);
}

/// `EndOfMatch.lua: Mission Failed`.
class MissionFailed extends WarframeLogEvent {
  const MissionFailed(super.secs);
}

/// `TopMenu.lua: Abort: <reason>` (except aborts "in hub").
class MissionAborted extends WarframeLogEvent {
  const MissionAborted(super.secs);
}

/// `ExtractionTimer.lua: EOM: All players extracting`.
class PlayersExtracting extends WarframeLogEvent {
  const PlayersExtracting(super.secs);
}

/// A line ending `GiveMissionRewards. success=true`.
class MissionRewardsGiven extends WarframeLogEvent {
  const MissionRewardsGiven(super.secs);
}

/// A line ending `ReturnedToShip`, or `FrameworkCmd::OpenLevel` of the
/// player's ship (the real log shows only the latter after a mission).
class ReturnedToShip extends WarframeLogEvent {
  const ReturnedToShip(super.secs);
}

/// `VoidProjections: <24 hex account id> gets reward <item>` — one line PER
/// SQUAD MEMBER, so [accountId] must be compared with the player's own id
/// before treating it as theirs.
class RelicRewardLine extends WarframeLogEvent {
  final String accountId;
  final String item;
  const RelicRewardLine(super.secs,
      {required this.accountId, required this.item});
}

/// A defense / loop-defense wave started.
class DefenseWave extends WarframeLogEvent {
  final int wave;
  const DefenseWave(super.secs, this.wave);
}

/// An endless-mission reward tier (survival, defense, disruption,
/// excavation, defection...).
class RotationReward extends WarframeLogEvent {
  const RotationReward(super.secs);
}

/// The "Are you sure you want to accept this trade?" confirmation.
/// [offered]/[received]/[partner] are parsed from the English text and are
/// empty/null in other languages; [description] always holds the raw text.
class TradeProposed extends WarframeLogEvent {
  final String description;
  final String? partner;
  final List<String> offered;
  final List<String> received;
  const TradeProposed(
    super.secs, {
    required this.description,
    this.partner,
    this.offered = const [],
    this.received = const [],
  });
}

/// `Dialog::SendResult(4)` (OK/accept) or `(5)` (cancel) — answers the
/// most recent dialog.
class DialogAnswered extends WarframeLogEvent {
  final bool accepted;
  const DialogAnswered(super.secs, {required this.accepted});
}

/// Recognizes one logical [line], or returns null.
WarframeLogEvent? classifyEeLogLine(EeLogLine line) {
  final s = line.secs;
  final m = line.message;

  if (m.startsWith('Current time: ')) return _sessionStarted(s, m);
  if (m.startsWith('Main Shutdown Complete')) return SessionEnded(s);

  final login = _loggedIn.firstMatch(m);
  if (login != null) return LoggedIn(s, login.group(1)!);

  if (m.startsWith('Set squad mission:')) return _missionSelected(s, m);

  if (m.contains('Lobby::Host_StartMatch: launching level for ')) {
    final path = _hostStartPath(m);
    if (path == null) return null;
    final launch = _launchName(m);
    final n = launch == null ? null : _parseNodeName(launch);
    return MissionLevelOpened(s, path,
        launchNodeId: n?.node,
        launchVariant: n?.variant,
        launchHub: n?.hub ?? false);
  }
  if (m.contains('Init town game rules - hub level name:')) {
    return HubEntered(s);
  }
  const openLevel = 'FrameworkCmd::OpenLevel - ';
  if (m.startsWith(openLevel)) {
    final path = m.substring(openLevel.length).trim();
    if (path.isEmpty) return null;
    if (path.contains('PlayerShip')) return ReturnedToShip(s);
    return MissionLevelOpened(s, path);
  }

  const missionName = 'ThemedSquadOverlay.lua: Mission name: ';
  final nameAt = m.indexOf(missionName);
  if (nameAt >= 0) {
    final name = m.substring(nameAt + missionName.length).trim();
    return name.isEmpty ? null : MissionNamed(s, name);
  }
  const rules = 'Loading game rules: ';
  if (m.startsWith(rules)) {
    final name = m.substring(rules.length).trim();
    return name.isEmpty ? null : GameRulesLoaded(s, name);
  }

  if (m.startsWith('MISSION_SCORE ')) {
    final node = m.substring('MISSION_SCORE '.length).trim().split(' ').first;
    return node.isEmpty ? null : MissionNodeHint(s, nodeId: node);
  }
  final consumables = _consumables.firstMatch(m);
  if (consumables != null) {
    return MissionNodeHint(s,
        nodeId: consumables.group(2)!, missionType: consumables.group(1));
  }

  final loading = _missionLoading(s, m);
  if (loading != null) return loading;

  const stateStarted = 'OnStateStarted, mission type=';
  final typeAt = m.indexOf(stateStarted);
  if (typeAt >= 0) {
    final type = m.substring(typeAt + stateStarted.length).trim().split(' ');
    if (type.first.isNotEmpty) return MissionTypeStarted(s, type.first);
  }

  // Dialogs before the generic suffix checks: a trade description could in
  // principle end with anything.
  final dialogAt = m.indexOf('Dialog.lua: Dialog::');
  if (dialogAt >= 0) {
    return _dialog(s, m.substring(dialogAt + 'Dialog.lua: Dialog::'.length));
  }

  if (m.endsWith('Mission Succeeded')) return MissionSucceeded(s);
  if (m.endsWith('EndOfMatch.lua: Mission Failed')) return MissionFailed(s);
  final abortAt = m.indexOf('TopMenu.lua: Abort: ');
  if (abortAt >= 0) {
    final reason = m.substring(abortAt + 'TopMenu.lua: Abort: '.length);
    return reason.startsWith('in hub') ? null : MissionAborted(s);
  }
  if (m.endsWith('ExtractionTimer.lua: EOM: All players extracting')) {
    return PlayersExtracting(s);
  }
  if (m.endsWith('GiveMissionRewards. success=true')) {
    return MissionRewardsGiven(s);
  }
  if (m.endsWith('ReturnedToShip')) return ReturnedToShip(s);

  final relic = _relicReward.firstMatch(m);
  if (relic != null) {
    return RelicRewardLine(s,
        accountId: relic.group(1)!, item: relic.group(2)!);
  }

  for (final marker in _waveMarkers) {
    final at = m.indexOf(marker);
    if (at < 0) continue;
    final n = _leadingInt.firstMatch(m.substring(at + marker.length));
    return n == null ? null : DefenseWave(s, int.parse(n.group(1)!));
  }
  if (_rotationMarkers.any(m.contains)) return RotationReward(s);

  return null;
}

final _loggedIn = RegExp(r'^Logged in\s+([^\s(]+)');
final _relicReward =
    RegExp(r'VoidProjections: ([0-9a-f]{24}) gets reward (\S+)$');
final _leadingInt = RegExp(r'^\s*(\d+)');
final _consumables = RegExp(
    r'SyncAutoPopulatedConsumables for mission (\S+) with location (\S+)');

const _waveMarkers = [
  'WaveDefend.lua: Starting wave ',
  'WaveDefend.lua: Defense wave: ',
  'LoopDefend.lua: Loop Defense wave: ',
];

const _rotationMarkers = [
  'SurvivalMission.lua: Survival: Gave reward tier ',
  'Disruption: State change: ARTIFACT_ROUND_DONE',
  'Disruption: Endless mission reward given',
  'ZarimanSurvivalMission.lua: Gave reward tier',
  // Once per Defense reward screen (verified live: 3 screens, 3 lines, in
  // a 9-wave Lith). NOT `DefenseReward.lua: DBG: HudVis 1`, which also
  // fires each time the HUD is re-shown after the screen closes.
  'Created /Lotus/Interface/DefenseReward.swf',
  'ColonistRescueMission.lua: Defection: Reward ',
  'ExcavationMission.lua: Survival: Gave reward tier ',
];

const _months = {
  'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6, //
  'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12,
};

// asctime-style: `Sun Nov 29 14:25:55 2026` (day may be space-padded).
final _asctime = RegExp(
    r'[A-Za-z]{3} ([A-Za-z]{3}) +(\d{1,2}) (\d{2}):(\d{2}):(\d{2}) (\d{4})');

DateTime? _parseAsctime(String text, {required bool utc}) {
  final m = _asctime.firstMatch(text);
  if (m == null) return null;
  final month = _months[m.group(1)!];
  if (month == null) return null;
  final parts = [for (var i = 2; i <= 6; i++) int.parse(m.group(i)!)];
  final (day, h, min, sec, year) =
      (parts[0], parts[1], parts[2], parts[3], parts[4]);
  return utc
      ? DateTime.utc(year, month, day, h, min, sec)
      : DateTime(year, month, day, h, min, sec);
}

SessionStarted? _sessionStarted(double s, String m) {
  final body = m.substring('Current time: '.length);
  final utcAt = body.indexOf('[UTC: ');
  final local =
      _parseAsctime(utcAt < 0 ? body : body.substring(0, utcAt), utc: false);
  final utc =
      utcAt < 0 ? null : _parseAsctime(body.substring(utcAt), utc: true);
  if (local == null || utc == null) return null;
  return SessionStarted(s, utc: utc, local: local);
}

/// `SolNode104_InvasionDefender` -> node `SolNode104` (what WFCD knows),
/// the raw suffix as [variant] (seen live: `InvasionDefender`, `HUB`;
/// Merframe: `EliteAlert`, `ActiveMission`), Steel Path flag, and whether
/// the name is a hub (`SolarisUnitedHub1_HUB` = Fortuna).
({String node, String? variant, bool elite, bool hub}) _parseNodeName(
    String name) {
  final underscore = name.indexOf('_');
  if (underscore < 0) {
    return (node: name, variant: null, elite: false, hub: false);
  }
  final suffix = name.substring(underscore + 1);
  return (
    node: name.substring(0, underscore),
    variant: suffix.isEmpty ? null : suffix,
    elite: suffix == 'EliteAlert',
    hub: suffix.toUpperCase() == 'HUB',
  );
}

WarframeLogEvent? _missionSelected(double s, String m) {
  final json = m.substring('Set squad mission:'.length).trim();
  if (json.isEmpty) return MissionSelected(s);
  try {
    final wire = jsonDecode(json);
    if (wire is! Map) return null;
    final name = wire['name'];
    final tier = wire['voidTier'];
    final voidTier = tier is String && tier.isNotEmpty ? tier : null;
    if (name is! String || name.isEmpty) {
      return MissionSelected(s, voidTier: voidTier);
    }
    final n = _parseNodeName(name);
    return MissionSelected(s,
        nodeId: n.node,
        elite: n.elite,
        hub: n.hub,
        variant: n.variant,
        voidTier: voidTier);
  } on FormatException {
    return null;
  }
}

String? _launchName(String m) {
  final after = m.substring(m.indexOf('launching level for ') + 20);
  final open = after.indexOf(' (');
  final name = (open < 0 ? after : after.substring(0, open)).trim();
  return name.isEmpty ? null : name;
}

String? _hostStartPath(String m) {
  final after = m.substring(m.indexOf('launching level for ') + 20);
  final open = after.indexOf('(');
  final close = after.lastIndexOf(')');
  if (open < 0 || close <= open) return null;
  return after.substring(open + 1, close);
}

MissionLoading? _missionLoading(double s, String m) {
  final host = m.contains('ThemedSquadOverlay.lua: Host loading ');
  final joining = m.contains('Client joining mission in-progress: ') ||
      m.contains('received LOAD_LEVEL message mission=');
  if (!host &&
      !m.contains('Client loaded ') &&
      !m.contains('Client joining mission in-progress: ') &&
      // A client joining through matchmaking (seen live): the only line
      // naming the node. No player names on it.
      !m.contains('received LOAD_LEVEL message mission=')) {
    return null;
  }
  final start = m.indexOf('{');
  if (start < 0) return null;
  final end = m.indexOf('}', start);
  if (end < 0) return null;
  try {
    final wire = jsonDecode(m.substring(start, end + 1));
    final name = wire is Map ? wire['name'] : null;
    if (name is! String || name.isEmpty) return null;
    final n = _parseNodeName(name);
    return MissionLoading(s,
        nodeId: n.node,
        elite: n.elite,
        hub: n.hub,
        variant: n.variant,
        joining: joining,
        host: host);
  } on FormatException {
    return null;
  }
}

WarframeLogEvent? _dialog(double s, String call) {
  if (call.startsWith('SendResult(4)')) {
    return DialogAnswered(s, accepted: true);
  }
  if (call.startsWith('SendResult(5)')) {
    return DialogAnswered(s, accepted: false);
  }
  const create = 'CreateOkCancel(description=';
  if (!call.startsWith(create)) return null;
  // A complete OK/Cancel dialog line ends with its button items; one cut off
  // mid-description is not a dialog yet.
  final buttonsAt = call.lastIndexOf(', title=');
  if (buttonsAt < 0 || !call.contains('leftItem=/Menu/Confirm_Item_Ok')) {
    return null;
  }
  final description = call.substring(create.length, buttonsAt).trim();
  if (!description.startsWith('Are you sure you want to accept this trade?')) {
    // Other locales: still a trade if the game's trade UI asked, but the
    // text is the only signal, so only English is recognized for now.
    return null;
  }
  return _parseTrade(s, description);
}

// Private-use glyphs (platform/rank icons the game appends to names).
final _privateUse = RegExp('[-]');

TradeProposed _parseTrade(double s, String description) {
  final lines = description.split('\n').map((l) => l.trim()).toList();
  final offered = <String>[];
  final received = <String>[];
  String? partner;
  var section = 0; // 0 header, 1 offering, 2 receiving
  final receiveLine = RegExp(r'^and will receive from (.+?) the following:$');
  for (final line in lines) {
    if (line.isEmpty) continue;
    if (section == 0 && line.endsWith('You are offering')) {
      section = 1;
      continue;
    }
    final r = receiveLine.firstMatch(line);
    if (r != null) {
      partner = r.group(1)!.replaceAll(_privateUse, '').trim();
      section = 2;
      continue;
    }
    if (section == 1) offered.add(line);
    if (section == 2) received.add(line);
  }
  return TradeProposed(
    s,
    description: description,
    partner: partner,
    offered: offered,
    received: received,
  );
}
