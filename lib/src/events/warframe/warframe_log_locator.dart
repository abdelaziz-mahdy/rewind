import 'dart:io';

import 'package:path/path.dart' as p;

import '../crossover_bottles.dart';

/// Every place Warframe's `EE.log` can live on this kind of machine, most
/// specific first. Pure given its inputs, so tests pin each platform.
///
/// - Windows: `%LOCALAPPDATA%\Warframe\EE.log`.
/// - macOS (CrossOver): `<bottle>/drive_c/users/<user>/AppData/Local/
///   Warframe/EE.log` for EVERY bottle and user — never a hard-coded
///   bottle or user name.
/// - Linux (Steam Proton, app 230410): the prefix's `steamuser` profile.
List<String> warframeLogCandidates({
  required String homeDir,
  required bool isMacOS,
  required bool isWindows,
  required bool isLinux,
  String? localAppData,
  List<String> Function()? listBottleUserDirs,
}) {
  if (isWindows) {
    final base = localAppData;
    if (base == null || base.isEmpty) return const [];
    return ['$base\\Warframe\\EE.log'];
  }
  if (isMacOS) {
    return [
      for (final user in listBottleUserDirs?.call() ?? const <String>[])
        p.posix.join(user, 'AppData', 'Local', 'Warframe', 'EE.log'),
    ];
  }
  if (isLinux) {
    return [
      for (final steam in ['.steam/steam', '.local/share/Steam'])
        p.posix.join(
            homeDir,
            steam,
            'steamapps',
            'compatdata',
            '230410',
            'pfx',
            'drive_c',
            'users',
            'steamuser',
            'AppData',
            'Local',
            'Warframe',
            'EE.log'),
    ];
  }
  return const [];
}

/// The real, this-machine EE.log: the most recently modified existing
/// candidate (several bottles may each have an old one), or null.
String? locateWarframeLogOnThisMachine() {
  final home = Platform.isWindows
      ? (Platform.environment['USERPROFILE'] ?? '')
      : (Platform.environment['HOME'] ?? '');
  final candidates = warframeLogCandidates(
    homeDir: home,
    isMacOS: Platform.isMacOS,
    isWindows: Platform.isWindows,
    isLinux: Platform.isLinux,
    localAppData: Platform.environment['LOCALAPPDATA'],
    listBottleUserDirs: () => [
      for (final bottle in listCrossOverBottles(home))
        ...listBottleUserProfiles(bottle),
    ],
  );
  return newestExisting(candidates);
}

/// The most recently modified path in [paths] that exists, or null.
String? newestExisting(List<String> paths) {
  String? best;
  DateTime? bestTime;
  for (final path in paths) {
    try {
      final f = File(path);
      if (!f.existsSync()) continue;
      final t = f.lastModifiedSync();
      if (bestTime == null || t.isAfter(bestTime)) {
        best = path;
        bestTime = t;
      }
    } catch (_) {}
  }
  return best;
}
