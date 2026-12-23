import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../app_version.dart';
import '../clip/clip.dart';
import '../clip/clip_library.dart';
import '../clip/clips_dir.dart';
import '../events/warframe/warframe_history_reader.dart';
import '../events/warframe_log_watcher.dart' show warframeGameId;
import '../update/update_checker.dart' show kLatestReleaseUrl;
import '../events/game_catalog.dart'
    show derivedDisplayNameFor, isGameRenameable;
import '../events/game_event.dart';
import '../events/steam_account_locator.dart';
import '../hotkey/key_capture.dart';
import '../log/log.dart';
import '../obs/app_info.dart';
import '../obs/audio_input_info.dart';
import '../obs/display_info.dart';
import '../settings/app_settings.dart';
import '../settings/game_config.dart';
import '../settings/video_preset.dart';
import 'game_directory.dart';
import 'onboarding_screen.dart';
import 'system_settings.dart';
import 'theme.dart';
import 'widgets/clip_tile.dart' show formatSize;
import 'widgets/event_matrix.dart';
import 'widgets/game_tile_avatar.dart';
import 'widgets/mic_test_meter.dart';

/// Full-page Settings (the research-locked "variant G" design, see
/// docs/superpowers/specs — settings covers the whole window; its own left
/// sidebar (§`_SettingsSidebar`) is the ONLY navigation while it's open, the
/// app rail is hidden by the caller (`shell.dart`)). One GENERAL section
/// (Capture / Hotkeys / Storage / About), plus one MY GAMES page per
/// [gameEntries] entry ([_GameSettingsPage]) — overrides for that game only,
/// everything else falling back to the GENERAL Capture page's defaults.
///
/// `onChanged` is called with the (mutated in place) [AppSettings] whenever
/// a field commits a valid value — the caller persists it and rebinds the
/// hotkey / re-targets the capture engine.
class SettingsScreen extends StatefulWidget {
  final AppSettings settings;
  final Future<void> Function(AppSettings) onChanged;

  /// Connected displays the user can pick as the capture source. The
  /// "Capture display" row is hidden entirely when this is empty.
  final List<DisplayInfo> displays;

  /// Applications with at least one on-screen window, as an alternative
  /// capture target to a whole display. The "Capture application" dropdown
  /// is hidden entirely when this is empty. Defaults to empty so existing
  /// callers/tests that don't care about app capture don't need to wire it.
  final List<AppInfo> capturableApps;

  /// Audio INPUT devices (microphones) the user can pick as the mic source.
  /// The "Microphone" sub-row under "Record my microphone" is hidden
  /// entirely when this is empty (honest degradation on platforms where
  /// enumeration isn't implemented yet — see `CaptureEngine.listAudioInputs`).
  /// Defaults to empty so existing callers/tests that don't care about mic
  /// device picking don't need to wire it.
  final List<AudioInputInfo> audioInputs;

  /// Toggles live mic monitoring (through the speakers/headphones) while
  /// the user tunes the mic-volume slider — called with `true`/`false` by
  /// the "listen" button (see `CaptureEngine.setMicMonitoring`). Engine-only,
  /// transient state: never persisted, so this bypasses [onChanged] entirely,
  /// the same way `onSetCaptureApp` bypasses it for a live-only capture
  /// target. Optional so existing callers/tests that don't care about
  /// monitoring don't need to wire it (the button still renders but no-ops).
  final void Function(bool enabled)? onSetMicMonitoring;

  /// Returns the engine's current live audio levels JSON (see
  /// `CaptureEngine.audioLevelsJson`), polled by the mic-test meter while a
  /// test runs. Optional so existing callers/tests that don't wire it keep
  /// working — the meter then reports levels as unavailable.
  final String? Function()? audioLevels;

  /// Takes/releases the shim's mic hold around a mic test (see
  /// `CaptureEngine.setMicHold`) — capture releases the microphone while
  /// suspended, so the meter needs it back for the duration of a test.
  final void Function(bool hold)? onMicHold;

  /// Called with `true` when the hotkey recorder starts listening and
  /// `false` whenever it stops (a captured combo, Escape, clicking away, or
  /// the field being torn down mid-record) — so the caller can suspend the
  /// live system-wide hotkey while recording. Without this, the
  /// currently-bound combo stays live during recording: pressing it
  /// mid-record both fires a spurious save and, since the OS owns it at
  /// system scope, may never reach this widget at all — making it
  /// impossible to re-record the hotkey currently in use.
  ///
  /// On a successful capture, [onChanged] (which mutates `settings.hotkey`
  /// synchronously before doing anything async) is always called *before*
  /// this callback fires with `false`. A caller that re-binds off the live
  /// `settings` object — as `onChanged` itself typically also does — will
  /// therefore see the newly-captured value on both calls, not a stale one;
  /// the extra bind is redundant but harmless (re-registering the same
  /// combo twice), not a "rebind the old value over the new one" bug.
  /// Optional so existing callers/tests don't need to wire it.
  final Future<void> Function(bool recording)? onHotkeyRecording;

  /// The clip library, for the Storage section's live usage readout
  /// ("31 clips · 1.2 GB"). Optional — tests and callers that don't care
  /// about storage just lose the readout, not the section.
  final ClipLibrary? library;

  /// Runs the retention policy over the library NOW (the same enforcement
  /// the app runs after saves and on its periodic sweep) and returns the
  /// clips it removed, so the Storage page can report what a "Clean up now"
  /// actually freed. Optional — the row is absent when not wired (tests,
  /// callers without a StorageManager).
  final Future<List<Clip>> Function()? onCleanUpStorage;

  /// Current size of the diagnostic logs (see `logsUsage`), for the Storage
  /// page's readout. Optional — a caller without a logs directory (tests)
  /// just doesn't render the line.
  final ({int files, int bytes}) Function()? logsUsage;

  /// Removes a game: forgets its config and stops detecting it, optionally
  /// deleting its clips too (see `_RemoveGame`). Null hides the control.
  final void Function(String gameId, {required bool deleteClips})? onRemoveGame;

  /// The round ✕ button's action: returns to whatever destination was
  /// showing before Settings was opened. Optional so existing callers/tests
  /// that don't care about closing don't need to wire it — the button still
  /// renders (it's a fixed part of the full-page chrome) but no-ops.
  final VoidCallback? onClose;

  /// The MY GAMES sidebar section's rows, one per entry, in the exact order
  /// shown — build with `buildGameDirectory(...)` the same way the rail
  /// does (see `game_directory.dart`'s doc on the League two-gameId merge)
  /// so the two navs never disagree on naming/icons/ordering. Empty (the
  /// default) hides the MY GAMES header entirely rather than showing it
  /// with nothing under it.
  final List<GameEntry> gameEntries;

  /// When set to a [gameEntries] id, Settings opens directly on that game's
  /// page instead of the default Capture page — used by the game hub's
  /// summary card to jump straight to "this game's overrides". Ignored (falls
  /// back to Capture) if it doesn't match any [gameEntries] entry.
  final String? initialGameId;

  /// When set (and [initialGameId] is not), Settings opens directly on this
  /// GENERAL sidebar tab -- the `settingsTab:<id>` key suffix, e.g.
  /// `"Steam"` (see `_SettingsSidebar._items`) -- instead of the default
  /// Capture page. Ignored if it doesn't match any tab id.
  final String? initialTab;

  /// The live `SteamStatsWatcher.status` notifier, for the Steam page's
  /// status line. A keyless watcher exists unconditionally in production
  /// (see `source_builder.dart`), so this is only ever null in a test that
  /// doesn't bother wiring one -- the page falls back to a plain idle line
  /// either way (see `_steamPage`'s doc).
  final ValueListenable<String?>? steamStatus;

  /// The newer version to offer on About, null when there is none (see
  /// `UpdateChecker.available`).
  final ValueListenable<String?>? updateAvailable;

  /// The recorder chip (see `RecorderButton`), pinned at the top of this
  /// screen's own sidebar. Settings covers the whole window, so without it
  /// the one screen most likely to be opened MID-MATCH would be the one
  /// screen that hides whether anything is recording.
  final Widget? recorder;

  /// Looks up this machine's local Steam accounts (`loginusers.vdf`), for
  /// the Steam page's SteamID auto-detect -- see `steam_account_locator.
  /// dart`. Defaults to the real, this-machine lookup
  /// (`locateSteamAccountsOnThisMachine`); tests inject a fake so detection
  /// is hermetic (no real filesystem paths touched).
  final Future<List<SteamAccountEntry>> Function()? steamAccountLocator;

  /// Past Warframe sessions, for suggesting the player's account id. Null
  /// (the app) reads them from [library]'s folder; tests pass their own.
  final Future<List<WarframeSessionRecord>> Function()? loadWarframeHistory;

