import 'dart:io';

import '../settings/app_settings.dart';
import 'game_catalog.dart';
import 'game_event_source.dart';
import 'league_event_watcher.dart';
import 'process_watcher_source.dart';
import 'steam_stats_watcher.dart';
import 'warframe_log_watcher.dart';

/// Builds the full list of [GameEventSource]s [GameRegistry] should
/// supervise: the vendor-API League integration, one generic
/// process-detection source per [popularGamesCatalog] entry, and one more
/// per user-configured [GameConfig.processMatch] override.
///
/// A pure function of [settings] — no side effects, no engine/registry
/// access — so `main.dart`'s startup wiring stays thin and this composition
/// is unit-testable without booting the app.
///
/// Sources are deduped by [GameEventSource.gameId] in the order listed
/// above (League, then catalog, then user config): if a user's per-game
/// config happens to share a gameId already covered by League or the
/// catalog, it's skipped here rather than adding a second
/// [ProcessWatcherSource] that would fight the first over the same id in
/// [GameRegistry]'s active-set bookkeeping.
///
/// The `LeagueEventWatcher()` literal here (and its twin in
/// `game_registry.dart`'s default constructor) stays hand-written rather
/// than growing a `watcherFactory` field on `GameDescriptor` (Task 21): that
/// field would pull `events/league_event_watcher.dart` into the `games/`
/// layer opposite `game_descriptor.dart`'s existing `events/game_catalog.
/// dart` dependency, for the sake of deduplicating exactly one line in two
/// places. Revisit if/when a second vendor-API integration lands — the
/// `GameEventSource` interface (ARCHITECTURE.md) is already the seam for it.
///
/// Steam wiring: unlike the retired credential-gated design (see
/// `SteamAchievementWatcher`'s doc), [SteamStatsWatcher] needs no
/// credentials to be USEFUL to construct -- it discovers local Steam
/// installs itself, and the `clipSteamAchievements` toggle (read live off
/// [settings], not snapshotted) gates emission, not construction. So it's
/// added HERE unconditionally, once, same as `LeagueEventWatcher` — no
/// "credentials entered for the first time" special case for `main.dart` to
/// handle on a later `buildSources` re-run, unlike the watcher it replaces.
///
/// Warframe: [WarframeLogWatcher] takes the catalog's `app:warframe` id
/// (process detection is delegated, so the catalog loop's dedupe skips
/// that entry) and adds EE.log history on top. [clipsDir] is where it
/// persists (`<clipsDir>/.warframe/`); without one it still detects and
/// emits but persists nothing (tests).
List<GameEventSource> buildSources(AppSettings settings,
    {Directory? clipsDir}) {
  // A removed game is not watched at all — not by its vendor integration,
  // not by process detection. Seeding `seenGameIds` with the ignored ids is
  // what enforces that: every branch below already refuses to add a source
  // for an id it has seen, so removal needs no second check per branch.
  final ignored = settings.ignoredGameIds;
  // Constructing a watcher does not start it (the registry polls; see
  // GameRegistry), so building one to read its id and then dropping it costs
  // nothing and keeps the id in one place.
  final league = LeagueEventWatcher();
  final sources = <GameEventSource>[
    if (!ignored.contains(league.gameId)) league,
    SteamStatsWatcher(settings: settings),
  ];
  final seenGameIds = {for (final s in sources) s.gameId, ...ignored};

  // ONE shared, tick-cached lister for every process watcher: without it,
  // each of the dozen+ sources spawns its own `ps`/`tasklist` every
  // supervision tick, forever.
  final lister = CachingProcessLister(const SystemProcessLister());

  if (seenGameIds.add(warframeGameId)) {
    sources.add(clipsDir == null
        ? WarframeLogWatcher(settings: settings, lister: lister)
        : WarframeLogWatcher.forClipsDir(settings, clipsDir, lister: lister));
  }

  for (final g in popularGamesCatalog) {
    if (!seenGameIds.add(g.gameId)) continue;
    sources.add(ProcessWatcherSource(
      gameId: g.gameId,
      displayName: g.displayName,
      processMatch: g.processMatch,
      lister: lister,
      countsAsPlaying: g.countsAsPlaying,
    ));
  }

  for (final cfg in settings.allConfigs) {
    final match = cfg.processMatch;
    if (match == null) continue;
    if (!seenGameIds.add(cfg.gameId)) continue;
    sources.add(ProcessWatcherSource(
      gameId: cfg.gameId,
      displayName: cfg.displayName ?? cfg.gameId,
      processMatch: match,
      lister: lister,
    ));
  }

  return sources;
}
