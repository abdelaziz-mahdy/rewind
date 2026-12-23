import '../events/game_catalog.dart';
import '../ui/capture_app_match.dart' show slugify;
import 'app_settings.dart';
import 'game_config.dart';

/// Folds games the user added via "Add game" into a catalog entry that
/// now covers them, so one game never splits into two rows.
///
/// Before Warframe had a catalog entry, adding it from Add game minted
/// `app:warframe_x64` (from the exe name) with processMatch `Warframe.x64`.
/// The catalog now owns `app:warframe` with that same needle; left alone,
/// both would detect the same process and the clips would sit under two
/// ids. This moves such a config to the catalog id and returns
/// `{oldId: catalogId}` so the caller can re-home clips
/// (`ClipLibrary.reassignGameIds`) and persist settings.
///
/// Deliberately narrow: a learned config only moves when its processMatch
/// EQUALS the catalog needle (case-insensitive, optional `.exe`). A
/// substring would fold distinct games together — "Minecraft Dungeons"
/// contains the catalog's `minecraft` needle.
///
/// Merge rules:
/// - No config yet under the catalog id: the old one's capture settings
///   (buffer, delay, auto-clip, full session, icon) move over. Its
///   processMatch is dropped (the catalog supplies one), and so is a
///   displayName that is just the exe name — anything else is a rename the
///   user typed and is kept. Event kinds become old ∪ defaults: a
///   process-only game never emitted an event, so its stored list never did
///   anything, and the integration's new kinds should start on.
/// - A catalog config already exists: it wins; only a missing icon is
///   filled from the old one.
/// - A removed (ignored) learned id makes the catalog id removed too.
///   Removing a game deletes its config, so that id is usually all that is
///   left; it is matched by the slug `gameIdForApp` minted it from.
Map<String, String> migrateLearnedAppsToCatalog(
  AppSettings settings, {
  List<CatalogGame> catalog = popularGamesCatalog,
}) {
  final catalogIds = {for (final g in catalog) g.gameId};
  final moved = <String, String>{};
  for (final old in settings.allConfigs.toList()) {
    if (!old.gameId.startsWith('app:') || catalogIds.contains(old.gameId)) {
      continue;
    }
    final needle = old.processMatch;
    if (needle == null) continue;
    final target = _catalogFor(needle, catalog);
    if (target == null) continue;
    moved[old.gameId] = target.gameId;

    final existing =
        settings.allConfigs.where((c) => c.gameId == target.gameId).firstOrNull;
    if (existing == null) {
      final defaults = GameConfig(gameId: target.gameId).enabledEvents;
      final rename = old.displayName;
      settings.setConfig(GameConfig(
        gameId: target.gameId,
        bufferSeconds: old.bufferSeconds,
        postEventSeconds: old.postEventSeconds,
        autoClip: old.autoClip,
        recordFullSession: old.recordFullSession,
        enabledEvents: {...old.enabledEvents, ...defaults},
        displayName:
            rename == null || rename.trim().isEmpty || _sameExe(rename, needle)
                ? null
                : rename,
        iconPath: old.iconPath,
        iconIsUserChosen: old.iconIsUserChosen,
      ));
    } else if (existing.iconPath == null && old.iconPath != null) {
      existing
        ..iconPath = old.iconPath
        ..iconIsUserChosen = old.iconIsUserChosen;
    }
    settings.removeConfig(old.gameId);
    if (settings.ignoredGameIds.remove(old.gameId)) {
      settings.ignoredGameIds.add(target.gameId);
    }
  }
  for (final id in settings.ignoredGameIds.toList()) {
    if (!id.startsWith('app:') || catalogIds.contains(id)) continue;
    final target = catalog
        .where((g) => _learnedIds(g.processMatch).contains(id))
        .firstOrNull;
    if (target == null) continue;
    moved[id] = target.gameId;
    settings.ignoredGameIds
      ..remove(id)
      ..add(target.gameId);
  }
  return moved;
}

/// The ids "Add game" could have minted for a process named [processMatch],
/// with and without its `.exe`.
Set<String> _learnedIds(String processMatch) {
  final stem = _stem(processMatch);
  return {'app:${slugify(stem)}', 'app:${slugify('$stem.exe')}'};
}

CatalogGame? _catalogFor(String processMatch, List<CatalogGame> catalog) {
  for (final g in catalog) {
    if (_sameExe(processMatch, g.processMatch)) return g;
  }
  return null;
}

bool _sameExe(String a, String b) => _stem(a) == _stem(b);

String _stem(String s) {
  final lower = s.trim().toLowerCase();
  return lower.endsWith('.exe') ? lower.substring(0, lower.length - 4) : lower;
}