  const SettingsScreen({
    required this.settings,
    required this.onChanged,
    required this.displays,
    this.capturableApps = const [],
    this.audioInputs = const [],
    this.onSetMicMonitoring,
    this.audioLevels,
    this.onMicHold,
    this.onHotkeyRecording,
    this.library,
    this.onCleanUpStorage,
    this.logsUsage,
    this.onRemoveGame,
    this.onClose,
    this.gameEntries = const [],
    this.initialGameId,
    this.initialTab,
    this.steamStatus,
    this.updateAvailable,
    this.recorder,
    this.steamAccountLocator,
    this.loadWarframeHistory,
    super.key,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

/// The sidebar's GENERAL section ids — also the `settingsTab:<id>` key
/// suffix, kept as "Hotkey" (singular) even though its label is "Hotkeys" to
/// minimize churn against the pre-redesign key.
enum _SettingsPage { capture, hotkey, storage, steam, about }

/// Maps a page to its `settingsTab:<id>` id -- the same string
/// `SettingsScreen.initialTab` is matched against, so a caller (and a test)
/// can select a page with the exact id `_SettingsSidebar._items` renders.
extension on _SettingsPage {
  String get tabId => switch (this) {
        _SettingsPage.capture => 'Capture',
        _SettingsPage.hotkey => 'Hotkey',
        _SettingsPage.storage => 'Storage',
        _SettingsPage.steam => 'Steam',
        _SettingsPage.about => 'About',
      };
}

class _SettingsScreenState extends State<SettingsScreen> {
  late int _bufferSeconds;
  late bool _customBuffer;
  late final TextEditingController _customBufferController;
  late final TextEditingController _maxStorageController;
  late final TextEditingController _maxAgeController;
  late final TextEditingController _logRetentionController;
  late final FocusNode _maxStorageFocus;
  late final FocusNode _maxAgeFocus;
  late final FocusNode _logRetentionFocus;
  late final TextEditingController _steamIdController;
  late final TextEditingController _steamApiKeyController;
  late final FocusNode _steamIdFocus;
  late final FocusNode _steamApiKeyFocus;

  /// Whether the Steam page's local-account auto-detect has run once
  /// automatically already this session -- guards [_scheduleSteamDetect] so
  /// re-selecting the tab doesn't re-scan every time; the "Detect" button
  /// bypasses this and always re-runs (see [_detectSteamAccounts]).
  bool _steamAutoDetectAttempted = false;

  /// True while a detect scan is in flight (auto or via the button) --
  /// disables the button so a double-click can't overlap two scans.
  bool _steamDetecting = false;

  /// Every account the last scan found -- drives the "pick one" choice UI
  /// when more than one was found and none is unambiguously MostRecent
  /// (see `pickMostLikelyAccount`).
  List<SteamAccountEntry> _detectedSteamAccounts = const [];

  /// The persona name of whichever account is CURRENTLY prefilled into
  /// [_steamIdController] by detection (auto-picked, or manually chosen
  /// from the ambiguous list) -- shown as the field's helper line. Null
  /// once the id no longer matches a detected account (the user edited it,
  /// or nothing's been detected yet).
  String? _detectedPersonaName;

  /// The id [_detectedPersonaName] describes -- once [_steamIdController]'s
  /// text diverges from it (the user edited the field further), the helper
  /// line is stale and gets cleared (see the controller listener added in
  /// [initState]).
  String? _detectedAccountId;

  /// The current GENERAL page, or null while a MY GAMES page
  /// ([_selectedGameId]) is showing — exactly one of the two is non-null at
  /// any time (see [_selectGeneralPage]/[_selectGame]).
  _SettingsPage? _selectedGeneralPage = _SettingsPage.capture;
  String? _selectedGameId;

  /// Same-session rename overrides, keyed by gameId — [widget.gameEntries]
  /// is a snapshot `Shell` computed once when Settings opened, and nothing
  /// makes it recompute just because a `_GameSettingsPage` commits a rename
  /// underneath it (that commit only touches `AppSettings`, not this
  /// widget's props). Populated by [_handleGameRenamed]; read by
  /// [_effectiveGameEntries] so the MY GAMES sidebar row — and the page
  /// title, via [_selectedBody]'s lookup — reflect a rename immediately
  /// instead of only after Settings is closed and reopened.
  final Map<String, String> _gameNameOverrides = {};

  /// Whether the Custom video-preset card has been tapped this session —
  /// reveals the Resolution/Framerate rows without writing to [AppSettings]
  /// (see [_selectVideoPreset]). Independent of [_currentVideoPreset]: once
  /// the user actually edits Resolution/Framerate away from every named
  /// tier, [_currentVideoPreset] itself derives to [VideoPreset.custom] and
  /// keeps the rows open on its own.
  bool _customVideoExpanded = false;

  /// The Capture page's single "› Advanced options" disclosure.
  bool _advancedOpen = false;

  /// The Steam page's own "› Advanced — optional web API" disclosure --
  /// separate from [_advancedOpen] so opening one page's disclosure doesn't
  /// also flip the other's.
  bool _steamAdvancedOpen = false;

  /// The mic-volume slider's live position, as a 0-200 percent — separate
  /// from [AppSettings.micVolume] so dragging updates the label/thumb on
  /// every pixel without writing settings per pixel (only [_handleMicVolume
  /// ChangeEnd], on release, commits). Percent (not a 0.0-2.0 multiplier)
  /// because [Slider] wants a plain double range and the label needs the
  /// same number un-scaled.
  late double _micVolumePercent;

  /// The game/desktop-audio volume slider's live position, as a 0-200
  /// percent — same "drag updates the label, drag-end commits" split as
  /// [_micVolumePercent], for the same reason (see [_handleGameVolume
  /// ChangeEnd]).
  late double _gameVolumePercent;

  /// Whether live mic monitoring (through the speakers/headphones) is
  /// currently on — purely local UI state, never read from [AppSettings]
  /// (monitoring is transient/engine-only, see [SettingsScreen.
  /// onSetMicMonitoring]'s doc). Turned off on [dispose], an explicit
  /// listen-button toggle, or the mic being switched off entirely.
  bool _micListening = false;

  @override
  void initState() {
    super.initState();
    _bufferSeconds = widget.settings.defaultBufferSeconds;
    _micVolumePercent = (widget.settings.micVolume * 100).clamp(0, 200);
    _gameVolumePercent = (widget.settings.gameAudioVolume * 100).clamp(0, 200);
    // Must list every preset segment above, or a saved value that HAS a
    // segment (15) falls through to "Custom" and no segment ever highlights.
    _customBuffer =
        _bufferSeconds != 15 && _bufferSeconds != 30 && _bufferSeconds != 60;
    _customBufferController = TextEditingController(text: '$_bufferSeconds');
    _maxStorageController = TextEditingController(
        text: widget.settings.maxStorageGb?.toString() ?? '');
    _maxAgeController = TextEditingController(
        text: widget.settings.maxClipAgeDays?.toString() ?? '');
    // Blur commits — see _commitLimit's doc for why never per keystroke.
    _maxStorageFocus = FocusNode()
      ..addListener(() {
        if (!_maxStorageFocus.hasFocus) _commitMaxStorage();
      });
    _logRetentionController = TextEditingController(
        text: widget.settings.logRetentionDays?.toString() ?? '');
    _logRetentionFocus = FocusNode()
      ..addListener(() {
        if (!_logRetentionFocus.hasFocus) _commitLogRetention();
      });
    _maxAgeFocus = FocusNode()
      ..addListener(() {
        if (!_maxAgeFocus.hasFocus) _commitMaxAge();
      });
    _steamIdController = TextEditingController(text: widget.settings.steamId64);
    _steamApiKeyController =
        TextEditingController(text: widget.settings.steamWebApiKey);
    _steamIdFocus = FocusNode()
      ..addListener(() {
        if (!_steamIdFocus.hasFocus) _commitSteamId();
      });
    _steamApiKeyFocus = FocusNode()
      ..addListener(() {
        if (!_steamApiKeyFocus.hasFocus) _commitSteamApiKey();
      });
    final initial = widget.initialGameId;
    if (initial != null && widget.gameEntries.any((e) => e.gameId == initial)) {
      _selectedGeneralPage = null;
      _selectedGameId = initial;
    } else if (widget.initialTab case final tab?) {
      final page =
          _SettingsPage.values.where((p) => p.tabId == tab).firstOrNull;
      if (page != null) _selectedGeneralPage = page;
    }
    if (_selectedGeneralPage == _SettingsPage.steam) _scheduleSteamDetect();
  }

  void _selectGeneralPage(_SettingsPage page) {
    setState(() {
      _selectedGeneralPage = page;
      _selectedGameId = null;
    });
    if (page == _SettingsPage.steam) _scheduleSteamDetect();
  }

  void _selectGame(String gameId) => setState(() {
        _selectedGameId = gameId;
        _selectedGeneralPage = null;
      });

  /// [widget.gameEntries] with any [_gameNameOverrides] entry applied — see
  /// that field's doc for why the raw prop can't be trusted to be current
  /// mid-session.
  List<GameEntry> get _effectiveGameEntries => [
        for (final e in widget.gameEntries)
          if (_gameNameOverrides[e.gameId] case final name?)
            GameEntry(
              gameId: e.gameId,
              displayName: name,
              detection: e.detection,
              processMatch: e.processMatch,
              active: e.active,
              vendorActive: e.vendorActive,
              clipCount: e.clipCount,
              totalSizeBytes: e.totalSizeBytes,
              lastClipAt: e.lastClipAt,
              iconPath: e.iconPath,
            )
          else
            e,
      ];

  /// Called by the open [_GameSettingsPage] the instant its own Name field
  /// commits — see [_gameNameOverrides]'s doc.
  void _handleGameRenamed(String gameId, String displayName) {
    setState(() => _gameNameOverrides[gameId] = displayName);
  }

  @override
  void dispose() {
    // A leaked "listen" toggle must not outlive this screen — leaving
    // Settings (however: ✕, a MY GAMES/GENERAL nav, the app closing) while
    // monitoring is on would otherwise keep the mic playing through the
    // speakers with no UI left to turn it off.
    if (_micListening) widget.onSetMicMonitoring?.call(false);
    // Closing Settings (✕) while a limit field still has focus never fires
    // the blur listeners — commit any pending edit here so leaving the
    // screen counts as "moving out of the field", not as discarding it.
    _commitMaxStorage();
    _commitMaxAge();
    _commitLogRetention();
    _commitSteamId();
    _commitSteamApiKey();
    _maxStorageFocus.dispose();
    _maxAgeFocus.dispose();
    _logRetentionFocus.dispose();
    _steamIdFocus.dispose();
    _steamApiKeyFocus.dispose();
    _customBufferController.dispose();
    _maxStorageController.dispose();
    _maxAgeController.dispose();
    _logRetentionController.dispose();
    _steamIdController.dispose();
    _steamApiKeyController.dispose();
    super.dispose();
  }

  /// True only while a "Clean up now" run is in flight; disables the
  /// button so a double-click can't run two overlapping enforcement passes.
  bool _cleaningUp = false;

  /// The last run's outcome, shown as the row's footnote until the page is
  /// rebuilt. Null before the first run.
  String? _cleanupResult;

  Future<void> _cleanUpStorage() async {
    final run = widget.onCleanUpStorage;
    if (run == null || _cleaningUp) return;
    setState(() {
      _cleaningUp = true;
      _cleanupResult = null;
    });
    final removed = await run();
    if (!mounted) return;
    final freed = removed.fold(0, (sum, c) => sum + c.sizeBytes);
    setState(() {
      _cleaningUp = false;
      _cleanupResult = removed.isEmpty
          ? 'Nothing to remove — everything is within the limits above.'
          : 'Removed ${removed.length} '
              'clip${removed.length == 1 ? '' : 's'} · '
              'freed ${formatSize(freed)}.';
    });
  }

  /// Commits a storage-limit field ON BLUR/SUBMIT, never per keystroke.
  ///
  /// Per-keystroke commit was a data-loss bug: typing "15" passes through
  /// "1", and every settings change runs a retention sweep — so the sweep
  /// fired on a transient "1 GB" limit and deleted real clips before the
  /// user finished typing. A limit now only takes effect when the user
  /// leaves the field (their "wait until I move out"), and the explicit
  /// Clean up button remains the immediate path.
  ///
  /// Invalid text at commit time (garbage, zero, negative) restores the
  /// field to the last committed value instead of writing anything.
  void _commitLimit(
    TextEditingController controller,
    int? current,
    void Function(int?) write,
  ) {
    final t = controller.text.trim();
    int? next;
    if (t.isNotEmpty) {
      final parsed = int.tryParse(t);
      if (parsed == null || parsed < 1) {
        controller.text = current?.toString() ?? '';
        // Say WHY the value snapped back — a silent revert reads as the
        // field eating the input.
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text('Storage limits need a whole number of 1 or more.'),
        ));
        return;
      }
      next = parsed;
    }
    if (next == current) return;
    write(next);
    widget.onChanged(widget.settings);
  }

  void _commitMaxStorage() => _commitLimit(_maxStorageController,
      widget.settings.maxStorageGb, (gb) => widget.settings.maxStorageGb = gb);

  void _commitMaxAge() => _commitLimit(
      _maxAgeController,
      widget.settings.maxClipAgeDays,
      (days) => widget.settings.maxClipAgeDays = days);

  void _commitLogRetention() => _commitLimit(
      _logRetentionController,
      widget.settings.logRetentionDays,
      (days) => widget.settings.logRetentionDays = days);

  /// Commits the SteamID field on blur, normalizing a pasted profile URL
  /// down to its trailing id/vanity segment first (a bare id64 or vanity
  /// name passes through unchanged) — see [_normalizeSteamIdInput]. Actual
  /// vanity->id64 RESOLUTION (a network call) is `SteamAchievementWatcher`'s
  /// job, not the UI's -- moot today since that watcher is unbuilt (see
  /// source_builder.dart), left accurate for if/when it's re-enabled for
  /// enrichment; this field is otherwise unused by the keyless trigger path.
  /// This method only strips the URL wrapper.
  void _commitSteamId() {
    final normalized = _normalizeSteamIdInput(_steamIdController.text);
    if (_steamIdController.text != normalized) {
      _steamIdController.text = normalized;
    }
    if (normalized == widget.settings.steamId64) return;
    widget.settings.steamId64 = normalized;
    widget.onChanged(widget.settings);
  }

  void _commitSteamApiKey() {
    final trimmed = _steamApiKeyController.text.trim();
    if (trimmed == widget.settings.steamWebApiKey) return;
    widget.settings.steamWebApiKey = trimmed;
    widget.onChanged(widget.settings);
  }

  /// Runs the auto-detect scan exactly once per Settings session, the first
  /// time the Steam page is shown -- called from [initState] (an
  /// [initialTab] landing straight on Steam) and [_selectGeneralPage]
  /// (navigating to it manually). A no-op once [_steamAutoDetectAttempted]
  /// is set; the "Detect" button's [_detectSteamAccounts] bypasses this
  /// guard so it always re-scans on demand.
  void _scheduleSteamDetect() {
    if (_steamAutoDetectAttempted) return;
    _steamAutoDetectAttempted = true;
    unawaited(_detectSteamAccounts());
  }

  /// Scans this machine's local Steam account cache
  /// ([SettingsScreen.steamAccountLocator], defaulting to
  /// `locateSteamAccountsOnThisMachine`) and, if the id can be
  /// unambiguously picked, prefills [_steamIdController] -- NEVER writes
  /// [AppSettings.steamId64] itself; the user still commits it via the
  /// normal blur-to-save path, same as typing it by hand.
  Future<void> _detectSteamAccounts() async {
    if (_steamDetecting) return;
    setState(() => _steamDetecting = true);
    final locate =
        widget.steamAccountLocator ?? locateSteamAccountsOnThisMachine;
    List<SteamAccountEntry> accounts;
    try {
      accounts = await locate();
    } catch (_) {
      // Best-effort: a locator failure just means nothing got detected.
      accounts = const [];
    }
    if (!mounted) return;
    setState(() {
      _steamDetecting = false;
      _detectedSteamAccounts = accounts;
    });
    final picked = pickMostLikelyAccount(accounts);
    if (picked != null) _applyDetectedAccount(picked);
  }

  /// Prefills the SteamID field with [account], but only when there's
  /// nothing saved to protect -- see [SettingsScreen.steamAccountLocator]'s
  /// doc: never overwrite a non-empty SAVED id, whether the prefill comes
  /// from the automatic scan (a single/MostRecent match) or the user
  /// tapping one of the ambiguous choices.
  void _applyDetectedAccount(SteamAccountEntry account) {
    if (widget.settings.steamId64.trim().isNotEmpty) return;
    setState(() {
      _detectedPersonaName = account.personaName;
      _detectedAccountId = account.steamId64;
      _steamIdController.text = account.steamId64;
    });
  }

  /// The SteamID field's helper line while it still shows exactly the
  /// account [_applyDetectedAccount] prefilled -- null once the user edits
  /// the field further (typed text no longer matches [_detectedAccountId])
  /// so a stale "Detected…" line never lingers under a value the user
  /// typed themselves.
  String? get _steamDetectedHelperLine {
    if (_detectedAccountId == null) return null;
    if (_steamIdController.text.trim() != _detectedAccountId) return null;
    final name = _detectedPersonaName ?? '';
    return name.isEmpty
        ? 'Detected Steam account'
        : 'Detected Steam account: $name';
  }

  /// The account choice list shown when the last scan found several
  /// accounts and none was an unambiguous MostRecent pick (see
  /// `pickMostLikelyAccount`) -- empty once the field already holds
  /// something (a saved id, or a choice already made), since the field
  /// stays editable regardless but the "pick one" prompt would otherwise
  /// keep dangling under an already-filled field.
  List<SteamAccountEntry> get _ambiguousSteamAccounts {
    if (_steamIdController.text.trim().isNotEmpty) return const [];
    if (pickMostLikelyAccount(_detectedSteamAccounts) != null) return const [];
    return _detectedSteamAccounts;
  }

  void _handleClipSteamAchievementsChanged(bool value) {
    widget.settings.clipSteamAchievements = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  Future<void> _pickClipsDir() async {
    final path = await getDirectoryPath();
    if (path == null) return; // cancelled
    setState(() => widget.settings.clipsDirPath = path);
    await widget.onChanged(widget.settings);
  }

  void _resetClipsDir() {
    setState(() => widget.settings.clipsDirPath = null);
    widget.onChanged(widget.settings);
  }

  /// Called by [_HotkeyRecorderField] once a combo is captured (or the
  /// field is cleared, [value] == ''). The recorder only ever produces
  /// combos [HotkeyDescriptor] already accepts, so no validation needed
  /// here — unlike the old free-text field.
  void _handleHotkeyChanged(String value) {
    // Audit line: a hotkey silently reverted once (Ctrl+7 → Ctrl+6,
    // 2026-07-18, most likely a stale instance's whole-file settings
    // write) — logging every change makes the next revert traceable.
    talker.info('Save hotkey changed: "${widget.settings.hotkey}" → "$value"');
    // setState, not a bare mutation: the recorder field renders the value
    // its PARENT passed it, so without a parent rebuild the field kept
    // showing the old combo after a successful capture (the maintainer
    // recorded Ctrl+7, the app correctly bound Ctrl+7 — and the UI showed
    // Ctrl+6 until they navigated away and back).
    setState(() => widget.settings.hotkey = value);
    widget.onChanged(widget.settings);
  }

  /// Same as [_handleHotkeyChanged], for the independent record-toggle
  /// hotkey field.
  void _handleRecordHotkeyChanged(String value) {
    talker.info(
        'Record hotkey changed: "${widget.settings.recordHotkey}" → "$value"');
    setState(() => widget.settings.recordHotkey = value);
    widget.onChanged(widget.settings);
  }

  void _selectBuffer(int seconds) {
    setState(() {
      _bufferSeconds = seconds;
      _customBuffer = false;
    });
    widget.settings.defaultBufferSeconds = seconds;
    widget.onChanged(widget.settings);
  }

  void _selectCustom() => setState(() => _customBuffer = true);

  void _handleCustomBufferChanged(String value) {
    final clamped =
        (int.tryParse(value) ?? _bufferSeconds).clamp(5, 300).toInt();
    setState(() => _bufferSeconds = clamped);
    // Only rewrite the field when the clamp actually changed the value —
    // otherwise re-setting matching text mid-typing jumps the caret to the
    // end on every keystroke.
    if (_customBufferController.text != '$clamped') {
      _customBufferController.text = '$clamped';
    }
    widget.settings.defaultBufferSeconds = clamped;
    widget.onChanged(widget.settings);
  }

  /// The tier the current raw settings correspond to — drives which preset
  /// card shows selected, its cost line, and whether Resolution/Framerate
  /// are visible.
  VideoPreset get _currentVideoPreset => VideoPreset.of(
      widget.settings.captureFps, widget.settings.captureMaxHeight);

  /// A named preset applies its values immediately; Custom only reveals the
  /// per-axis rows without writing anything — picking Custom then walking
  /// away must not silently change the user's quality.
  void _selectVideoPreset(VideoPreset preset) {
    if (preset == VideoPreset.custom) {
      setState(() => _customVideoExpanded = true);
      return;
    }
    setState(() => _customVideoExpanded = false);
    preset.applyTo(widget.settings);
    widget.onChanged(widget.settings);
  }

  bool _isVideoPresetSelected(VideoPreset preset) =>
      preset == VideoPreset.custom
          ? (_currentVideoPreset == VideoPreset.custom || _customVideoExpanded)
          : (_currentVideoPreset == preset && !_customVideoExpanded);

  bool get _showCustomVideoRows => _isVideoPresetSelected(VideoPreset.custom);

  /// The honest disk-cost line each preset card prints — for a named tier,
  /// from its own bundled fps/maxHeight; for Custom, from the CURRENT
  /// settings (there's no bundled recipe to show instead).
  String _videoPresetCostLine(VideoPreset preset) {
    final buffer = widget.settings.defaultBufferSeconds;
    if (preset == VideoPreset.custom) {
      final mb = estimatedBufferMegabytes(buffer,
          fps: widget.settings.captureFps,
          maxHeight: widget.settings.captureMaxHeight);
      return 'your recipe · ≈ $mb MB';
    }
    final mb = estimatedBufferMegabytes(buffer,
        fps: preset.fps!, maxHeight: preset.maxHeight);
    final resLabel =
        preset.maxHeight == null ? 'Source' : '${preset.maxHeight}p';
    return '$resLabel · ${preset.fps} fps · $buffer s buffer ≈ $mb MB';
  }

  /// See §3.6's "Follow the game" toggle: writes
  /// [AppSettings.autoSwitchCapture] straight through, same as every other
  /// field on this screen.
  void _handleAutoSwitchChanged(bool value) {
    widget.settings.autoSwitchCapture = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// Writes [AppSettings.captureOnlyInGame] straight through, same as every
  /// other field on this screen; `main.dart`'s `onSettingsChanged` re-runs
  /// `applyBufferPolicy` afterward so a toggle here takes effect
  /// immediately, not just on the next game transition.
  void _handleCaptureOnlyInGameChanged(bool value) {
    widget.settings.captureOnlyInGame = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// Writes [AppSettings.playFeedbackSounds] straight through, same as
  /// every other field on this screen. The coordinator reads the live
  /// settings object at play time (see `ClipCoordinator._feedback`), so
  /// this takes effect on the very next manual save/record — no restart.
  void _handleFeedbackSoundsChanged(bool value) {
    widget.settings.playFeedbackSounds = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  void _handleMicrophoneChanged(bool value) {
    widget.settings.captureMicrophone = value;
    // Switching the mic off entirely must also stop any live listen session
    // — there's no mic source left to monitor, and leaving the button
    // showing "on" would be a lie.
    if (!value && _micListening) {
      _micListening = false;
      widget.onSetMicMonitoring?.call(false);
    }
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// The uid the microphone dropdown should show as selected: the saved
  /// choice only if it's one of the currently-listed [widget.audioInputs] —
  /// mirrors [_selectedAppBundleId]: null ("System default") is always a
  /// valid menu item, so a saved uid for a device that's since been
  /// unplugged just shows as "System default" without touching the
  /// persisted setting.
  String? _selectedMicDeviceUid() {
    final saved = widget.settings.micDeviceUid;
    return saved != null && widget.audioInputs.any((d) => d.uid == saved)
        ? saved
        : null;
  }

  void _handleMicDeviceChanged(String? uid) {
    widget.settings.micDeviceUid = uid;
    widget.onChanged(widget.settings);
  }

  /// Live drag position — updates the thumb/label every frame without
  /// touching [AppSettings] (see [_micVolumePercent]'s doc). Continuous
  /// engine preview isn't wired here: the shim already applies
  /// [AppSettings.micVolume] live off the drag-end write below, and the
  /// only way to hear it while dragging is [_handleMicListenToggle]'s
  /// separate live-monitoring session — no second, per-pixel engine call
  /// needed on top of that.
  void _handleMicVolumeChanged(double percent) =>
      setState(() => _micVolumePercent = percent);

  /// Commits the slider's position ON DRAG END, never per pixel — same
  /// "wait until they're done" philosophy as [_commitLimit]: every settings
  /// change here re-applies live to the capture engine, so committing per
  /// pixel would spam it for no user-visible benefit mid-drag.
  void _handleMicVolumeChangeEnd(double percent) {
    widget.settings.micVolume = percent / 100;
    widget.onChanged(widget.settings);
  }

  /// Live drag position for the game-volume slider — mirrors
  /// [_handleMicVolumeChanged].
  void _handleGameVolumeChanged(double percent) =>
      setState(() => _gameVolumePercent = percent);

  /// Commits the game-volume slider's position on drag end, never per
  /// pixel — mirrors [_handleMicVolumeChangeEnd].
  void _handleGameVolumeChangeEnd(double percent) {
    widget.settings.gameAudioVolume = percent / 100;
    widget.onChanged(widget.settings);
  }

  /// Writes [AppSettings.micAutoLevel] straight through, same as every
  /// other plain toggle on this screen (e.g. [_handleFeedbackSoundsChanged]).
  void _handleMicAutoLevelChanged(bool value) {
    widget.settings.micAutoLevel = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// Writes [AppSettings.micNoiseSuppression] straight through, same as
  /// [_handleMicAutoLevelChanged].
  void _handleMicNoiseSuppressionChanged(bool value) {
    widget.settings.micNoiseSuppression = value;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// Toggles live mic monitoring — see [SettingsScreen.onSetMicMonitoring]'s
  /// doc. Local UI state only: the on/off flag itself is never persisted.
  void _handleMicListenToggle() {
    setState(() => _micListening = !_micListening);
    widget.onSetMicMonitoring?.call(_micListening);
  }

  /// The "Record game & system sound" toggle: OFF maps to [AudioMode.off];
  /// turning it back ON restores [AudioMode.all] (not whatever narrower
  /// mode was last active) — the toggle's own hint promises "game and app
  /// sound", i.e. everything, and the "From" sub-row is how a user narrows
  /// it back down to game-only.
  void _handleAudioToggleChanged(bool on) {
    widget.settings.audioMode = on ? AudioMode.all : AudioMode.off;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  void _handleAudioModeChanged(AudioMode mode) {
    widget.settings.audioMode = mode;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  void _handleFpsChanged(int fps) {
    widget.settings.captureFps = fps;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// [maxHeight] null = source resolution.
  void _handleResolutionChanged(int? maxHeight) {
    widget.settings.captureMaxHeight = maxHeight;
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// The uuid the dropdown should show as selected: the explicit choice if
  /// one was saved, else whichever display libobs reports as main, else the
  /// first display — never null while [widget.displays] is non-empty, since
  /// [DropdownButtonFormField] requires its value to match an item.
  String _selectedDisplayUuid() {
    final saved = widget.settings.captureDisplayUuid;
    if (saved != null && widget.displays.any((d) => d.uuid == saved)) {
      return saved;
    }
    final main = widget.displays.where((d) => d.isMain);
    return (main.isNotEmpty ? main.first : widget.displays.first).uuid;
  }

  void _handleDisplayChanged(String? uuid) {
    if (uuid == null) return;
    widget.settings.captureDisplayUuid = uuid;
    widget.onChanged(widget.settings);
  }

  /// The bundle id the dropdown should show as selected: the saved choice
  /// only if it's one of the currently-listed [widget.capturableApps] —
  /// unlike [_selectedDisplayUuid], falling back to null ("Entire display")
  /// is always valid here (it's a real menu item, not a
  /// [DropdownButtonFormField] with no matching value), so a saved bundle
  /// id for an app that isn't currently running just shows as "Entire
  /// display" without touching the persisted setting.
  String? _selectedAppBundleId() {
    final saved = widget.settings.captureAppBundleId;
    return saved != null &&
            widget.capturableApps.any((a) => a.bundleId == saved)
        ? saved
        : null;
  }

  void _handleAppChanged(String? bundleId) {
    widget.settings.captureAppBundleId = bundleId;
    widget.onChanged(widget.settings);
  }

  Widget _selectedBody(BuildContext context) {
    final gameId = _selectedGameId;
    if (gameId != null) {
      final entry = _effectiveGameEntries.firstWhere(
        (e) => e.gameId == gameId,
        // Defensive only: [_selectGame] is only ever called with an id drawn
        // from widget.gameEntries, and initState guards initialGameId the
        // same way — this fallback exists so a gameEntries list that shrinks
        // out from under an already-open page (a config removed elsewhere)
        // degrades to a blank page instead of throwing.
        orElse: () => GameEntry(
          gameId: gameId,
          displayName: gameId,
          detection: const {},
          active: false,
          clipCount: 0,
          totalSizeBytes: 0,
        ),
      );
      return _GameSettingsPage(
        key: ValueKey('gameSettingsPage:$gameId'),
        entry: entry,
        settings: widget.settings,
        onChanged: widget.onChanged,
        onRenamed: _handleGameRenamed,
        loadWarframeHistory: widget.loadWarframeHistory ??
            switch (widget.library) {
              final library? => () => readWarframeHistory(library.clipsDir),
              null => null,
            },
        onRemove: widget.onRemoveGame == null
            ? null
            : (id, {required deleteClips}) {
                widget.onRemoveGame!(id, deleteClips: deleteClips);
                // The page for a game that no longer exists cannot stay open.
                setState(() {
                  _selectedGameId = null;
                  _selectedGeneralPage = _SettingsPage.capture;
                });
              },
      );
    }
    return switch (_selectedGeneralPage!) {
      _SettingsPage.capture => _capturePage(context),
      _SettingsPage.hotkey => _hotkeysPage(context),
      _SettingsPage.storage => _storagePage(context),
      _SettingsPage.steam => _steamPage(context),
      _SettingsPage.about => _aboutPage(context),
    };
  }

  @override
  Widget build(BuildContext context) {
    // Escape closes Settings, same as the ✕ button — this is a full-page
    // takeover (not a route), so without an explicit handler the keyboard
    // has no way back out (PlayerScreen already honors Escape; Settings
    // shouldn't be the one dead end). CallbackShortcuts + autofocus'd Focus
    // scope: the shortcut fires from anywhere inside the page that hasn't
    // claimed the key itself (text fields and the hotkey recorder consume
    // their own key events first, so typing/recording is unaffected).
    return CallbackShortcuts(
      bindings: {
        if (widget.onClose != null)
          const SingleActivator(LogicalKeyboardKey.escape): widget.onClose!,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SettingsSidebar(
                selectedGeneralPage: _selectedGeneralPage,
                selectedGameId: _selectedGameId,
                gameEntries: _effectiveGameEntries,
                onSelectGeneral: _selectGeneralPage,
                onSelectGame: _selectGame,
                onClose: widget.onClose,
                recorder: widget.recorder,
              ),
              Expanded(child: _selectedBody(context)),
            ],
          ),
        ),
      ),
    );
  }

  /// Copies [fields] from a pristine [AppSettings] onto the live one, so
  /// "defaults" always means the real constructor defaults rather than a
  /// second hand-maintained copy of them that can drift.
  void _resetFields(void Function(AppSettings live, AppSettings fresh) fields) {
    fields(widget.settings, AppSettings());
    widget.onChanged(widget.settings);
    setState(() {});
  }

  Widget _capturePage(BuildContext context) {
    return _settingsPage(context, 'Capture', [
      _SettingsSection(
        title: 'Instant replay',
        description: 'How far back a saved clip reaches.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: '15', label: Text('15 s')),
                ButtonSegment(value: '30', label: Text('30 s')),
                ButtonSegment(value: '60', label: Text('60 s')),
                ButtonSegment(value: 'custom', label: Text('Custom')),
              ],
              selected: {_customBuffer ? 'custom' : '$_bufferSeconds'},
              onSelectionChanged: (selection) {
                final value = selection.first;
                if (value == 'custom') {
                  _selectCustom();
                } else {
                  _selectBuffer(int.parse(value));
                }
              },
            ),
            if (_customBuffer) ...[
              const SizedBox(height: 12),
              _TextFieldRow(
                label: 'Custom buffer',
                field: SizedBox(
                  width: 200,
                  child: TextField(
                    controller: _customBufferController,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(hintText: 'Seconds (5-300)'),
                    onChanged: _handleCustomBufferChanged,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _ToggleRow(
              label: 'Only record while playing',
              hint: 'Pause the replay buffer when no game is detected — '
                  'saves CPU and battery at the desktop.',
              value: widget.settings.captureOnlyInGame,
              switchKey: const ValueKey('onlyInGameSwitch'),
              onChanged: _handleCaptureOnlyInGameChanged,
            ),
          ],
        ),
      ),
      _sectionDivider(context),
      _SettingsSection(
        title: 'Video',
        description: 'One choice — resolution, framerate and disk cost '
            'follow it.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _videoPresetGrid(context),
            if (_showCustomVideoRows) ...[
              const SizedBox(height: 12),
              _FieldRow(
                label: 'Resolution',
                control: DropdownButtonFormField<int>(
                  key: const ValueKey('videoResolutionDropdown'),
                  initialValue: widget.settings.captureMaxHeight ?? 0,
                  isExpanded: true,
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Source')),
                    DropdownMenuItem(value: 1440, child: Text('1440p')),
                    DropdownMenuItem(value: 1080, child: Text('1080p')),
                    DropdownMenuItem(value: 720, child: Text('720p')),
                  ],
                  onChanged: (v) {
                    if (v != null) _handleResolutionChanged(v == 0 ? null : v);
                  },
                ),
              ),
              _FieldRow(
                label: 'Framerate',
                control: SegmentedButton<int>(
                  key: const ValueKey('fpsSegments'),
                  segments: const [
                    ButtonSegment(value: 30, label: Text('30 fps')),
                    ButtonSegment(value: 60, label: Text('60 fps')),
                  ],
                  selected: {widget.settings.captureFps},
                  onSelectionChanged: (s) => _handleFpsChanged(s.first),
                ),
              ),
            ],
          ],
        ),
      ),
      _sectionDivider(context),
      _SettingsSection(
        title: 'Audio',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _ToggleRow(
              label: 'Record game & system sound',
              hint: 'Game and app sound in your clips',
              value: widget.settings.audioMode != AudioMode.off,
              switchKey: const ValueKey('recordSystemAudioSwitch'),
              onChanged: _handleAudioToggleChanged,
            ),
            if (widget.settings.audioMode != AudioMode.off)
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.only(left: 16),
                decoration: BoxDecoration(
                  border: Border(
                      left: BorderSide(
                          color: context.rewindTokens.hairline, width: 2)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _FieldRow(
                      label: 'From',
                      control: DropdownButtonFormField<AudioMode>(
                        key: const ValueKey('audioSourceDropdown'),
                        initialValue: widget.settings.audioMode == AudioMode.app
                            ? AudioMode.app
                            : AudioMode.all,
                        isExpanded: true,
                        items: const [
                          DropdownMenuItem(
                              value: AudioMode.all, child: Text('All apps')),
                          DropdownMenuItem(
                              value: AudioMode.app, child: Text('Game only')),
                        ],
                        onChanged: (m) {
                          if (m != null) _handleAudioModeChanged(m);
                        },
                      ),
                    ),
                    _FieldRow(
                      label: 'Game audio',
                      control: Row(
                        children: [
                          Expanded(
                            child: Slider(
                              key: const ValueKey('gameVolumeSlider'),
                              value: _gameVolumePercent,
                              min: 0,
                              max: 200,
                              divisions: 200,
                              label: '${_gameVolumePercent.round()}%',
                              onChanged: _handleGameVolumeChanged,
                              onChangeEnd: _handleGameVolumeChangeEnd,
                            ),
                          ),
                          SizedBox(
                            width: 40,
                            child: Text(
                              '${_gameVolumePercent.round()}%',
                              style: Theme.of(context).textTheme.bodyMuted,
                              textAlign: TextAlign.end,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            _ToggleRow(
              label: 'Record my microphone',
              hint: 'Your commentary is included in clips',
              value: widget.settings.captureMicrophone,
              switchKey: const ValueKey('captureMicrophoneSwitch'),
              onChanged: _handleMicrophoneChanged,
            ),
            if (widget.settings.captureMicrophone &&
                widget.audioInputs.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.only(left: 16),
                decoration: BoxDecoration(
                  border: Border(
                      left: BorderSide(
                          color: context.rewindTokens.hairline, width: 2)),
                ),
                child: _FieldRow(
                  label: 'Microphone',
                  control: DropdownButtonFormField<String?>(
                    key: const ValueKey('micDeviceDropdown'),
                    initialValue: _selectedMicDeviceUid(),
                    isExpanded: true,
                    items: [
                      // Name what "default" resolves to RIGHT NOW —
                      // "System default" alone made the maintainer ask what
                      // it meant. It follows macOS's Sound → Input choice;
                      // a named device pins that device instead.
                      DropdownMenuItem<String?>(
                        child: Text(switch (widget.audioInputs
                            .where((i) => i.isDefault)
                            .toList()) {
                          [final d, ...] => 'System default (${d.name})',
                          _ => 'System default',
                        }),
                      ),
                      for (final input in widget.audioInputs)
                        DropdownMenuItem<String?>(
                          value: input.uid,
                          child: Text(input.name),
                        ),
                    ],
                    onChanged: _handleMicDeviceChanged,
                  ),
                ),
              ),
            // Gated only on the mic being on — unlike the device dropdown
            // above, this doesn't need `audioInputs` (volume/monitoring work
            // against whichever mic source the engine already built, device
            // enumeration or not — e.g. Windows, where enumeration isn't
            // implemented yet but the mic itself still records).
            if (widget.settings.captureMicrophone)
              Container(
                margin: const EdgeInsets.only(left: 8),
                padding: const EdgeInsets.only(left: 16),
                decoration: BoxDecoration(
                  border: Border(
                      left: BorderSide(
                          color: context.rewindTokens.hairline, width: 2)),
                ),
                child: _FieldRow(
                  label: 'Mic volume',
                  control: Row(
                    children: [
                      Expanded(
                        child: Slider(
                          key: const ValueKey('micVolumeSlider'),
                          value: _micVolumePercent,
                          min: 0,
                          max: 200,
                          divisions: 200,
                          label: '${_micVolumePercent.round()}%',
                          onChanged: _handleMicVolumeChanged,
                          onChangeEnd: _handleMicVolumeChangeEnd,
                        ),
                      ),
                      SizedBox(
                        width: 40,
                        child: Text(
                          '${_micVolumePercent.round()}%',
                          style: Theme.of(context).textTheme.bodyMuted,
                          textAlign: TextAlign.end,
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('micListenButton'),
                        icon: const Icon(Icons.headphones_outlined),
                        tooltip: 'Listen to this mic',
                        color:
                            _micListening ? context.rewindTokens.armed : null,
                        onPressed: _handleMicListenToggle,
                      ),
                    ],
                  ),
                ),
              ),
            // Same gate as the volume row above — works against whichever
            // mic source the engine already built, no `audioInputs` needed.
            if (widget.settings.captureMicrophone)
              _ToggleRow(
                label: 'Auto-level my voice',
                hint: 'Evens out your mic so quiet and loud moments sit '
                    'consistently against the game — recommended.',
                value: widget.settings.micAutoLevel,
                switchKey: const ValueKey('micAutoLevelSwitch'),
                onChanged: _handleMicAutoLevelChanged,
              ),
            if (widget.settings.captureMicrophone)
              _ToggleRow(
                label: 'Filter background noise',
                hint: 'Removes keyboard clatter, fans, and room hum from '
                    'your mic — recommended.',
                value: widget.settings.micNoiseSuppression,
                switchKey: const ValueKey('micNoiseSuppressionSwitch'),
                onChanged: _handleMicNoiseSuppressionChanged,
              ),
            // The mic test: speak and get told whether the slider is right,
            // instead of recording a clip and guessing from playback.
            if (widget.settings.captureMicrophone)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: MicTestMeter(
                  pollLevels: widget.audioLevels,
                  onMicHold: widget.onMicHold,
                ),
              ),
            // Echo guidance lives IN the app (maintainer: "document it to
            // the users so they know what to do"): there is no echo
            // cancellation filter in libobs, so the honest fixes are
            // headphones or the OS-level mic processing — users shouldn't
            // have to discover that from a bug report.
            if (widget.settings.captureMicrophone)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  key: const ValueKey('micEchoTip'),
                  Platform.isMacOS
                      ? 'Hear the game echoing through your mic? Play with '
                          'headphones, or turn on Voice Isolation (Control '
                          'Center → Mic Mode while Rewind is capturing) — '
                          'speaker echo can’t be removed after the fact.'
                      : 'Hear the game echoing through your mic? Play with '
                          'headphones — speaker echo can’t be removed '
                          'after the fact.',
                  style: Theme.of(context).textTheme.bodyMuted,
                ),
              ),
          ],
        ),
      ),
      const SizedBox(height: 4),
      _AdvancedDisclosure(
        open: _advancedOpen,
        onToggle: () => setState(() => _advancedOpen = !_advancedOpen),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.displays.isNotEmpty)
              _FieldRow(
                label: 'Capture display',
                control: DropdownButtonFormField<String>(
                  initialValue: _selectedDisplayUuid(),
                  isExpanded: true,
                  items: [
                    for (var i = 0; i < widget.displays.length; i++)
                      DropdownMenuItem(
                        value: widget.displays[i].uuid,
                        child: Text(_displayLabel(i, widget.displays[i])),
                      ),
                  ],
                  onChanged: _handleDisplayChanged,
                ),
              ),
            if (widget.capturableApps.isNotEmpty)
              _FieldRow(
                label: 'Capture application',
                control: DropdownButtonFormField<String?>(
                  initialValue: _selectedAppBundleId(),
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem<String?>(
                      child: Text('Entire display'),
                    ),
                    for (final app in widget.capturableApps)
                      DropdownMenuItem<String?>(
                        value: app.bundleId,
                        child: Text(app.name),
                      ),
                  ],
                  onChanged: _handleAppChanged,
                ),
              ),
            _ToggleRow(
              label: 'Follow the game',
              hint: "Switch capture to a game's window when it launches",
              value: widget.settings.autoSwitchCapture,
              switchKey: const ValueKey('autoSwitchCaptureSwitch'),
              onChanged: _handleAutoSwitchChanged,
            ),
          ],
        ),
      ),
      _ResetToDefaults(
        describe: 'Buffer length, video quality and audio settings on this '
            'page go back to their defaults. Your hotkeys, storage limits and '
            'per-game settings are not touched.',
        onReset: () => _resetFields((live, fresh) {
          live.defaultBufferSeconds = fresh.defaultBufferSeconds;
          live.captureFps = fresh.captureFps;
          live.captureMaxHeight = fresh.captureMaxHeight;
          live.audioMode = fresh.audioMode;
          live.captureMicrophone = fresh.captureMicrophone;
          live.micDeviceUid = fresh.micDeviceUid;
          live.micVolume = fresh.micVolume;
          live.gameAudioVolume = fresh.gameAudioVolume;
          live.micAutoLevel = fresh.micAutoLevel;
          live.micNoiseSuppression = fresh.micNoiseSuppression;
          live.captureOnlyInGame = fresh.captureOnlyInGame;
          live.autoSwitchCapture = fresh.autoSwitchCapture;
        }),
      ),
    ]);
  }

  Widget _videoPresetGrid(BuildContext context) {
    Widget cardFor(VideoPreset preset) {
      final (title, description) = switch (preset) {
        VideoPreset.performance => (
            'Performance',
            'Lightest on your system and disk — great for quick moments.'
          ),
        VideoPreset.balanced => (
            'Balanced',
            'Smooth 60 fps at a sensible file size — right for most clips.'
          ),
        VideoPreset.high => (
            'High',
            'Sharper and smoother for big plays — uses noticeably more '
                'disk.'
          ),
        VideoPreset.custom => (
            'Custom',
            'Pick resolution and framerate yourself — including native res.'
          ),
      };
      return _PresetCard(
        key: ValueKey('videoPreset:${preset.name}'),
        title: title,
        description: description,
        costLine: _videoPresetCostLine(preset),
        selected: _isVideoPresetSelected(preset),
        recommended: preset == VideoPreset.balanced,
        onTap: () => _selectVideoPreset(preset),
      );
    }

    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cardFor(VideoPreset.performance)),
              const SizedBox(width: 10),
              Expanded(child: cardFor(VideoPreset.balanced)),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cardFor(VideoPreset.high)),
              const SizedBox(width: 10),
              Expanded(child: cardFor(VideoPreset.custom)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _hotkeysPage(BuildContext context) {
    final saveUnset = widget.settings.hotkey.isEmpty;
    final recordUnset = widget.settings.recordHotkey.isEmpty;
    return _settingsPage(context, 'Hotkeys', [
      _SettingsSection(
        title: 'Shortcuts',
        description: 'These work while a game is focused, which is the whole '
            'point — you never have to leave the game to save a clip.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _FieldRow(
              label: 'Save clip',
              stretch: false,
              control: SizedBox(
                width: _hotkeyFieldWidth,
                child: _HotkeyRecorderField(
                  key: const ValueKey('saveHotkeyField'),
                  value: widget.settings.hotkey,
                  onChanged: _handleHotkeyChanged,
                  onRecording: widget.onHotkeyRecording,
                ),
              ),
            ),
            // Clearing a hotkey is a real, reachable state, and the ✕ that
            // does it said nothing about the consequence. For an app whose
            // entire premise is a hotkey, "there is now no hotkey" has to be
            // spelled out where it happens.
            if (saveUnset)
              const _UnsetHotkeyNote(
                key: ValueKey('saveHotkeyUnsetNote'),
                text: 'No shortcut set — saving a clip now needs the '
                    'recorder panel or the tray menu.',
              ),
            _FieldRow(
              label: 'Record',
              stretch: false,
              control: SizedBox(
                width: _hotkeyFieldWidth,
                child: _HotkeyRecorderField(
                  key: const ValueKey('recordHotkeyField'),
                  value: widget.settings.recordHotkey,
                  onChanged: _handleRecordHotkeyChanged,
                  onRecording: widget.onHotkeyRecording,
                ),
              ),
            ),
            if (recordUnset)
              const _UnsetHotkeyNote(
                key: ValueKey('recordHotkeyUnsetNote'),
                text: 'No shortcut set — recording can still be started from '
                    'the recorder panel or the tray menu.',
              ),
          ],
        ),
      ),
      const SizedBox(height: 28),
      _SettingsSection(
        title: 'Feedback',
        child: _ToggleRow(
          label: 'Sound on save',
          hint: 'Plays a short sound when a manual save succeeds or fails, '
              'and when recording starts or stops.',
          value: widget.settings.playFeedbackSounds,
          switchKey: const ValueKey('feedbackSoundsSwitch'),
          onChanged: _handleFeedbackSoundsChanged,
        ),
      ),
      _ResetToDefaults(
        describe: 'Both shortcuts go back to their defaults (Alt+F10 to save '
            'a clip, Alt+F9 to record) and the save sound is turned back on.',
        onReset: () => _resetFields((live, fresh) {
          live.hotkey = fresh.hotkey;
          live.recordHotkey = fresh.recordHotkey;
          live.playFeedbackSounds = fresh.playFeedbackSounds;
        }),
      ),
    ]);
  }

  Widget _storagePage(BuildContext context) {
    final maxGb = widget.settings.maxStorageGb;
    return _settingsPage(context, 'Storage', [
      if (widget.library case final lib?) ...[
        ListenableBuilder(
          listenable: lib,
          builder: (context, _) => _StorageMeter(
            usedBytes: lib.totalBytes,
            clipCount: lib.all.length,
            limitGb: maxGb,
          ),
        ),
        const SizedBox(height: 28),
      ],
      _SettingsSection(
        title: 'Limits',
        description: 'Oldest clips go first when a limit is hit. Clips you '
            'have kept are never deleted automatically.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _LimitFieldRow(
              label: 'Max storage',
              fieldKey: const ValueKey('maxStorageField'),
              controller: _maxStorageController,
              focusNode: _maxStorageFocus,
              suffix: 'GB',
              emptyLabel: 'No limit',
            ),
            _LimitFieldRow(
              label: 'Delete clips after',
              fieldKey: const ValueKey('maxAgeField'),
              controller: _maxAgeController,
              focusNode: _maxAgeFocus,
              suffix: 'days',
              emptyLabel: 'Keep forever',
            ),
            if (widget.onCleanUpStorage != null)
              _TrailingRow(
                label: 'Clean up now',
                hint: 'Apply these limits immediately instead of waiting for '
                    'the automatic sweep.',
                trailing: OutlinedButton(
                  key: const ValueKey('cleanUpStorageButton'),
                  onPressed: _cleaningUp ? null : _cleanUpStorage,
                  child: Text(_cleaningUp ? 'Cleaning…' : 'Clean up'),
                ),
                footnote: _cleanupResult,
              ),
          ],
        ),
      ),
      const SizedBox(height: 28),
      _SettingsSection(
        title: 'Diagnostic logs',
        description: 'What Rewind writes about itself — the Logs screen, and '
            'the performance samples beside it. Kept so a problem can be '
            'explained after the fact; never uploaded anywhere.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _LimitFieldRow(
              label: 'Delete logs after',
              fieldKey: const ValueKey('logRetentionField'),
              controller: _logRetentionController,
              focusNode: _logRetentionFocus,
              suffix: 'days',
              emptyLabel: 'Keep forever',
            ),
            if (widget.logsUsage case final usage?)
              _TrailingRow(
                label: 'On disk now',
                hint: '${usage().files} file(s) · '
                    '${formatSize(usage().bytes)}',
                hintKey: const ValueKey('logsUsageLabel'),
                trailing: const SizedBox.shrink(),
              ),
          ],
        ),
      ),
      const SizedBox(height: 28),
      _SettingsSection(
        title: 'Location',
        child: _TrailingRow(
          label: 'Recordings folder',
          hint: resolveClipsDirPath(widget.settings.clipsDirPath),
          hintKey: const ValueKey('clipsDirLabel'),
          // OutlinedButton, matching Clean up above: ONE style for row
          // actions on this page — a bordered button next to a bare text link
          // doing the same kind of job read as two different controls.
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              OutlinedButton(
                key: const ValueKey('chooseClipsDirButton'),
                onPressed: _pickClipsDir,
                child: const Text('Choose…'),
              ),
              if (widget.settings.clipsDirPath != null) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('resetClipsDirButton'),
                  onPressed: _resetClipsDir,
                  child: const Text('Reset'),
                ),
              ],
            ],
          ),
          footnote: 'Applies on next launch. Existing clips stay where they '
              'are.',
        ),
      ),
      _ResetToDefaults(
        describe: 'The storage limit goes back to 20 GB, clips stop expiring '
            'by age, logs go back to 14 days, and the recordings folder goes '
            'back to the default location. No clips are deleted.',
        onReset: () {
          _resetFields((live, fresh) {
            live.maxStorageGb = fresh.maxStorageGb;
            live.maxClipAgeDays = fresh.maxClipAgeDays;
            live.logRetentionDays = fresh.logRetentionDays;
            live.clipsDirPath = fresh.clipsDirPath;
          });
          // The text fields hold their own copies — re-seed them or the page
          // keeps showing the old numbers over the new settings.
          _maxStorageController.text =
              widget.settings.maxStorageGb?.toString() ?? '';
          _maxAgeController.text =
              widget.settings.maxClipAgeDays?.toString() ?? '';
          _logRetentionController.text =
              widget.settings.logRetentionDays?.toString() ?? '';
        },
      ),
    ]);
  }

  /// The generic "any Steam game" achievement auto-clip integration (see
  /// `SteamStatsWatcher`/docs/COMPLIANCE.md): a keyless local watcher that
  /// exists unconditionally. Three sections (maintainer layout review,
  /// 2026-07-19): "Achievement clips" (the toggle + live status line, the
  /// only PRIMARY controls -- no form fields here at all), "Steam account"
  /// (the local-detection line + its Detect refresh affordance -- see
  /// [_steamAccountSection]'s doc), and a collapsed "Advanced" disclosure
  /// holding the optional Steam Web API credentials, unused by the local
  /// trigger path today and kept for possible future enrichment -- plus the
  /// Web-API-only "Game details must be Public" privacy note, which does NOT
  /// apply to local detection and would be false instruction in the primary
  /// area.
  Widget _steamPage(BuildContext context) {
    return _settingsPage(
      context,
      'Steam',
      description: 'Auto-clip achievement unlocks in any Steam game you '
          'play — detected straight from Steam\'s own local files, no key '
          'needed.',
      [
        _SettingsSection(
          title: 'Achievement clips',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _ToggleRow(
                label: 'Auto-clip achievements',
                hint: 'A new achievement unlock saves a clip labeled with '
                    'its real name — works for any Steam game, for every '
                    'account logged into Steam on this machine.',
                value: widget.settings.clipSteamAchievements,
                onChanged: _handleClipSteamAchievementsChanged,
                switchKey: const ValueKey('steamClipToggle'),
              ),
              const SizedBox(height: 8),
              // A keyless watcher exists unconditionally (see source_
              // builder.dart), so `widget.steamStatus` is only ever null in
              // a test that doesn't bother wiring one — both that case and
              // a wired notifier whose value is still null (nothing checked
              // yet) fall back to the same idle line; there's no dead "not
              // configured" branch left. The status text itself is the
              // instruction surface here (no separate explanation widget),
              // so its states are written in plain language, not internal
              // jargon -- see `SteamStatsWatcher`'s doc for the exact
              // strings.
              if (widget.steamStatus case final status?)
                ListenableBuilder(
                  listenable: status,
                  builder: (context, _) => Text(
                    status.value ?? 'Idle — waiting for the next check.',
                    key: const ValueKey('steamStatusLine'),
                    style: Theme.of(context).textTheme.bodyMuted,
                  ),
                )
              else
                Text(
                  'Idle — waiting for the next check.',
                  key: const ValueKey('steamStatusLine'),
                  style: Theme.of(context).textTheme.bodyMuted,
                ),
            ],
          ),
        ),
        _sectionDivider(context),
        _SettingsSection(
          title: 'Steam account',
          child: _steamAccountSection(context),
        ),
        _sectionDivider(context),
        _AdvancedDisclosure(
          open: _steamAdvancedOpen,
          onToggle: () =>
              setState(() => _steamAdvancedOpen = !_steamAdvancedOpen),
          label: 'Advanced — optional web API',
          toggleKey: const ValueKey('steamAdvancedToggle'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Optional — achievement clipping works without any of '
                'this. A key only enables future web extras (icons, '
                'global unlock rates).',
                style: Theme.of(context).textTheme.bodyMuted,
              ),
              const SizedBox(height: 8),
              _TextFieldRow(
                label: 'Steam ID',
                field: SizedBox(
                  width: 320,
                  child: TextField(
                    key: const ValueKey('steamIdField'),
                    controller: _steamIdController,
                    focusNode: _steamIdFocus,
                    decoration: const InputDecoration(
                      hintText: 'Profile URL, vanity name, or SteamID64',
                    ),
                    onSubmitted: (_) => _steamIdFocus.unfocus(),
                  ),
                ),
                footnote: _steamDetectedHelperLine ??
                    'Your 17-digit Steam ID — or paste your profile URL. '
                        'Detect usually fills this for you.',
              ),
              const SizedBox(height: 8),
              _TextFieldRow(
                label: 'Steam Web API key',
                field: SizedBox(
                  width: 320,
                  child: TextField(
                    key: const ValueKey('steamApiKeyField'),
                    controller: _steamApiKeyController,
                    focusNode: _steamApiKeyFocus,
                    obscureText: true,
                    decoration: const InputDecoration(hintText: 'API key'),
                    onSubmitted: (_) => _steamApiKeyFocus.unfocus(),
                  ),
                ),
                footnote: 'Stored locally on this Mac — never sent anywhere '
                    'but Steam\'s own api.steampowered.com.',
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('steamGetApiKeyButton'),
                  onPressed: () =>
                      openUrl('https://steamcommunity.com/dev/apikey'),
                  child: const Text('Get a key'),
                ),
              ),
              const SizedBox(height: 8),
              // Web-API-only requirement -- local stats-cache detection
              // (the "Achievement clips" section above) needs no such
              // thing, so this note belongs here, not in the primary area,
              // or it would read as a false instruction for most users.
              Text(
                'Only needed for the optional web API above: your Steam '
                'profile\'s Game details must be set to Public (Steam → '
                'Privacy → Game details).',
                style: Theme.of(context).textTheme.bodyMuted,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// The "Steam account" section's body: the local-detection status +
  /// its Detect refresh affordance -- deliberately no bare `TextField` here
  /// (maintainer layout review, 2026-07-19); the editable Steam ID lives
  /// under the Advanced disclosure instead. This shares state
  /// ([_steamIdController]/[_detectedAccountId]/etc.) with that field even
  /// while it's collapsed -- a `TextEditingController` is owned by this
  /// `State`, not by whether its `TextField` is currently built, so
  /// detection still fills it and [_commitSteamId] (called from [dispose])
  /// still persists it regardless of whether the user ever opens Advanced.
  ///
  /// Four states, most-specific first:
  ///  1. An ambiguous scan (several accounts, none an unambiguous pick) —
  ///     the "pick one" chip row, same as the old field-adjacent version.
  ///  2. A fresh, still-matching detection — "Detected Steam account: …".
  ///  3. A Steam ID already saved (typed by hand, or a stale prior
  ///     detection) — a neutral acknowledgement rather than re-claiming
  ///     "detected".
  ///  4. Nothing detected and nothing saved — a short explanation, per the
  ///     brief's "not bare fields" instruction.
  Widget _steamAccountSection(BuildContext context) {
    final tokens = Theme.of(context).textTheme.bodyMuted;
    final detectButton = OutlinedButton(
      key: const ValueKey('steamDetectButton'),
      onPressed:
          _steamDetecting ? null : () => unawaited(_detectSteamAccounts()),
      child: Text(_steamDetecting ? 'Detecting…' : 'Detect'),
    );

    final ambiguous = _ambiguousSteamAccounts;
    if (ambiguous.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Multiple Steam accounts found on this machine — pick one:',
              style: tokens),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final account in ambiguous)
                OutlinedButton(
                  key: ValueKey('steamAccountChoice:${account.steamId64}'),
                  onPressed: () => _applyDetectedAccount(account),
                  child: Text(account.personaName.isEmpty
                      ? account.steamId64
                      : account.personaName),
                ),
            ],
          ),
          const SizedBox(height: 8),
          detectButton,
        ],
      );
    }

    final String statusText;
    if (_steamDetectedHelperLine case final detected?) {
      statusText = detected;
    } else if (widget.settings.steamId64.trim().isNotEmpty) {
      statusText = 'A Steam ID is saved for the optional web API.';
    } else {
      statusText = 'Rewind can look up your Steam account automatically.';
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Text(statusText,
              key: const ValueKey('steamAccountLine'), style: tokens),
        ),
        const SizedBox(width: 8),
        detectButton,
      ],
    );
  }

  /// About is prose + buttons + the legal disclaimer, not label→control
  /// pairs, so it deliberately doesn't use the field-row grammar — a normal
  /// column, same shape as before the redesign.
  Widget _aboutPage(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return _settingsPage(context, 'About', [
      // The version was missing entirely, which left "what version are you
      // on?" unanswerable from inside the app — including for whoever is
      // about to press Report an issue two rows down.
      Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text('Rewind', style: theme.textTheme.display),
          const SizedBox(width: 10),
          Text(kAppVersion,
              key: const ValueKey('appVersion'),
              style: theme.textTheme.numeralLarge
                  .copyWith(fontSize: 18, color: tokens.textMuted)),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        'Open-source instant replay for macOS & Windows. GPLv3.',
        style: theme.textTheme.bodyMuted,
      ),
      if (widget.updateAvailable case final update?)
        ValueListenableBuilder<String?>(
          valueListenable: update,
          builder: (context, version, _) => version == null
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FilledButton.icon(
                    key: const ValueKey('getUpdateButton'),
                    onPressed: () => openUrl(kLatestReleaseUrl),
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: Text('Get Rewind $version'),
                  ),
                ),
        ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            key: const ValueKey('showOnboardingButton'),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => OnboardingScreen(
                  settings: widget.settings,
                  onChanged: widget.onChanged,
                  onDone: () => Navigator.of(context).pop(),
                ),
              ),
            ),
            icon: const Icon(Icons.school_outlined, size: 18),
            label: const Text('Getting-started guide'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('githubRepoButton'),
            onPressed: () => openUrl(kRepoUrl),
            icon: const Icon(Icons.code_outlined, size: 18),
            label: const Text('GitHub repo'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('reportIssueButton'),
            onPressed: () => openUrl('$kRepoUrl/issues'),
            icon: const Icon(Icons.bug_report_outlined, size: 18),
            label: const Text('Report an issue'),
          ),
          OutlinedButton.icon(
            key: const ValueKey('licensesButton'),
            onPressed: () => showLicensePage(
              context: context,
              applicationName: 'Rewind',
              applicationVersion: kAppVersion,
              applicationLegalese: 'GPLv3. Bundled fonts are SIL OFL 1.1 — see '
                  'docs/THIRD_PARTY.md.',
            ),
            icon: const Icon(Icons.description_outlined, size: 18),
            label: const Text('Licenses'),
          ),
        ],
      ),
      const SizedBox(height: 16),
      _ToggleRow(
        label: 'Check for updates',
        hint: 'Asks GitHub for the newest version once a day. Sends nothing '
            'about you, and never installs anything by itself.',
        value: widget.settings.checkForUpdates,
        switchKey: const ValueKey('checkForUpdatesSwitch'),
        onChanged: (value) {
          setState(() => widget.settings.checkForUpdates = value);
          widget.onChanged(widget.settings);
        },
      ),
      const SizedBox(height: 16),
      // Required, verbatim, by Riot's Developer API Policy ("You must post
      // the following legal boilerplate to your product in a location
      // that is readily visible to players") because Rewind reads
      // League's Live Client Data API and shows Data Dragon art. Do not
      // reword or hide this. See docs/COMPLIANCE.md.
      Text(
        kRiotDisclaimer,
        key: const ValueKey('riotDisclaimer'),
        style: Theme.of(context).textTheme.bodyMuted,
      ),
    ]);
  }

  static String _displayLabel(int index, DisplayInfo d) =>
      'Display ${index + 1} — ${d.width}×${d.height}'
      '${d.isMain ? ' (Main)' : ''}';
}

