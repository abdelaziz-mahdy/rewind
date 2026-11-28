/// Common desktop apps that are never the game a user is looking for, so the
/// "what are you playing?" lists can rank them last. Ordering only: nothing
/// here hides an app or stops it being added.
///
/// Kept general on purpose (this is a public app): widely used apps in each
/// category, not anyone's own setup. Game launchers are here because the
/// launcher window is not the game; the game itself runs as its own process.
/// A catalog or Steam match always wins over this list, so a listed prefix
/// can never demote a known game.
library;

/// macOS bundle-id prefixes.
const everydayAppBundlePrefixes = <String>[
  // System (Finder, Safari, Mail, Terminal, Xcode, ...).
  'com.apple.',
  // Browsers.
  'com.google.Chrome',
  'org.chromium.',
  'org.mozilla.',
  'com.brave.',
  'company.thebrowser.', // Arc
  'com.operasoftware.',
  'com.vivaldi.',
  'app.zen-browser.',
  // Microsoft: Edge, Office, Teams, OneDrive, VS Code.
  'com.microsoft.',
  // Chat and calls.
  'com.hnc.Discord',
  'com.tinyspeck.slackmacgap',
  'net.whatsapp.',
  'ru.keepcoder.Telegram',
  'org.telegram.',
  'org.whispersystems.signal-desktop',
  'com.facebook.archon', // Messenger
  'com.skype.',
  'us.zoom.',
  'Cisco-Systems.Spark', // Webex
  // Notes, office and design.
  'notion.id',
  'md.obsidian',
  'com.evernote.',
  'org.libreoffice.',
  'com.adobe.',
  'com.figma.',
  'com.bohemiancoding.sketch3',
  'com.linear',
  'com.readdle.',
  // Developer tools.
  'com.jetbrains.',
  'com.google.android.studio',
  'com.googlecode.iterm2',
  'com.mitchellh.ghostty',
  'dev.warp.',
  'net.kovidgoyal.kitty',
  'org.alacritty',
  'dev.zed.',
  'com.sublimetext.',
  'com.todesktop.', // Cursor and other ToDesktop-built editors
  'com.github.GitHubClient',
  'com.postmanlabs.',
  'com.docker.',
  'com.anthropic.',
  'com.openai.',
  'com.google.antigravity',
  'com.unity3d.unityhub',
  'org.godotengine.',
  'org.blenderfoundation.',
  'com.parallels.',
  'com.vmware.',
  'com.utmapp.',
  // Media.
  'com.spotify.',
  'org.videolan.',
  'com.colliderli.iina',
  'tv.plex.',
  'com.blackmagic-design.',
  // Streaming and capture.
  'com.obsproject.',
  'com.elgato.',
  'com.zcreations.rewind',
  // Game launchers (the store window, not the game).
  'com.valvesoftware.steam',
  'com.epicgames.EpicGamesLauncher',
  'net.battle.',
  'com.gog.',
  'com.codeweavers.CrossOver',
  // Utilities, passwords, cloud storage, VPNs.
  'com.google.drivefs',
  'com.getdropbox.',
  'com.1password.',
  'com.agilebits.',
  'com.bitwarden.',
  'com.raycast.',
  'com.runningwithcrayons.Alfred',
  'com.knollsoft.Rectangle',
  'com.surteesstudios.Bartender',
  'com.cloudflare.',
  'com.nordvpn.',
  'com.expressvpn.',
];

/// Windows executable names, lowercase. On Windows the app's "bundle id" is
/// the `title:class:exe` window token (see `rewind_obs_windows.c`).
const everydayAppWindowsExes = <String>{
  // System.
  'explorer.exe', 'taskmgr.exe', 'systemsettings.exe', 'notepad.exe',
  'mspaint.exe', 'snippingtool.exe', 'calculatorapp.exe', 'cmd.exe',
  'powershell.exe', 'pwsh.exe', 'windowsterminal.exe', 'searchhost.exe',
  'shellexperiencehost.exe', 'startmenuexperiencehost.exe',
  'textinputhost.exe',
  // Browsers.
  'chrome.exe', 'msedge.exe', 'firefox.exe', 'brave.exe', 'opera.exe',
  'vivaldi.exe', 'arc.exe', 'zen.exe',
  // Chat and calls.
  'discord.exe', 'slack.exe', 'whatsapp.exe', 'telegram.exe',
  'ms-teams.exe', 'teams.exe', 'zoom.exe', 'skype.exe', 'signal.exe',
  // Notes, office and design.
  'winword.exe', 'excel.exe', 'powerpnt.exe', 'outlook.exe', 'olk.exe',
  'onenote.exe', 'notion.exe', 'obsidian.exe', 'acrobat.exe',
  'acrord32.exe', 'figma.exe',
  // Developer tools.
  'code.exe', 'devenv.exe', 'idea64.exe', 'pycharm64.exe', 'rider64.exe',
  'webstorm64.exe', 'clion64.exe', 'studio64.exe', 'cursor.exe', 'zed.exe',
  'sublime_text.exe', 'notepad++.exe', 'githubdesktop.exe', 'postman.exe',
  'docker desktop.exe', 'unity hub.exe', 'unity.exe', 'unrealeditor.exe',
  'blender.exe', 'claude.exe', 'chatgpt.exe',
  // Media.
  'spotify.exe', 'vlc.exe', 'mpc-hc64.exe', 'itunes.exe', 'applemusic.exe',
  // Streaming and capture.
  'obs64.exe', 'streamlabs obs.exe', 'medal.exe', 'nvidia app.exe',
  'rewind.exe',
  // Game launchers (the store window, not the game).
  'steam.exe', 'steamwebhelper.exe', 'epicgameslauncher.exe',
  'battle.net.exe', 'eadesktop.exe', 'ubisoftconnect.exe', 'upc.exe',
  'galaxyclient.exe', 'riotclientux.exe', 'riotclientservices.exe',
  'xboxpcapp.exe',
  // Utilities, passwords, cloud storage.
  'onedrive.exe', 'dropbox.exe', 'googledrivefs.exe', '1password.exe',
  'bitwarden.exe', '7zfm.exe', 'winrar.exe', 'powertoys.exe',
  'everything.exe',
};

/// Whether [bundleId] (a macOS bundle id or a Windows window token) belongs
/// to a common non-game app from the lists above.
bool isEverydayApp(String bundleId) {
  if (bundleId.isEmpty) return false;
  if (everydayAppBundlePrefixes.any(bundleId.startsWith)) return true;
  final exe = bundleId.split(':').last.toLowerCase();
  return everydayAppWindowsExes.contains(exe);
}
