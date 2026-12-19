// The app builds its screens with `const`; a screen built at run time (a key
// that only exists then) must still hand that key to Flutter, so a test or a
// parent can find it again.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/flashcards/flashcard_screen.dart';
import 'package:solo_tube/features/premium/devices_screen.dart';
import 'package:solo_tube/features/premium/stats_screen.dart';
import 'package:solo_tube/features/profile/profile_screen.dart';
import 'package:solo_tube/features/profile/settings_screen.dart';
import 'package:solo_tube/features/profile/video_list_screens.dart';
import 'package:solo_tube/features/seasonal/seasonal_home.dart';
import 'package:solo_tube/features/streak/streak_screen.dart';
import 'package:solo_tube/features/words/words_screen.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/premium.dart';

void main() {
  final screens = <String, Widget Function(Key)>{
    'Saved videos': (k) => SavedVideosScreen(key: k),
    'Watch history': (k) => WatchHistoryScreen(key: k),
    'Stats': (k) => StatsScreen(key: k),
    'Profile': (k) => ProfileScreen(key: k),
    'Settings': (k) => SettingsScreen(key: k),
    'Streak': (k) => StreakScreen(key: k),
    'Words': (k) => WordsScreen(key: k),
    'Flashcards': (k) => FlashcardScreen(key: k),
    'Devices': (k) => DevicesScreen(key: k),
    'Device limit': (k) => DeviceLimitScreen(key: k),
    'Seasonal playlist banner': (k) => SeasonalPlaylistBanner(key: k),
  };
  for (final e in screens.entries) {
    test('${e.key} keeps the key it is built with', () {
      final k = UniqueKey();
      expect(e.value(k).key, same(k));
    });
  }

  test('the limit errors built at run time say what they are', () {
    final Object words = WordLimitException();
    final Object devices = DeviceRemovalLimitException();
    expect(words, isA<WordLimitException>());
    expect('$words', 'saved word limit reached');
    expect(devices, isA<DeviceRemovalLimitException>());
  });
}