/// Strips a pasted Steam profile URL down to its trailing id64/vanity
/// segment (`steamcommunity.com/id/<vanity>` or `.../profiles/<id64>`,
/// trailing slash tolerated) — a bare id64 or vanity name passes through
/// unchanged. Pure string handling only; resolving a vanity name to a real
/// id64 is a network call `SteamAchievementWatcher` makes itself on first
/// poll, not this UI's job.
String _normalizeSteamIdInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return trimmed;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.host.toLowerCase().contains('steamcommunity.com')) {
    return trimmed;
  }
  final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (segments.isEmpty) return trimmed;
  return segments.last;
}

/// Wraps a page's content in its own scroll view, CENTERED in the pane and
/// capped at [settingsPageContentWidth] — the "variant G" column, narrower
/// than the shared [settingsMaxContentWidth] a game hub's panel still uses.
///
/// Centered, not left-anchored, on purpose: in a wide window a left-anchored
/// capped column dumps ALL the leftover width on the right, and that
/// lopsided void reads as unfinished (the exact complaint that started the
/// settings redesign, remade at page level). Centering splits the leftover
/// space into symmetric framing — the capped-column convention Discord and
/// macOS System Settings both follow.
///
/// Shared by every GENERAL page and each MY GAMES page ([_GameSettingsPage])
/// so they read as one design, not two. [description], when given, is a
/// muted one-line sub-head right under the title — only [_GameSettingsPage]
/// uses it ("Overrides for this game…").
Widget _settingsPage(
  BuildContext context,
  String title,
  List<Widget> children, {
  String? description,
}) {
  final theme = Theme.of(context);
  return SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(40, 30, 40, 40),
    child: Align(
      // Anchored to the sidebar's edge, not centred in whatever space is
      // left: centring made every page drift right as the window grew, so
      // the column floated instead of belonging to the sidebar beside it.
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: settingsPageContentWidth),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: theme.textTheme.display),
            if (description case final d?) ...[
              const SizedBox(height: 4),
              Text(d, style: theme.textTheme.bodyMuted),
            ],
            const SizedBox(height: 28),
            ...children,
          ],
        ),
      ),
    ),
  );
}

