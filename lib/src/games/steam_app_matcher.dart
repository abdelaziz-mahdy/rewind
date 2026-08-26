import '../settings/game_config.dart';

/// Maps Steam's display name for a running game (from its appmanifest — see
/// `SteamIconResolver.nameForAppId`) to a configured game's id, so a Steam
/// achievement that fires while the coordinator has no active game still
/// lands in the right group instead of a raw `steam:<appid>` bucket (which
/// split one game's clips across two sidebar entries — seen live
/// 2026-08-25, Golf With Your Friends).
///
/// Matching is case- and punctuation-insensitive against each config's
/// display name, falling back to its `app:`-style gameId slug. Configs whose
/// id is itself a `steam:` placeholder are never match targets. Null when
/// nothing matches — the caller keeps its `steam:<appid>` fallback.
String? gameIdForSteamName(String? steamName, Iterable<GameConfig> configs) {
  if (steamName == null) return null;
  final wanted = _norm(steamName);
  if (wanted.isEmpty) return null;
  for (final config in configs) {
    if (config.gameId.startsWith('steam:')) continue;
    final display = config.displayName;
    if (display != null && _norm(display) == wanted) return config.gameId;
    final slug = config.gameId.contains(':')
        ? config.gameId.substring(config.gameId.indexOf(':') + 1)
        : config.gameId;
    if (_norm(slug) == wanted) return config.gameId;
  }
  return null;
}

/// Same normalization as `SteamIconResolver`'s install-dir matching:
/// lowercase, alphanumerics only (`R.E.P.O.` ~ `repo`).
String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
