import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_version.dart';
import '../log/log.dart';
import '../ui/system_settings.dart' show kRepoUrl;

/// Where the "Get <version>" buttons go. A constant, never the URL in
/// GitHub's reply: nothing that arrives over the network decides what opens.
const String kLatestReleaseUrl = '$kRepoUrl/releases/latest';

/// Tells the user when a newer Rewind exists. It only ever NOTIFIES.
///
/// Installing in place is deliberately not attempted: replacing the bundle
/// under a running app crashes it, and the CI-built macOS app is ad-hoc
/// signed, so an unattended swap would silently cost the user their Screen
/// Recording permission.
///
/// One unauthenticated GET to GitHub's public releases API, at launch and
/// then once a day, carrying nothing about the user. Off entirely when
/// `AppSettings.checkForUpdates` is off. Every failure (offline, rate
/// limited, unexpected JSON) means "no news" and is only logged.
class UpdateChecker {
  static final Uri source = Uri.https(
      'api.github.com', '/repos/abdelaziz-mahdy/rewind/releases/latest');

  final bool Function() enabled;
  final String currentVersion;
  final Duration interval;
  final Future<String?> Function(Uri url) _fetchText;

  UpdateChecker({
    required this.enabled,
    this.currentVersion = kAppVersion,
    this.interval = const Duration(hours: 24),
    Future<String?> Function(Uri url)? fetchText,
  }) : _fetchText = fetchText ?? _defaultFetchText;

  /// The newer version (`0.2.9`), or null when there is none to offer.
  final ValueNotifier<String?> available = ValueNotifier(null);

  Timer? _timer;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => unawaited(check()));
    unawaited(check());
  }

  bool? _wasEnabled;

  /// Call when settings change: turning the check off withdraws the notice,
  /// turning it on checks right away.
  void settingsChanged() {
    final on = enabled();
    if (on == _wasEnabled) return;
    unawaited(check());
  }

  Future<void> check() async {
    _wasEnabled = enabled();
    if (!enabled()) {
      available.value = null;
      return;
    }
    final latest = parseLatestVersion(await _fetchText(source));
    // Turned off while the request was in flight.
    if (!enabled() || latest == null) return;
    final newer = isNewerVersion(latest, than: currentVersion);
    if (newer && available.value != latest) {
      talker.info('Update available: $latest (running $currentVersion)');
    }
    available.value = newer ? latest : null;
  }

  void dispose() {
    _timer?.cancel();
    available.dispose();
  }

  static Future<String?> _defaultFetchText(Uri url) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(url);
      request.headers.set('Accept', 'application/vnd.github+json');
      final res = await request.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        talker.info('Update check: GitHub answered ${res.statusCode}');
        return null;
      }
      return await res
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
    } catch (err) {
      talker.info('Update check failed: $err');
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

final _version = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$');

/// The `x.y.z` in a GitHub "latest release" reply, or null for anything
/// else: a draft, a pre-release, an odd tag, or not that JSON at all.
String? parseLatestVersion(String? body) {
  if (body == null) return null;
  try {
    final j = jsonDecode(body);
    if (j is! Map || j['draft'] == true || j['prerelease'] == true) return null;
    final tag = j['tag_name'];
    final m = tag is String ? _version.firstMatch(tag) : null;
    return m == null ? null : '${m[1]}.${m[2]}.${m[3]}';
  } on FormatException {
    return null;
  }
}

/// Numeric, part by part: 0.10.0 is newer than 0.9.9.
bool isNewerVersion(String version, {required String than}) {
  final a = _version.firstMatch(version);
  final b = _version.firstMatch(than);
  if (a == null || b == null) return false;
  for (var i = 1; i <= 3; i++) {
    final d = int.parse(a[i]!) - int.parse(b[i]!);
    if (d != 0) return d > 0;
  }
  return false;
}