Widget _sectionDivider(BuildContext context) => Padding(
      // Whitespace-first grouping: the air between sections must clearly
      // exceed the air within them, or the page reads as one undifferentiated
      // wall (the "bland, don't know where to look" feedback).
      padding: const EdgeInsets.symmetric(vertical: 26),
      child: Divider(
          height: 1, thickness: 1, color: context.rewindTokens.hairline),
    );

/// The full-page's left sidebar — the ONLY navigation while Settings is
/// open (the app rail is hidden by the caller). A "GENERAL" section, then —
/// when [gameEntries] is non-empty — a "MY GAMES" section listing one row
/// per entry (same order as the rail; see [SettingsScreen.gameEntries]'s
/// doc). Row selection mirrors the app rail's own `_NavItem` treatment
/// (raised bg + a left accent bar) so the two navs read as one visual
/// language.
class _SettingsSidebar extends StatelessWidget {
  final _SettingsPage? selectedGeneralPage;
  final String? selectedGameId;
  final List<GameEntry> gameEntries;
  final ValueChanged<_SettingsPage> onSelectGeneral;
  final ValueChanged<String> onSelectGame;

  /// Close lives at the TOP-LEFT of the sidebar (the page's leading corner),
  /// not floating over the content: leading-edge placement is where a
  /// full-page view's exit affordance is conventionally looked for
  /// (maintainer request, 2026-07-19 — the old top-right overlay read as
  /// "out of the normal").
  final VoidCallback? onClose;

