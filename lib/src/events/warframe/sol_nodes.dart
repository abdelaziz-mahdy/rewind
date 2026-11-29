import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'warframe_history.dart';

/// Resolves Warframe star-chart node ids (`SolNode130`) to names
/// ("Lares (Mercury)"), mission types and factions, from WFCD's community
/// `solNodes.json` (github.com/WFCD/warframe-worldstate-data, MIT).
///
/// Cached the way `DDragon` caches Riot's static data: a file in a dot-dir
/// beside the clips, fetched once and refreshed after [maxAge]. Every
/// failure (offline, GitHub down, malformed JSON) degrades to "no name":
/// callers always keep the raw node id. The network is only touched once a
/// Warframe session is actually being recorded, never for users who don't
/// play it.
class SolNodes {
  static final Uri source = Uri.https('raw.githubusercontent.com',
      '/WFCD/warframe-worldstate-data/master/data/solNodes.json');

  final Directory cacheDir;
  final Duration maxAge;
  final Future<String?> Function(Uri url) _fetchText;
  final DateTime Function() _now;

  SolNodes({
    required this.cacheDir,
    this.maxAge = const Duration(days: 7),
    Future<String?> Function(Uri url)? fetchText,
    DateTime Function()? now,
  })  : _fetchText = fetchText ?? _defaultFetchText,
        _now = now ?? DateTime.now;

  Map<String, SolNodeInfo>? _nodes;
  Future<void>? _loading;

  File get _cacheFile => File(p.join(cacheDir.path, 'solNodes.json'));

  /// Loads the cache (and refreshes it when stale or missing). Safe to call
  /// repeatedly; concurrent calls share one load.
  Future<void> ensureLoaded() => _loading ??= _load();

  /// The node's info, or null when unknown or not loaded (yet).
  SolNodeInfo? lookup(String nodeId) => _nodes?[nodeId];

  Future<void> _load() async {
    String? cached;
    var stale = true;
    try {
      final f = _cacheFile;
      if (await f.exists()) {
        cached = await f.readAsString();
        stale = _now().difference(await f.lastModified()) > maxAge;
      }
    } catch (_) {}
    if (cached != null) _nodes = parseSolNodes(cached);

    if (!stale && _nodes != null) return;
    final fresh = await _fetchText(source);
    final parsed = fresh == null ? null : parseSolNodes(fresh);
    if (parsed == null || parsed.isEmpty) return; // keep the old cache
    _nodes = parsed;
    try {
      await cacheDir.create(recursive: true);
      final tmp = File('${_cacheFile.path}.tmp');
      await tmp.writeAsString(fresh!);
      await tmp.rename(_cacheFile.path);
    } catch (_) {}
  }

  static Future<String?> _defaultFetchText(Uri url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final res = await client
          .getUrl(url)
          .then((r) => r.close())
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      return await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }
}

/// Parses WFCD's `solNodes.json` shape:
/// `{"SolNode130": {"value": "Lares (Mercury)", "enemy": "Grineer",
/// "type": "Defense"}, ...}`. Null on anything that isn't that shape.
Map<String, SolNodeInfo>? parseSolNodes(String text) {
  try {
    final j = jsonDecode(text);
    if (j is! Map) return null;
    final out = <String, SolNodeInfo>{};
    for (final entry in j.entries) {
      final v = entry.value;
      if (entry.key is! String || v is! Map) continue;
      final name = v['value'];
      if (name is! String || name.isEmpty) continue;
      final type = v['type'];
      final enemy = v['enemy'];
      out[entry.key as String] = SolNodeInfo(
        name: name,
        missionType: type is String && type.isNotEmpty ? type : null,
        faction: enemy is String && enemy.isNotEmpty ? enemy : null,
      );
    }
    return out;
  } on FormatException {
    return null;
  }
}
