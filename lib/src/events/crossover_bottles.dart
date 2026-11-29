import 'dart:io';

import 'package:path/path.dart' as p;

/// `~/Library/Application Support/CrossOver/Bottles` — where CrossOver
/// keeps every bottle (one independent Wine prefix each) on macOS.
String crossOverBottlesDir(String homeDir) => p.posix
    .join(homeDir, 'Library', 'Application Support', 'CrossOver', 'Bottles');

/// Every bottle directory on this machine, or none when CrossOver isn't
/// installed or the folder can't be listed. Never throws.
///
/// Shared by every integration that reads a Windows game's files out of a
/// bottle (Steam's `loginusers.vdf`/stats cache, Warframe's `EE.log`), so
/// none of them hard-codes a bottle name.
List<String> listCrossOverBottles(String homeDir) =>
    _subdirs(crossOverBottlesDir(homeDir));

/// The Windows user profile directories inside [bottlePath]
/// (`drive_c/users/<name>`), skipping Wine's shared `Public` profile.
/// CrossOver names the user `crossover`, but nothing here assumes it.
List<String> listBottleUserProfiles(String bottlePath) => [
      for (final dir in _subdirs(p.join(bottlePath, 'drive_c', 'users')))
        if (p.basename(dir).toLowerCase() != 'public') dir,
    ];

List<String> _subdirs(String path) {
  final dir = Directory(path);
  try {
    if (!dir.existsSync()) return const [];
    return [
      for (final entry in dir.listSync())
        if (entry is Directory) entry.path,
    ]..sort();
  } catch (_) {
    return const [];
  }
}