  /// See `SettingsScreen.recorder`.
  final Widget? recorder;

  const _SettingsSidebar({
    required this.selectedGeneralPage,
    required this.selectedGameId,
    required this.gameEntries,
    required this.onSelectGeneral,
    required this.onSelectGame,
    this.onClose,
    this.recorder,
  });

  static const _items = [
    (
      _SettingsPage.capture,
      'settingsTab:Capture',
      'Capture',
      Icons.videocam_outlined
    ),
    (
      _SettingsPage.hotkey,
      'settingsTab:Hotkey',
      'Hotkeys',
      Icons.keyboard_outlined
    ),
    (
      _SettingsPage.storage,
      'settingsTab:Storage',
      'Storage',
      Icons.folder_outlined
    ),
    (
      _SettingsPage.steam,
      'settingsTab:Steam',
      'Steam',
      Icons.emoji_events_outlined
    ),
    (_SettingsPage.about, 'settingsTab:About', 'About', Icons.info_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Container(
      width: 200,
      decoration: BoxDecoration(
        color: tokens.surface,
        border: Border(right: hairlineBorder()),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 14, 16, 12),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _CloseButton(onClose: onClose),
              ),
            ),
            if (recorder case final r?) r,
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text(
                'GENERAL',
                style: theme.textTheme.micro.copyWith(color: tokens.textMuted),
              ),
            ),
            for (final (page, keyStr, label, icon) in _items)
              _SidebarItem(
                key: ValueKey(keyStr),
                icon: icon,
                label: label,
                selected: page == selectedGeneralPage,
                onTap: () => onSelectGeneral(page),
              ),
            if (gameEntries.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                child: Text(
                  'MY GAMES',
                  style:
                      theme.textTheme.micro.copyWith(color: tokens.textMuted),
                ),
              ),
              for (final entry in gameEntries)
                _SidebarGameItem(
                  key: ValueKey('settingsGame:${entry.gameId}'),
                  entry: entry,
                  selected: entry.gameId == selectedGameId,
                  onTap: () => onSelectGame(entry.gameId),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One MY GAMES sidebar row: [GameTileAvatar] + display name — the same
/// raised-bg/left-accent-bar selection cue as [_SidebarItem], just with a
/// game icon in place of a fixed [Icon].
class _SidebarGameItem extends StatelessWidget {
  final GameEntry entry;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarGameItem({
    required this.entry,
    required this.selected,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? tokens.surfaceRaised : null,
            border: Border(
              left: BorderSide(
                color: selected ? tokens.interactive : Colors.transparent,
                width: tokens.radiusRailIndicator,
              ),
            ),
          ),
          child: Row(
            children: [
              GameTileAvatar(
                gameId: entry.gameId,
                displayName: entry.displayName,
                iconPath: entry.iconPath,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  entry.displayName,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: (selected
                          ? theme.textTheme.title
                          : theme.textTheme.body)
                      .copyWith(
                          color: selected ? tokens.interactive : tokens.text),
                ),
              ),
              // The rail shows a live dot for a running game; this list did
              // not, so Settings — the screen we specifically kept the
              // recorder on — still couldn't tell you which game was live.
              if (entry.active) ...[
                const SizedBox(width: 6),
                Semantics(
                  label: '${entry.displayName} is running',
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: tokens.armed, shape: BoxShape.circle),
                    child: const SizedBox(width: 6, height: 6),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One MY GAMES page: this game's capture mode (manual-only vs. highlights,
/// plus — for a game with a live vendor API, currently only League — the
/// event chip matrix), its buffer-length override, and a read-only
/// "Detection" line. Everything not touched here falls back to the GENERAL
/// Capture page (see the title-row description). A separate [StatefulWidget]
/// (not folded into [_SettingsScreenState]) so the caller can key it per
/// game id (`_SettingsScreenState._selectedBody`) and get fresh local state
/// on every game switch — the same reason the game hub is its own screen
/// rather than a case inside some larger state class.
class _GameSettingsPage extends StatefulWidget {
  final GameEntry entry;
  final AppSettings settings;
  final Future<void> Function(AppSettings) onChanged;

  /// Called the instant the Name field ([_GameSettingsPageState._commitName])
  /// commits, with the newly-resolved display name — lets the parent
  /// [_SettingsScreenState] keep the MY GAMES sidebar row in sync (see
  /// `_SettingsScreenState._gameNameOverrides`'s doc). Null in tests that
  /// don't care about the sidebar staying in sync.
  final void Function(String gameId, String displayName)? onRenamed;

  /// Removes this game (see [_RemoveGame]). Null hides the control — a
  /// caller with no way to actually forget a game must not offer to.
  final void Function(String gameId, {required bool deleteClips})? onRemove;

  /// See [SettingsScreen.loadWarframeHistory].
  final Future<List<WarframeSessionRecord>> Function()? loadWarframeHistory;

  const _GameSettingsPage({
    required this.entry,
    required this.settings,
    required this.onChanged,
    this.onRenamed,
    this.onRemove,
    this.loadWarframeHistory,
    super.key,
  });

  @override
  State<_GameSettingsPage> createState() => _GameSettingsPageState();
}

class _GameSettingsPageState extends State<_GameSettingsPage> {
  late int _bufferSeconds;
  late int _postEventSeconds;
  late bool _autoClip;
  late bool _recordFullSession;
  late Set<GameEventKind> _enabledEvents;
  bool _advancedOpen = false;

  /// Whether this game's name is user-renameable — false for a
  /// descriptor-registered game (League, Marvel Rivals). See
  /// `game_catalog.dart`'s `isGameRenameable` doc for why: renaming League
  /// would desync its two merged gameIds' display names, and break the All
  /// Clips bucket-by-display-name merge along with it. The Name field is
  /// hidden entirely for these rather than accepting an edit `displayNameFor`
  /// would then silently ignore.
  bool get _renameable => isGameRenameable(widget.entry.gameId);

  /// The page title — starts at [GameEntry.displayName] (a snapshot `Shell`/
  /// `_SettingsScreenState` computed when Settings opened) and is updated
  /// locally, synchronously, the instant a rename commits (see
  /// [_commitName]) rather than waiting on `main.dart`'s `onChanged`
  /// callback to asynchronously refresh `registerCustomDisplayNames`.
  late String _displayName;

  /// Non-null only when [_renameable] — no controller/focus node is created
  /// at all for a descriptor-registered game, since the field never renders.
  TextEditingController? _nameController;
  FocusNode? _nameFocus;

  /// The override actually on record as of the last commit (or, before any
  /// edit, [_snapshot]'s) — compared against in [_commitName] to decide
  /// whether there's a real change to write. Deliberately NOT re-derived by
  /// re-reading [AppSettings.configFor] at commit time: for a game with no
  /// config row yet, that call CREATES one with `displayName: null`, while
  /// the field is prefilled with the DERIVED name (equal to the catalog
  /// name here, not an override) — comparing the freshly-created `null`
  /// against that prefilled text would misread "field untouched" as "field
  /// changed" and write a redundant, spurious override.
  String? _lastOverride;

  /// Seeds local editable state from any existing [GameConfig] — read-only
  /// (unlike [AppSettings.configFor], this never creates/persists a row just
  /// because the page was opened), mirroring the game hub's own
  /// `_initLocalConfigState`.
  GameConfig get _snapshot {
    final existing = widget.settings.allConfigs
        .where((c) => c.gameId == widget.entry.gameId);
    return existing.isNotEmpty
        ? existing.first
        : GameConfig(
            gameId: widget.entry.gameId,
            bufferSeconds:
                widget.settings.bufferSecondsFor(widget.entry.gameId),
          );
  }

  @override
  void initState() {
    super.initState();
    final snapshot = _snapshot;
    _bufferSeconds = snapshot.bufferSeconds;
    _postEventSeconds = snapshot.postEventSeconds;
    _autoClip = snapshot.autoClip;
    _recordFullSession = snapshot.recordFullSession;
    _enabledEvents = Set.of(snapshot.enabledEvents);
    _displayName = widget.entry.displayName;
    if (_renameable) {
      _lastOverride = snapshot.displayName;
      _nameController = TextEditingController(text: _displayName);
      // Blur commits — same "never per keystroke" reasoning as
      // `_SettingsScreenState._commitLimit`.
      _nameFocus = FocusNode()
        ..addListener(() {
          if (!_nameFocus!.hasFocus) _commitName();
        });
    }
  }

  @override
  void dispose() {
    // This page is keyed per game id (`_SettingsScreenState._selectedBody`),
    // so switching games — or closing Settings — while the field still has
    // focus never fires the blur listener above; commit any pending edit
    // here, same reasoning as `_SettingsScreenState.dispose`'s storage-limit
    // fields.
    if (_renameable) {
      _commitName();
      _nameController!.dispose();
      _nameFocus!.dispose();
    }
    super.dispose();
  }

  /// Commits the Name field on blur/submit. An empty/whitespace field is
  /// not an error — it means "clear the override": persisted as `null`
  /// (never `''`, so `GameConfig.displayName`'s "no override" contract
  /// round-trips through JSON exactly like never having set it), and the
  /// field snaps back to the DERIVED name (`derivedDisplayNameFor` —
  /// catalog/descriptor/title-case, no override in play) instead of
  /// staying blank.
  ///
  /// A no-op write is skipped in TWO cases, not just a plain text-equality
  /// check: the field is normally seeded with the RESOLVED name (so it's
  /// never blank even with no override on record), so "the trimmed text
  /// still matches what's already shown" catches "blurred without editing"
  /// for an existing override; separately, "cleared, but there was never an
  /// override to clear" (`_lastOverride` already null) catches blurring an
  /// empty field for a game that was never renamed — without that second
  /// check, clearing an already-unrenamed field would still fire a
  /// redundant `null`-over-`null` write.
  void _commitName() {
    final controller = _nameController;
    if (controller == null) return;
    final trimmed = controller.text.trim();
    final override = trimmed.isEmpty ? null : trimmed;
    if (trimmed == _displayName ||
        (override == null && _lastOverride == null)) {
      if (controller.text != _displayName) controller.text = _displayName;
      return;
    }
    final resolved = override ?? derivedDisplayNameFor(widget.entry.gameId);
    final cfg = widget.settings.configFor(widget.entry.gameId);
    cfg.displayName = override;
    widget.settings.setConfig(cfg);
    widget.onChanged(widget.settings);
    _lastOverride = override;
    setState(() {
      _displayName = resolved;
      controller.text = resolved;
    });
    widget.onRenamed?.call(widget.entry.gameId, resolved);
  }

  /// Every write goes through this same read-mutate-persist-notify path —
  /// identical to the game hub's own setting handlers.
  GameConfig _commit(void Function(GameConfig cfg) mutate) {
    final cfg = widget.settings.configFor(widget.entry.gameId);
    mutate(cfg);
    widget.settings.setConfig(cfg);
    widget.onChanged(widget.settings);
    return cfg;
  }

  /// The selected capture mode — a single 3-way choice over the two
  /// underlying booleans: manual (hotkey only), highlights (auto-clip picked
  /// events), or full (record the whole session). Full session is exclusive
  /// of highlights: it's "the whole game" instead of picked moments (the full
  /// VOD contains every highlight anyway); the buffer + hotkey still work.
  ///
  /// [hasEvents] is not optional detail: a game with no event feed has no
  /// Highlights CARD, so resolving to 'highlights' there selected a card that
  /// isn't on screen and left BOTH visible radios empty — the mode looked
  /// unset when it wasn't. `GameConfig.autoClip` defaults to true, so every
  /// process-only game landed in exactly that state. Highlights is not a
  /// reachable mode without an event feed, so it resolves to manual.
  String _modeFor({required bool hasEvents}) => _recordFullSession
      ? 'full'
      : (_autoClip && hasEvents ? 'highlights' : 'manual');

  void _setMode(String mode) {
    setState(() {
      _autoClip = mode == 'highlights';
      _recordFullSession = mode == 'full';
    });
    _commit((cfg) {
      cfg.autoClip = _autoClip;
      cfg.recordFullSession = _recordFullSession;
    });
  }

  void _setBuffer(int seconds) {
    setState(() => _bufferSeconds = seconds);
    _commit((cfg) => cfg.bufferSeconds = seconds);
  }

  void _setPostEventSeconds(int seconds) {
    setState(() => _postEventSeconds = seconds);
    _commit((cfg) => cfg.postEventSeconds = seconds);
  }

  void _toggleEvent(GameEventKind kind, bool value) {
    setState(() {
      if (value) {
        _enabledEvents.add(kind);
      } else {
        _enabledEvents.remove(kind);
      }
    });
    _commit((cfg) => cfg.enabledEvents = Set.of(_enabledEvents));
  }

  String _detectionLabel(GameEntry entry) {
    if (entry.detection.contains(DetectionMethod.liveClientApi)) {
      return 'Live Client API (automatic)';
    }
    if (entry.detection.contains(DetectionMethod.processWatch)) {
      return 'Process: ${entry.processMatch}';
    }
    return 'Manual — no automatic detection';
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final groups = eventGroupsFor(entry);
    final defaultSeconds = widget.settings.defaultBufferSeconds;
    // Collapses "explicitly set to the same number as the global default"
    // into the same dropdown state as "never overridden" — GameConfig.
    // bufferSeconds is a plain non-nullable int (see its doc), so there is
    // no separate bit recording "this is following the default" distinct
    // from the value happening to match it; that's fine, the two are
    // behaviourally identical either way.
    final followsDefault = _bufferSeconds == defaultSeconds;

    return _settingsPage(
      context,
      _displayName,
      description: 'Overrides for this game — everything not set here '
          'follows your Capture defaults.',
      [
        if (_renameable) ...[
          _TextFieldRow(
            label: 'Name',
            field: TextField(
              key: const ValueKey('gameNameField'),
              controller: _nameController,
              focusNode: _nameFocus,
              // Commit on blur/submit ONLY — see _commitName's doc.
              onSubmitted: (_) => _nameFocus!.unfocus(),
            ),
          ),
          _sectionDivider(context),
        ],
        _TrailingRow(
          label: 'Icon',
          hint: _userIconPath != null
              ? 'Your picture'
              : 'From the game, when Rewind can find one',
          hintKey: const ValueKey('gameIconHint'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GameTileAvatar(
                key: const ValueKey('gameIconPreview'),
                gameId: widget.entry.gameId,
                displayName: _displayName,
                iconPath: _iconPath,
                size: 28,
              ),
              const SizedBox(width: 10),
              OutlinedButton(
                key: const ValueKey('chooseGameIconButton'),
                onPressed: _pickIcon,
                child: const Text('Choose…'),
              ),
              if (_userIconPath != null) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('clearGameIconButton'),
                  onPressed: _clearIcon,
                  child: const Text('Clear'),
                ),
              ],
            ],
          ),
        ),
        _sectionDivider(context),
        // One "Capture mode" section for every game — how it's captured. A
        // game with an event feed gets the Manual/Highlights choice + event
        // matrix; a process-detected/desktop game (no feed) gets a plain
        // statement instead (offering "Highlights — auto-clip the moments you
        // pick" for a game that can never produce an event was a lie, and
        // Highlights even rendered pre-selected since autoClip defaults true).
        // Both then get the full-session toggle — it applies to any game, and
        // is most useful for exactly the process-only games (full-match VODs).
        _SettingsSection(
          title: 'Capture mode',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _captureModeCards(context, hasEvents: groups.isNotEmpty),
              // No event feed → no Highlights card; say why so its absence
              // doesn't read as a bug.
              if (groups.isEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'No in-game event feed for this game yet, so there are no '
                  'highlights to auto-clip — Manual or Full session only.',
                  key: const ValueKey('noAutoClipEventsNote'),
                  style: Theme.of(context).textTheme.bodyMuted,
                ),
              ],
              // Highlights mode: the event matrix + burst-quiet delay.
              if (_modeFor(hasEvents: groups.isNotEmpty) == 'highlights') ...[
                const SizedBox(height: 12),
                Column(
                  key: const ValueKey('gameSettingsEventMatrix'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var i = 0; i < groups.length; i++) ...[
                      if (i > 0) const SizedBox(height: 12),
                      EventGroup(
                        label: groups[i].label,
                        kinds: groups[i].kinds,
                        selected: _enabledEvents,
                        onChanged: _toggleEvent,
                      ),
                    ],
                  ],
                ),
                // Relic rewards name every squad member by account id only, so
                // without yours this toggle can never save a clip.
                if (_enabledEvents.contains(GameEventKind.relicReward) &&
                    entry.gameId == warframeGameId &&
                    (widget.settings.warframeAccountId ?? '').isEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Relic reward clips need your account id, below.',
                    key: const ValueKey('relicNeedsAccountIdNote'),
                    style: Theme.of(context)
                        .textTheme
                        .bodyMuted
                        .copyWith(color: context.rewindTokens.text),
                  ),
                ],
                const SizedBox(height: 12),
                _postEventDelayRow(context),
              ],
              // Full session mode: the storage caveat.
              if (_modeFor(hasEvents: groups.isNotEmpty) == 'full') ...[
                const SizedBox(height: 10),
                Text(
                  'Records the whole game to one continuous video, alongside '
                  'your buffer/hotkey clips. Great for full-match VODs — but '
                  'session files are large and count toward your storage limit '
                  'like any clip.',
                  key: const ValueKey('fullSessionNote'),
                  style: Theme.of(context).textTheme.bodyMuted,
                ),
              ],
            ],
          ),
        ),
        if (entry.gameId == warframeGameId) ...[
          _sectionDivider(context),
          _WarframeLogSettings(
            settings: widget.settings,
            loadHistory: widget.loadWarframeHistory,
            onChanged: (s) {
              // The relic note above depends on the account id.
              setState(() {});
              return widget.onChanged(s);
            },
          ),
        ],
        _sectionDivider(context),
        _FieldRow(
          label: 'Buffer length',
          control: DropdownButtonFormField<int?>(
            key: const ValueKey('gameBufferDropdown'),
            initialValue: followsDefault ? null : _bufferSeconds,
            isExpanded: true,
            items: [
              DropdownMenuItem(
                child: Text('Use default ($defaultSeconds s)'),
              ),
              const DropdownMenuItem(value: 15, child: Text('15 s')),
              const DropdownMenuItem(value: 30, child: Text('30 s')),
              const DropdownMenuItem(value: 60, child: Text('60 s')),
              // Only added when the current value isn't already one of the
              // items above — a DropdownButtonFormField's items must have
              // unique values, and its `initialValue` must match one of them.
              if (!followsDefault &&
                  _bufferSeconds != 15 &&
                  _bufferSeconds != 30 &&
                  _bufferSeconds != 60)
                DropdownMenuItem(
                    value: _bufferSeconds, child: Text('$_bufferSeconds s')),
            ],
            onChanged: (value) => _setBuffer(value ?? defaultSeconds),
          ),
        ),
        const SizedBox(height: 4),
        _AdvancedDisclosure(
          open: _advancedOpen,
          onToggle: () => setState(() => _advancedOpen = !_advancedOpen),
          child: _FieldRow(
            label: 'Detection',
            control: Text(_detectionLabel(entry),
                style: Theme.of(context).textTheme.bodyMuted),
          ),
        ),
        _ResetToDefaults(
          describe: 'This game stops overriding anything: capture mode, '
              'buffer length and its name all follow your Capture defaults '
              'again. Its clips are not touched.',
          onReset: _resetGame,
        ),
        if (widget.onRemove case final remove?)
          _RemoveGame(
            displayName: widget.entry.displayName,
            clipCount: widget.entry.clipCount,
            clipBytes: widget.entry.totalSizeBytes,
            onRemove: ({required deleteClips}) =>
                remove(widget.entry.gameId, deleteClips: deleteClips),
          ),
      ],
    );
  }

  /// This game's icon as it should render right now — the user's pick when
  /// there is one, else whatever Rewind resolved for the row.
  String? get _iconPath => _userIconPath ?? widget.entry.iconPath;

  /// Only a USER-CHOSEN icon, which is the one the Clear button can undo:
  /// clearing a resolved icon would be meaningless, since the next
  /// resolution would put it straight back.
  String? get _userIconPath {
    final cfg = widget.settings.allConfigs
        .where((c) => c.gameId == widget.entry.gameId)
        .firstOrNull;
    return (cfg?.iconIsUserChosen ?? false) ? cfg?.iconPath : null;
  }

  /// A Wine/CrossOver game has no bundle icon to resolve and no Steam entry
  /// to look up, so it sits on a letter monogram forever — and a resolved
  /// icon can simply be the wrong one. Either way the fix is the same: let
  /// the user point at a picture.
  Future<void> _pickIcon() async {
    const group = XTypeGroup(
      label: 'Images',
      extensions: ['png', 'jpg', 'jpeg', 'icns', 'ico'],
    );
    final file = await openFile(acceptedTypeGroups: const [group]);
    if (file == null || !mounted) return; // cancelled
    final cfg = widget.settings.configFor(widget.entry.gameId)
      ..iconPath = file.path
      ..iconIsUserChosen = true;
    widget.settings.setConfig(cfg);
    setState(() {});
    await widget.onChanged(widget.settings);
  }

  void _clearIcon() {
    final cfg = widget.settings.configFor(widget.entry.gameId)
      ..iconPath = null
      ..iconIsUserChosen = false;
    widget.settings.setConfig(cfg);
    setState(() {});
    widget.onChanged(widget.settings);
  }

  /// Drops this game's overrides entirely rather than writing default values
  /// into them: a game with no config row is exactly "follows the defaults",
  /// which is what reset means here.
  void _resetGame() {
    // A fresh config carries no iconPath either, so reset drops a chosen
    // icon along with the rest of the overrides — "follows the defaults"
    // includes the icon Rewind would resolve on its own.
    final fresh = GameConfig(
      gameId: widget.entry.gameId,
      bufferSeconds: widget.settings.defaultBufferSeconds,
    );
    widget.settings.setConfig(fresh);
    widget.onChanged(widget.settings);
    setState(() {
      _autoClip = fresh.autoClip;
      _recordFullSession = fresh.recordFullSession;
      _bufferSeconds = fresh.bufferSeconds;
      _enabledEvents = {...fresh.enabledEvents};
      _nameController?.text = '';
    });
  }

  /// Under the event chips: how long to keep the burst debounce "quiet
  /// window" open after the last auto-clip event before saving (see
  /// `ClipCoordinator.burstQuiet`'s doc — a follow-up event inside this
  /// window extends the same clip). Only rendered when there's an event
  /// matrix to have a delay for; see this page's `build`.
  Widget _postEventDelayRow(BuildContext context) {
    const presets = [3, 5, 8, 10];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _FieldRow(
          label: 'Keep recording after the last event',
          control: DropdownButtonFormField<int>(
            key: const ValueKey('postEventDelayDropdown'),
            initialValue: _postEventSeconds,
            isExpanded: true,
            items: [
              for (final s in presets)
                DropdownMenuItem(value: s, child: Text('$s s')),
              // Only added when the current value isn't already one of the
              // presets above — a DropdownButtonFormField's items must have
              // unique values, and its `initialValue` must match one of
              // them (same constraint as the buffer-length dropdown).
              if (!presets.contains(_postEventSeconds))
                DropdownMenuItem(
                  value: _postEventSeconds,
                  child: Text('$_postEventSeconds s'),
                ),
            ],
            onChanged: (value) {
              if (value != null) _setPostEventSeconds(value);
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            'Another event during this window extends the same clip.',
            style: Theme.of(context).textTheme.bodyMuted,
          ),
        ),
      ],
    );
  }

  /// The capture-mode choice as cards: Manual / Highlights / Full session.
  /// The Highlights card is omitted for a game with no event feed
  /// ([hasEvents] false) — there's nothing to auto-clip — leaving Manual and
  /// Full session.
  Widget _captureModeCards(BuildContext context, {required bool hasEvents}) {
    final mode = _modeFor(hasEvents: hasEvents);
    Widget card(String cardMode, String title, String description) =>
        _PresetCard(
          key: ValueKey('captureMode:$cardMode'),
          title: title,
          description: description,
          costLine: null,
          selected: mode == cardMode,
          recommended: false,
          onTap: () => _setMode(cardMode),
        );

    final cards = <Widget>[
      Expanded(
          child: card('manual', 'Manual only',
              'Hotkey saves only — nothing automatic')),
      if (hasEvents)
        Expanded(
            child: card('highlights', 'Highlights',
                'Auto-clip the moments you pick below')),
      Expanded(
          child: card(
              'full', 'Full session', 'Record the whole game to one video')),
    ];

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(width: 10),
            cards[i],
          ],
        ],
      ),
    );
  }
}

