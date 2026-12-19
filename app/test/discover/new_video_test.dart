import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/features/channels/channel_widgets.dart';
import 'package:solo_tube/models/discover_models.dart';

// QA round 5, iPhone L2: a 6-year-old upload was called "new".
void main() {
  final now = DateTime.utc(2026, 12, 19, 12);

  test('isNewVideo: news for 30 days, then not', () {
    expect(newVideoWindow, const Duration(days: 30));
    expect(isNewVideo(now, now: now), isTrue);
    expect(isNewVideo(now.subtract(const Duration(days: 29, hours: 23)), now: now), isTrue);
    expect(isNewVideo(now.subtract(newVideoWindow), now: now), isFalse);
    expect(isNewVideo(now.subtract(const Duration(days: 6 * 365)), now: now), isFalse);
    expect(isNewVideo(DateTime.now()), isTrue, reason: 'now defaults to the clock');
  });

  test('latestVideoMeta: "new video" while recent, "latest video" after', () {
    expect(latestVideoMeta(now, now: now), 'new video today');
    expect(latestVideoMeta(now.subtract(const Duration(hours: 3)), now: now), 'new video 3 hours ago');
    expect(latestVideoMeta(now.subtract(const Duration(days: 20)), now: now), 'new video 2 weeks ago');
    expect(latestVideoMeta(now.subtract(const Duration(days: 45)), now: now), 'latest video last month');
    expect(latestVideoMeta(now.subtract(const Duration(days: 6 * 365)), now: now), 'latest video 6 years ago');
  });
}
