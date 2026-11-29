import 'package:flutter_test/flutter_test.dart';
import 'package:rewind/src/games/everyday_apps.dart';

void main() {
  test('common macOS apps across categories are everyday apps', () {
    for (final id in [
      'com.apple.finder',
      'com.google.Chrome',
      'org.mozilla.firefox',
      'com.microsoft.VSCode',
      'com.hnc.Discord',
      'com.jetbrains.intellij.ce',
      'com.spotify.client',
      'com.obsproject.obs-studio',
      'com.valvesoftware.steam',
      'com.zcreations.rewind',
    ]) {
      expect(isEverydayApp(id), isTrue, reason: id);
    }
  });

  test('Windows window tokens match on the exe name, any case', () {
    expect(isEverydayApp('Inbox:Chrome_WidgetWin_1:chrome.exe'), isTrue);
    expect(isEverydayApp('Friends:Chrome_WidgetWin_1:Discord.exe'), isTrue);
    expect(isEverydayApp('Steam:SDL_app:steamwebhelper.exe'), isTrue);
  });

  test('games and unknown apps are not everyday apps', () {
    for (final id in [
      '', // Wine game: no bundle id
      'com.riotgames.league.teamfighttactics',
      'unity.Some Studio.Some Game',
      'Hollow:UnityWndClass:Hollow.exe',
      'Penguin Hotel:UnrealWindow:PenguinHotel-Win64-Shipping.exe',
    ]) {
      expect(isEverydayApp(id), isFalse, reason: id);
    }
  });
}