/// One sidebar row: icon + label, a 2px accent left bar and raised-surface
/// fill when selected — the same non-colour selection cue as the app rail's
/// `_NavItem` (`widgets/nav_rail.dart`), not just a text-colour change.
class _SidebarItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _SidebarItem({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    final color = selected ? tokens.interactive : tokens.textMuted;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: selected ? tokens.surfaceRaised : null,
            border: Border(
              left: BorderSide(
                color: selected ? tokens.interactive : Colors.transparent,
                width: tokens.radiusRailIndicator,
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 10),
              Text(
                label,
                style: (selected ? theme.textTheme.title : theme.textTheme.body)
                    .copyWith(
                        color: selected ? tokens.interactive : tokens.text),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The round ✕ that returns to whatever destination was showing before
/// Settings was opened — always rendered (it's the only way out of a
/// full-page screen with no rail), a no-op when [onClose] isn't wired.
class _CloseButton extends StatelessWidget {
  final VoidCallback? onClose;

  const _CloseButton({required this.onClose});

  @override
  Widget build(BuildContext context) {
    final tokens = context.rewindTokens;
    return SizedBox(
      width: 34,
      height: 34,
      child: IconButton(
        key: const ValueKey('settingsCloseButton'),
        tooltip: 'Close settings',
        onPressed: () => onClose?.call(),
        icon: const Icon(Icons.close, size: 16),
        style: IconButton.styleFrom(
          foregroundColor: tokens.textMuted,
          // Rectangular, like every other control: this was the only circle
          // in an app whose shape language explicitly bans pills and rounds,
          // and it now sits directly above the recorder chip's dot, which
          // made the odd one out obvious.
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(tokens.radiusControl),
            side: BorderSide(color: tokens.hairline),
          ),
        ),
      ),
    );
  }
}

/// Says what an unset hotkey MEANS, next to the control that unsets it.
class _UnsetHotkeyNote extends StatelessWidget {
  final String text;

  const _UnsetHotkeyNote({required this.text, super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = context.rewindTokens;
    return Padding(
      padding: const EdgeInsets.only(
          left: _fieldLabelWidth + _fieldLabelGap, bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outlined, size: 14, color: tokens.warn),
          const SizedBox(width: 6),
          Expanded(
            child: Text(text,
                style: Theme.of(context)
                    .textTheme
                    .bodyMuted
                    .copyWith(color: tokens.warn)),
          ),
        ],
      ),
    );
  }
}

/// What the Storage page exists to answer: how close am I to the limit.
///
/// It used to print "7 clips · 270 MB" on one line and "Max storage (GB) 20"
/// in a box below, leaving the actual question — the ratio between them — as
/// arithmetic for the reader. A bar states it directly, and turns "you are
/// near the cap, clips are about to be deleted" into something visible before
/// it happens rather than after.
class _StorageMeter extends StatelessWidget {
  final int usedBytes;
  final int clipCount;

  /// The cap in GB, or null for no limit — in which case there is no ratio
  /// to draw and the meter honestly shows only the total.
  final int? limitGb;

  const _StorageMeter({
    required this.usedBytes,
    required this.clipCount,
    required this.limitGb,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    final limitBytes = limitGb == null ? null : limitGb! * 1024 * 1024 * 1024;
    final fraction = limitBytes == null || limitBytes <= 0
        ? null
        : (usedBytes / limitBytes).clamp(0.0, 1.0);
    // Amber past 80%: at that point the next few clips start evicting the
    // oldest ones, which is worth seeing BEFORE it happens.
    final nearLimit = fraction != null && fraction >= 0.8;
    final barColor = nearLimit ? tokens.warn : tokens.interactive;

    return Semantics(
      label: limitBytes == null
          ? '$clipCount clips using ${formatSize(usedBytes)}, no limit set'
          : '$clipCount clips using ${formatSize(usedBytes)} of '
              '$limitGb gigabytes, ${((fraction ?? 0) * 100).round()} percent',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(formatSize(usedBytes),
                    style: theme.textTheme.numeralLarge.copyWith(fontSize: 22)),
                const SizedBox(width: 8),
                Text(
                  limitGb == null ? 'used' : 'of $limitGb GB',
                  style: theme.textTheme.bodyMuted,
                ),
                const Spacer(),
                Text('$clipCount ${clipCount == 1 ? 'clip' : 'clips'}',
                    style: theme.textTheme.numeral
                        .copyWith(color: tokens.textDim)),
              ],
            ),
            if (fraction != null) ...[
              const SizedBox(height: 10),
              ClipRRect(
                key: const ValueKey('storageMeterBar'),
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 8,
                  child: Row(
                    // stretch, or the ColoredBoxes below size to ZERO height:
                    // a childless ColoredBox has no intrinsic size, and a Row
                    // centres rather than stretches by default — so the meter
                    // rendered as nothing at all.
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        // Floor the fill so a small-but-real usage still
                        // renders as a visible sliver instead of nothing —
                        // 270 MB of 20 GB is ~1%, which rounds away.
                        flex: (fraction * 1000).round().clamp(12, 1000),
                        child: ColoredBox(color: barColor),
                      ),
                      Expanded(
                        flex: ((1 - fraction) * 1000).round().clamp(1, 1000),
                        // A visible track: `surfaceRaised` on `bg` is too
                        // close to the page to read as a bar at all.
                        child: ColoredBox(
                            color: Colors.white.withValues(alpha: 0.13)),
                      ),
                    ],
                  ),
                ),
              ),
              if (nearLimit) ...[
                const SizedBox(height: 8),
                Text(
                  'Near the limit — the oldest unkept clips will be removed '
                  'to make room.',
                  key: const ValueKey('storageNearLimitNote'),
                  style: theme.textTheme.bodyMuted.copyWith(color: tokens.warn),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// "Reset to defaults", scoped to ONE page.
///
/// Per page rather than per row or per app, deliberately. Per row would put a
/// reset affordance beside every control and drown the controls themselves;
/// whole-app would make one button mean "throw away my hotkeys AND my storage
/// limits AND my per-game setup", which is not a thing anyone wants to press
/// by accident. A page is the unit the user is actually looking at.
///
/// [describe] must name what will change, in the confirmation, because
/// "Reset to defaults" alone gives the user no way to predict the blast
/// radius.
class _ResetToDefaults extends StatelessWidget {
  final String describe;
  final VoidCallback onReset;

  const _ResetToDefaults({required this.describe, required this.onReset});

  Future<void> _confirm(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reset to defaults?'),
        content: Text(describe),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.rewindTokens.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (ok == true) onReset();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.rewindTokens;
    return Padding(
      padding: const EdgeInsets.only(top: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(height: 1, color: tokens.hairline),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: () => _confirm(context),
            icon: const Icon(Icons.settings_backup_restore_outlined, size: 16),
            label: const Text('Reset to defaults'),
          ),
        ],
      ),
    );
  }
}

/// The destructive end of a game's settings page: forget this game.
///
/// Removal is TWO decisions, deliberately separated, because they are not
/// equally reversible. Forgetting the game — its overrides, custom name,
/// resolved icon, and the fact that anything watches it — costs nothing to
/// undo (Add game puts it back). Deleting its clips cannot be undone at all,
/// so it is an explicit opt-in checkbox rather than a consequence of the
/// button someone pressed for the other reason (a wrong icon, or a game they
/// no longer play).
class _RemoveGame extends StatefulWidget {
  final String displayName;

  /// Clips filed under this game, so the dialog can name what deleting would
  /// cost. Zero hides the checkbox entirely — an option that would do nothing
  /// is worse than no option.
  final int clipCount;
  final int clipBytes;

  /// Removes the game; `deleteClips` true also deletes [clipCount] clips.
  final void Function({required bool deleteClips}) onRemove;

  const _RemoveGame({
    required this.displayName,
    required this.clipCount,
    required this.clipBytes,
    required this.onRemove,
  });

  @override
  State<_RemoveGame> createState() => _RemoveGameState();
}

class _RemoveGameState extends State<_RemoveGame> {
  Future<void> _confirm(BuildContext context) async {
    // Owned by the dialog's own StatefulBuilder, not this State: the
    // checkbox must start clear on EVERY open, or a cancelled "yes, delete"
    // would still be armed the next time the dialog is opened.
    var deleteClips = false;
    final hasClips = widget.clipCount > 0;
    final tokens = context.rewindTokens;

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Remove ${widget.displayName}?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Rewind forgets its settings, name and icon, and stops '
                'detecting it. You can add it again at any time.',
                style: Theme.of(context).textTheme.body,
              ),
              if (hasClips) ...[
                const SizedBox(height: 16),
                CheckboxListTile(
                  key: const ValueKey('removeGameDeleteClips'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: deleteClips,
                  onChanged: (v) =>
                      setDialogState(() => deleteClips = v ?? false),
                  title: Text(
                    'Also delete ${widget.clipCount} '
                    '${widget.clipCount == 1 ? "clip" : "clips"} '
                    '(${formatSize(widget.clipBytes)})',
                    style: Theme.of(context).textTheme.body,
                  ),
                  subtitle: Text(
                    'This cannot be undone. Left unchecked, the clips stay '
                    'and the game keeps its place in the list.',
                    style: Theme.of(context)
                        .textTheme
                        .bodyMuted
                        .copyWith(color: tokens.textMuted),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('removeGameConfirmButton'),
              style: FilledButton.styleFrom(
                backgroundColor: tokens.danger,
                foregroundColor: Colors.white,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      ),
    );
    if (ok == true) widget.onRemove(deleteClips: deleteClips);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const ValueKey('removeGameButton'),
          onPressed: () => _confirm(context),
          style: OutlinedButton.styleFrom(
            foregroundColor: context.rewindTokens.danger,
          ),
          icon: const Icon(Icons.delete_outline, size: 16),
          label: const Text('Remove this game'),
        ),
      ),
    );
  }
}

/// A page section: an h3-size header + optional muted one-line description,
/// then [child] — the whitespace-grouping grammar that replaces the old
/// bordered [SettingRows] card look inside Settings (see CLAUDE.md's UI
/// layer rules: no card borders around groups here).
class _SettingsSection extends StatelessWidget {
  final String title;
  final String? description;
  final Widget child;

  const _SettingsSection({
    required this.title,
    this.description,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A small accent tick anchors each section header — the same visual
        // language as the rail's selection indicator, giving the eye a
        // scannable landmark per section ("where do I look" feedback on the
        // first full-page build: title, headers and body were too close in
        // weight for any of them to lead).
        Row(children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: tokens.interactive,
              borderRadius: BorderRadius.circular(tokens.radiusRailIndicator),
            ),
          ),
          const SizedBox(width: 8),
          Text(title, style: theme.textTheme.title),
        ]),
        if (description case final d?) ...[
          const SizedBox(height: 2),
          Padding(
            padding: const EdgeInsets.only(left: 11),
            child: Text(d, style: theme.textTheme.bodyMuted),
          ),
        ],
        const SizedBox(height: 14),
        child,
      ],
    );
  }
}

/// The one label column every settings row grammar shares, so a label and
/// the control beside it line up across pages and row types.
const double _fieldLabelWidth = 150;
const double _fieldLabelGap = 18;

/// Wide enough for the longest combo anyone binds ("Ctrl+Shift+F12") plus its
/// ✕, and no wider — see [_FieldRow.stretch].
const double _hotkeyFieldWidth = 300;

/// Fixed so an empty field and a filled one are the same size — see the
/// note in [_LimitFieldRow].
const double _limitFieldHeight = 40;

/// Warframe's two log settings: the player's own account id (EE.log names
/// every squad member's relic pick by id and never prints yours, so without
/// it relic rewards never auto-clip) and whether to keep raw EE.log copies.
/// Kept to these two on purpose — see `WarframeLogWatcher`.
class _WarframeLogSettings extends StatefulWidget {
  final AppSettings settings;
  final Future<void> Function(AppSettings) onChanged;

  final Future<List<WarframeSessionRecord>> Function()? loadHistory;

  const _WarframeLogSettings(
      {required this.settings, required this.onChanged, this.loadHistory});

  @override
  State<_WarframeLogSettings> createState() => _WarframeLogSettingsState();
}

class _WarframeLogSettingsState extends State<_WarframeLogSettings> {
  late final TextEditingController _idController =
      TextEditingController(text: widget.settings.warframeAccountId ?? '');
  final FocusNode _idFocus = FocusNode();
  String? _idError;
  WarframeAccountGuess? _guess;

  static final _accountId = RegExp(r'^[0-9a-f]{24}$');

  @override
  void initState() {
    super.initState();
    _idFocus.addListener(() {
      if (!_idFocus.hasFocus) _commitId();
    });
    if (widget.settings.warframeAccountId == null) _loadGuess();
  }

  Future<void> _loadGuess() async {
    final sessions = await widget.loadHistory?.call();
    if (!mounted || sessions == null) return;
    setState(() => _guess = guessWarframeAccountId(sessions));
  }

  void _useGuess(String id) {
    _idController.text = id;
    _commitId();
  }

  @override
  void dispose() {
    _idController.dispose();
    _idFocus.dispose();
    super.dispose();
  }

  void _commitId() {
    final value = _idController.text.trim().toLowerCase();
    if (value.isNotEmpty && !_accountId.hasMatch(value)) {
      setState(() => _idError = 'An account id is 24 characters, 0-9 and a-f.');
      return;
    }
    setState(() => _idError = null);
    final next = value.isEmpty ? null : value;
    if (next == widget.settings.warframeAccountId) return;
    widget.settings.warframeAccountId = next;
    widget.onChanged(widget.settings);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    return _SettingsSection(
      title: 'Warframe log',
      description: 'Rewind reads the EE.log Warframe writes, and saves each '
          'session\'s missions, relic rewards and trades on this computer.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _TextFieldRow(
            label: 'Your account id',
            footnote: _idError ??
                'Needed to clip YOUR relic reward: the log lists every '
                    'squad member\'s pick by account id. Stays on this '
                    'computer.',
            field: TextField(
              key: const ValueKey('warframeAccountIdField'),
              controller: _idController,
              focusNode: _idFocus,
              style: Theme.of(context).textTheme.numeral,
              onSubmitted: (_) => _idFocus.unfocus(),
            ),
          ),
          if (_guess case final guess?
              when widget.settings.warframeAccountId == null)
            _TrailingRow(
              label: 'Probably ${guess.id}',
              hint: guess.missions == 1
                  ? 'The only player in your one relic mission so far.'
                  : 'The only player in all ${guess.missions} of your relic '
                      'missions.',
              trailing: OutlinedButton(
                key: const ValueKey('useWarframeAccountGuess'),
                onPressed: () => _useGuess(guess.id),
                child: const Text('Use this id'),
              ),
            ),
          _ToggleRow(
            label: 'Keep raw Warframe logs',
            hint: 'The game deletes its log at every launch. A compressed '
                'copy (about 0.5 MB a session) lets Rewind re-read old '
                'sessions later. Never uploaded.',
            switchKey: const ValueKey('keepWarframeRawLogsSwitch'),
            value: s.keepWarframeRawLogs,
            onChanged: (v) {
              setState(() => s.keepWarframeRawLogs = v);
              widget.onChanged(s);
            },
          ),
          if (s.keepWarframeRawLogs)
            _FieldRow(
              label: 'Keep',
              stretch: false,
              control: DropdownButton<int>(
                key: const ValueKey('warframeRawLogKeepDropdown'),
                value:
                    const [10, 30, 100].contains(s.warframeRawLogKeepSessions)
                        ? s.warframeRawLogKeepSessions
                        : 30,
                items: const [
                  DropdownMenuItem(value: 10, child: Text('Last 10 sessions')),
                  DropdownMenuItem(value: 30, child: Text('Last 30 sessions')),
                  DropdownMenuItem(
                      value: 100, child: Text('Last 100 sessions')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => s.warframeRawLogKeepSessions = v);
                  widget.onChanged(s);
                },
              ),
            ),
        ],
      ),
    );
  }
}

/// A field row: a short left-aligned label, then [control] immediately after
/// at a shared left edge — for dropdowns/segmented controls, as opposed to
/// [_ToggleRow] (trailing switch) or [_TextFieldRow] (label above a
/// text-entry field).
class _FieldRow extends StatelessWidget {
  final String label;
  final Widget control;

  /// Whether the control should fill the row. True for the dropdowns and
  /// sliders that make up most rows — a device-name dropdown needs every pixel
  /// it can get. False for a control that has an intrinsic size worth keeping.
  ///
  /// This exists because `Expanded` hands its child a TIGHT width, which
  /// silently overrode a `SizedBox(width: 300)` around the hotkey fields: they
  /// rendered ~760 px wide, so an eight-character combo sat at one end of the
  /// box and its ✕ at the other. Same trap as the ListView one in CLAUDE.md —
  /// a tight incoming constraint beats any size the child asks for, and an
  /// `Align` is what lets the child choose again.
  final bool stretch;

  const _FieldRow({
    required this.label,
    required this.control,
    this.stretch = true,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
              width: _fieldLabelWidth,
              child: Text(label, style: theme.textTheme.body)),
          const SizedBox(width: _fieldLabelGap),
          Expanded(
            child: stretch
                ? control
                : Align(alignment: Alignment.centerLeft, child: control),
          ),
        ],
      ),
    );
  }
}

/// A numeric limit row: label, a field sized to its content, and — under the
/// field only — what an empty value MEANS.
///
/// One widget rather than a `_FieldRow` wrapping a column, because that is
/// what broke the alignment: the row centres its label against the CONTROL,
/// so a control that also contains a helper line (and reserved an empty line
/// when there was none) made the label sit visibly low against the box it
/// belongs to. The helper now lives outside the row's own alignment, indented
/// to the field's left edge.
///
/// The helper also replaces the old "Blank = never" PLACEHOLDER, which was a
/// hint impersonating a value: it vanished the moment you typed, and until
/// then read as though the field was already set to something.
class _LimitFieldRow extends StatelessWidget {
  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final String suffix;

  /// What an empty field MEANS, shown under it whenever it is empty.
  final String emptyLabel;

  /// Goes on the inner [TextField] — callers (and tests) address the field.
  final Key fieldKey;

  const _LimitFieldRow({
    required this.label,
    required this.controller,
    required this.focusNode,
    required this.suffix,
    required this.emptyLabel,
    required this.fieldKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SizedBox(
                  width: _fieldLabelWidth,
                  child: Text(label, style: theme.textTheme.body)),
              const SizedBox(width: _fieldLabelGap),
              SizedBox(
                // Sized to the content: a two-or-three digit number. A 200px
                // box for "20" told the user to expect something longer.
                width: 132,
                // Fixed height, or the two fields end up DIFFERENT heights:
                // with no text, the suffix's own padding drives the box, so
                // an empty field rendered ~8px taller than a filled one and
                // the two rows visibly disagreed.
                height: _limitFieldHeight,
                child: TextField(
                  key: fieldKey,
                  controller: controller,
                  focusNode: focusNode,
                  keyboardType: TextInputType.number,
                  style: theme.textTheme.numeral,
                  textAlignVertical: TextAlignVertical.center,
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                    // suffixIcon, not suffixText: Material hides prefix/suffix
                    // TEXT while a field is empty and unfocused — i.e. exactly
                    // when "days" is most needed to explain what to type.
                    // Center(widthFactor: 1) hugs the text and contributes no
                    // height of its own.
                    suffixIcon: Padding(
                      padding: const EdgeInsets.only(right: 12, left: 6),
                      child: Center(
                        widthFactor: 1,
                        child: Text(suffix,
                            style: theme.textTheme.body
                                .copyWith(color: tokens.textDim)),
                      ),
                    ),
                    suffixIconConstraints:
                        const BoxConstraints(minWidth: 0, minHeight: 0),
                  ),
                  // Commit on blur/submit ONLY — see _commitLimit's doc for
                  // the typing-"15"-passes-through-"1" data-loss bug this
                  // prevents.
                  onSubmitted: (_) => focusNode.unfocus(),
                ),
              ),
            ],
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) => value.text.trim().isEmpty
                ? Padding(
                    padding: const EdgeInsets.only(
                        left: _fieldLabelWidth + _fieldLabelGap, top: 6),
                    child: Text(emptyLabel, style: theme.textTheme.bodyMuted),
                  )
                // Nothing at all when the field HAS a value — an empty
                // reserved line is what pushed the label off-centre.
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// A toggle row: label (+ muted hint beneath it) on the left, a [Switch] at
/// the trailing edge of the column.
class _ToggleRow extends StatelessWidget {
  final String label;
  final String? hint;
  final bool value;
  final ValueChanged<bool> onChanged;
  final Key? switchKey;

  const _ToggleRow({
    required this.label,
    this.hint,
    required this.value,
    required this.onChanged,
    this.switchKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: theme.textTheme.body
                        .copyWith(fontWeight: FontWeight.w600)),
                if (hint case final h?) ...[
                  const SizedBox(height: 2),
                  Text(h, style: theme.textTheme.bodyMuted),
                ],
              ],
            ),
          ),
          const SizedBox(width: 18),
          Switch(key: switchKey, value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// A text-entry field row: label ABOVE [field] — the one place the
/// eyetracking research (see CLAUDE.md/the redesign spec) calls for
/// top-aligned labels instead of [_FieldRow]'s left-aligned ones, since a
/// field the user types into (not just picks from) is genuine data entry.
class _TextFieldRow extends StatelessWidget {
  final String label;
  final Widget field;
  final String? footnote;

  const _TextFieldRow(
      {required this.label, required this.field, this.footnote});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: theme.textTheme.body),
          const SizedBox(height: 6),
          field,
          if (footnote case final f?) ...[
            const SizedBox(height: 8),
            Text(f, style: theme.textTheme.bodyMuted),
          ],
        ],
      ),
    );
  }
}

/// A generic label(+hint)-left / arbitrary-control-right row, for rows whose
/// trailing control isn't a [Switch] (a button, a row of buttons) — "Clean
/// up now" and "Recordings folder".
class _TrailingRow extends StatelessWidget {
  final String label;
  final String? hint;
  final Key? hintKey;
  final Widget trailing;
  final String? footnote;

  const _TrailingRow({
    required this.label,
    this.hint,
    this.hintKey,
    required this.trailing,
    this.footnote,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label,
                        style: theme.textTheme.body
                            .copyWith(fontWeight: FontWeight.w600)),
                    if (hint case final h?) ...[
                      const SizedBox(height: 2),
                      Text(
                        h,
                        key: hintKey,
                        style: theme.textTheme.bodyMuted,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 18),
              trailing,
            ],
          ),
          if (footnote case final f?) ...[
            const SizedBox(height: 8),
            Text(f, style: theme.textTheme.bodyMuted),
          ],
        ],
      ),
    );
  }
}

/// One video-quality preset card: a radio dot, name (+ a small
/// "RECOMMENDED" badge on Balanced), an outcome-worded description, and a
/// mono disk-cost line — see `settings/video_preset.dart`'s design
/// provenance doc for why outcome cards + Custom beat raw fps/resolution
/// knobs as the default choice.
class _PresetCard extends StatelessWidget {
  final String title;
  final String description;

  /// The mono disk-cost line, e.g. "1080p · 60 fps · 30 s buffer ≈ 220 MB".
  /// Null omits the line entirely — the Capture-mode cards ("Manual only" /
  /// "Highlights", `_GameSettingsPage`) have no disk cost of their own to
  /// print (auto-clip doesn't change the buffer's size), unlike the video
  /// quality presets this card was originally built for.
  final String? costLine;
  final bool selected;
  final bool recommended;
  final VoidCallback onTap;

  const _PresetCard({
    required this.title,
    required this.description,
    required this.costLine,
    required this.selected,
    required this.recommended,
    required this.onTap,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Material(
      color: selected
          ? tokens.interactive.withValues(alpha: 0.07)
          : tokens.surfaceRaised,
      borderRadius: BorderRadius.circular(tokens.radiusControl),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusControl),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(tokens.radiusControl),
            border: Border.all(
                color: selected ? tokens.interactive : Colors.transparent),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  selected ? Icons.radio_button_checked : Icons.circle_outlined,
                  size: 14,
                  color: selected ? tokens.interactive : tokens.textMuted,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 2,
                      children: [
                        Text(title,
                            style: theme.textTheme.body
                                .copyWith(fontWeight: FontWeight.w700)),
                        if (recommended) const _RecommendedBadge(),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: theme.textTheme.bodyMuted
                          .copyWith(color: selected ? tokens.text : null),
                    ),
                    if (costLine case final line?) ...[
                      const SizedBox(height: 7),
                      Text(
                        line,
                        style: theme.textTheme.numeral.copyWith(
                          fontSize: 12,
                          color:
                              selected ? tokens.interactive : tokens.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RecommendedBadge extends StatelessWidget {
  const _RecommendedBadge();

  @override
  Widget build(BuildContext context) {
    final tokens = context.rewindTokens;
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: tokens.interactive),
        borderRadius: BorderRadius.circular(tokens.radiusChip),
      ),
      child: Text(
        'RECOMMENDED',
        style: theme.textTheme.micro.copyWith(color: tokens.interactive),
      ),
    );
  }
}

/// One "› Advanced options" disclosure per page max: a rotating chevron
/// button that reveals [child] with an animated size change.
class _AdvancedDisclosure extends StatelessWidget {
  final bool open;
  final VoidCallback onToggle;
  final Widget child;

  /// The toggle row's caption. Defaults to the original, still-accurate
  /// wording for the Capture/per-game usages; the Steam page passes its own
  /// ("Advanced — optional web API") since that disclosure holds a
  /// specifically-optional thing, not general advanced settings.
  final String label;

  /// Defaults to the original shared key so existing Capture/per-game call
  /// sites (and their tests) are unaffected. A page with its OWN disclosure
  /// alongside others -- currently just Steam -- passes a distinct key so
  /// tests can target it unambiguously.
  final Key toggleKey;

  const _AdvancedDisclosure({
    required this.open,
    required this.onToggle,
    required this.child,
    this.label = 'Advanced options',
    this.toggleKey = const ValueKey('advancedOptionsToggle'),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = context.rewindTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: toggleKey,
            onTap: onToggle,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedRotation(
                    turns: open ? 0.25 : 0,
                    duration:
                        motion(context, const Duration(milliseconds: 200)),
                    child: Icon(Icons.chevron_right,
                        size: 16, color: tokens.textMuted),
                  ),
                  const SizedBox(width: 6),
                  Text(label,
                      style: theme.textTheme.body
                          .copyWith(color: tokens.textMuted)),
                ],
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: motion(context, const Duration(milliseconds: 200)),
          alignment: Alignment.topLeft,
          child: open
              ? Padding(padding: const EdgeInsets.only(top: 4), child: child)
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// A press-to-record hotkey field: click it, then press the combo — no
/// typing. Typing a hotkey doesn't make sense to a user who doesn't know
/// the descriptor grammar ("Alt+F10"); pressing the actual keys does.
///
/// There's deliberately no "edit as text" fallback: every combo the
/// recorder can produce is exactly the set [HotkeyDescriptor] accepts (same
/// physical-key map [HotkeyService] binds), so text entry couldn't reach
/// any state the recorder can't. The one thing text entry offered besides
/// setting a combo — clearing it — is a dedicated clear button here instead.
class _HotkeyRecorderField extends StatefulWidget {
  final String value;
  final ValueChanged<String> onChanged;

  /// See [SettingsScreen.onHotkeyRecording] — forwarded as-is.
  final Future<void> Function(bool recording)? onRecording;

  const _HotkeyRecorderField({
    required this.value,
    required this.onChanged,
    this.onRecording,
    super.key,
  });

  @override
  State<_HotkeyRecorderField> createState() => _HotkeyRecorderFieldState();
}

class _HotkeyRecorderFieldState extends State<_HotkeyRecorderField> {
  final _focusNode = FocusNode(debugLabel: 'hotkey-recorder');
  bool _listening = false;
  String? _hint;

  @override
  void dispose() {
    // Covers navigating away from Settings mid-record (e.g. back button) —
    // the same "recording ended without a capture" case as Escape/click-away,
    // just via widget teardown instead of a key/focus event.
    if (_listening) widget.onRecording?.call(false);
    _focusNode.dispose();
    super.dispose();
  }

  void _startListening() {
    setState(() {
      _listening = true;
      _hint = null;
    });
    _focusNode.requestFocus();
    widget.onRecording?.call(true);
  }

  /// Escape or clicking away — recording ends with nothing captured, so the
  /// previously-bound hotkey needs to come back.
  void _cancel() {
    if (!mounted) return;
    setState(() {
      _listening = false;
      _hint = null;
    });
    widget.onRecording?.call(false);
  }

  void _clear() {
    setState(() {
      _listening = false;
      _hint = null;
    });
    widget.onChanged('');
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (!_listening || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _cancel();
      return KeyEventResult.handled;
    }

    final keyboard = HardwareKeyboard.instance;
    final capture = mapKeyDownToHotkey(
      event,
      alt: keyboard.isAltPressed,
      control: keyboard.isControlPressed,
      shift: keyboard.isShiftPressed,
      meta: keyboard.isMetaPressed,
    );
    switch (capture.status) {
      case HotkeyCaptureStatus.ignored:
        // Modifier held on its own, or an unsupported key — stay listening.
        return KeyEventResult.handled;
      case HotkeyCaptureStatus.rejectedNoModifier:
        setState(() => _hint = 'Hold a modifier too, e.g. Ctrl or Alt');
        return KeyEventResult.handled;
      case HotkeyCaptureStatus.accepted:
        final descriptor = capture.descriptor!.toString();
        setState(() {
          _listening = false;
          _hint = null;
        });
        // Only onChanged here: its handler already rebinds the (new) hotkey.
        // Also firing onRecording(false) would start a SECOND concurrent
        // unregisterAll+register cycle; if the two interleave, the hotkey
        // ends up registered twice and one press saves two clips. Cancel
        // paths (Escape/focus loss/dispose) still fire onRecording(false),
        // since no onChanged rebind happens there.
        widget.onChanged(descriptor);
        return KeyEventResult.handled;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final display = _listening
        ? 'Press keys…'
        : (widget.value.isEmpty ? 'Click to set a hotkey' : widget.value);
    final textColor =
        _listening ? theme.colorScheme.primary : theme.colorScheme.onSurface;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Focus(
          focusNode: _focusNode,
          onKeyEvent: _handleKeyEvent,
          onFocusChange: (hasFocus) {
            if (!hasFocus && _listening) _cancel();
          },
          child: Material(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius:
                BorderRadius.circular(context.rewindTokens.radiusControl),
            child: InkWell(
              borderRadius:
                  BorderRadius.circular(context.rewindTokens.radiusControl),
              onTap: _startListening,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  borderRadius:
                      BorderRadius.circular(context.rewindTokens.radiusControl),
                  border: Border.all(
                    color: _listening
                        ? theme.colorScheme.primary
                        : context.rewindTokens.hairline,
                    width: _listening ? 1.5 : 1,
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        display,
                        style: theme.textTheme.body.copyWith(
                            color: textColor, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (!_listening && widget.value.isNotEmpty)
                      IconButton(
                        tooltip: 'Clear hotkey',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: _clear,
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_hint != null) ...[
          const SizedBox(height: 6),
          Text(_hint!,
              style: theme.textTheme.label
                  .copyWith(color: theme.colorScheme.error)),
        ],
      ],
    );
  }
}
