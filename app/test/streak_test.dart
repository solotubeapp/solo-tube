import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/models/learning.dart';

import 'support/fakes.dart';

void main() {
  group('computeStreak', () {
    test('cases mirror the server', () {
      expect(computeStreak([], '2026-12-18'), (current: 0, best: 0, todayActive: false));
      expect(computeStreak(['2026-12-18'], '2026-12-18'), (current: 1, best: 1, todayActive: true));
      // Still alive until today ends.
      expect(computeStreak(['2026-12-16', '2026-12-17'], '2026-12-18'), (current: 2, best: 2, todayActive: false));
      // Broken: last active two days ago.
      expect(computeStreak(['2026-12-15', '2026-12-16'], '2026-12-18'), (current: 0, best: 2, todayActive: false));
      expect(computeStreak(['2026-12-01', '2026-12-02', '2026-12-03', '2026-12-17', '2026-12-18'], '2026-12-18'), (current: 2, best: 3, todayActive: true));
      // Month, year and leap-day boundaries.
      expect(computeStreak(['2026-11-29', '2026-11-30', '2026-12-01'], '2026-12-01').current, 3);
      expect(computeStreak(['2025-12-31', '2026-01-01'], '2026-01-02').current, 2);
      expect(computeStreak(['2028-02-28', '2028-02-29', '2028-03-01'], '2028-03-01').current, 3);
      // Future days (clock moved back) are ignored.
      expect(computeStreak(['2026-12-18', '2026-12-19'], '2026-12-18'), (current: 1, best: 1, todayActive: true));
    });

    test('a DST change (23- or 25-hour day) does not break a run', () {
      // Dates are compared as UTC calendar days, never as 24-hour spans of local time.
      expect(computeStreak(['2026-03-28', '2026-03-29', '2026-03-30'], '2026-03-30').current, 3);
      expect(computeStreak(['2026-10-24', '2026-10-25', '2026-10-26'], '2026-10-26').current, 3);
    });
  });

  group('day keys', () {
    test('the learner\'s date depends on their UTC offset', () {
      final t = DateTime.utc(2026, 12, 18, 17, 30); // 00:30 next day in Hanoi
      expect(dayKeyAt(t, 0), '2026-12-18');
      expect(dayKeyAt(t, 7 * 60), '2026-12-19');
      expect(dayKeyAt(t, -10 * 60), '2026-12-18');
      expect(dayKeyAt(DateTime.utc(2026, 12, 18, 5), -10 * 60), '2026-12-17');
      expect(dayKeyAt(DateTime.utc(2026, 12, 31, 23, 59), 14 * 60), '2027-01-01');
    });

    test('local dates', () {
      expect(dayKey(DateTime(2026, 1, 5, 23, 59)), '2026-01-05');
      expect(dayKey(DateTime(2026, 1, 6)), '2026-01-06');
    });
  });

  group('StreakNotifier', () {
    test('a minute of video, one review or one dictation sentence makes the day active', () async {
      var now = DateTime(2026, 12, 18, 9);
      final e = await makeEnv(now: () => now, repo: FakeRepo(syncs: false));
      await e.streak.recordActivity(ActivityKind.watch, seconds: 45);
      expect(e.read(streakProvider).days, isEmpty);
      await e.streak.recordActivity(ActivityKind.watch, seconds: 15);
      expect(e.read(streakProvider).days, {'2026-12-18'});

      now = DateTime(2026, 12, 19, 20);
      await e.streak.recordActivity(ActivityKind.dictation);
      now = DateTime(2026, 12, 20, 0, 1);
      await e.streak.recordActivity(ActivityKind.review);
      expect(e.read(streakProvider).at(now).current, 3);
      expect(e.read(streakProvider).at(now).todayActive, isTrue);
      expect(e.read(streakProvider).activeDaysInMonth(2026, 12), 3);
    });

    test('watch time on two sides of midnight counts for each day separately', () async {
      var now = DateTime(2026, 12, 18, 23, 59, 30);
      final e = await makeEnv(now: () => now, repo: FakeRepo(syncs: false));
      await e.streak.recordActivity(ActivityKind.watch, seconds: 40);
      now = DateTime(2026, 12, 19, 0, 0, 30);
      await e.streak.recordActivity(ActivityKind.watch, seconds: 40);
      expect(e.read(streakProvider).days, isEmpty);
      await e.streak.recordActivity(ActivityKind.watch, seconds: 20);
      expect(e.read(streakProvider).days, {'2026-12-19'});
    });

    test('streak survives a restart and is kept on the device in static mode', () async {
      final now = DateTime(2026, 12, 18, 9);
      final e = await makeEnv(now: () => now, repo: FakeRepo(syncs: false));
      await e.streak.recordActivity(ActivityKind.review);
      final raw = e.local.streak!;
      final e2 = await makeEnv(now: () => now, repo: FakeRepo(syncs: false), prefs: {'streak': jsonEncode(raw)});
      expect(e2.read(streakProvider).days, {'2026-12-18'});
      expect(e2.repo.calls, isEmpty);
    });

    test('a newly active day is synced once; offline days are sent later; server days are merged', () async {
      final now = DateTime(2026, 12, 18, 9);
      final repo = FakeRepo();
      repo.activity['2026-12-16'] = const ActivityTotals(reviews: 2); // from another device
      final e = await makeEnv(now: () => now, repo: repo);
      repo.offline = true;
      await e.streak.recordActivity(ActivityKind.review);
      await e.streak.recordActivity(ActivityKind.review); // already active: no new request
      await settle();
      repo.offline = false;
      await e.streak.sync();
      expect(repo.activity['2026-12-18']!.reviews, 2);
      expect(e.read(streakProvider).days, {'2026-12-16', '2026-12-18'});
      final sent = repo.calls.where((c) => c.startsWith('activity 2026')).length;
      await e.streak.sync();
      expect(repo.calls.where((c) => c.startsWith('activity 2026')).length, sent, reason: 'nothing pending');
    });

    test('signing out of an account starts a fresh streak for the new guest', () async {
      final now = DateTime(2026, 12, 18, 9);
      final e = await makeEnv(
        now: () => now,
        auth: FakeAuth(state: const AuthState(AuthKind.account, uid: 'acct')),
      );
      e.container.listen(streakProvider, (_, _) {}); // on screen (Profile): follows sign-in changes
      await e.streak.recordActivity(ActivityKind.review);
      await settle();
      expect(e.read(streakProvider).days, isNotEmpty);
      e.repo.offline = true;
      e.auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-9'));
      await settle();
      expect(e.read(streakProvider).days, isEmpty);
    });

    test('days an account had not sent when it signed out are sent when it signs in again', () async {
      final now = DateTime(2026, 12, 18, 9);
      final e = await makeEnv(
        now: () => now,
        auth: FakeAuth(state: const AuthState(AuthKind.account, uid: 'acct')),
      );
      e.container.listen(streakProvider, (_, _) {});
      await settle();
      e.repo.offline = true;
      await e.streak.recordActivity(ActivityKind.dictation);
      await settle();
      e.auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-9'));
      await settle();
      expect(e.read(streakProvider).days, isEmpty, reason: 'the guest does not get the account\'s days');
      expect(e.repo.activity, isEmpty);
      // The guest is active too, then the account signs in again (online).
      await e.streak.recordActivity(ActivityKind.review);
      e.repo.offline = false;
      e.auth.switchTo(const AuthState(AuthKind.account, uid: 'acct'));
      await settle();
      await e.streak.sync();
      expect(e.repo.activity['2026-12-18']!.dictation, 1);
      expect(e.repo.activity['2026-12-18']!.reviews, 1);
      expect(e.read(streakProvider).days, {'2026-12-18'});
    });

    test("an account's unsent days, parked when it signed out, survive a restart and are sent when it signs in", () async {
      final now = DateTime(2026, 12, 18, 9);
      final e = await makeEnv(now: () => now, auth: FakeAuth(state: const AuthState(AuthKind.account, uid: 'acct')));
      e.container.listen(streakProvider, (_, _) {});
      await settle();
      e.repo.offline = true;
      await e.streak.recordActivity(ActivityKind.dictation);
      await settle();
      e.auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-9'));
      await settle();
      final raw = e.local.streak!;
      expect((raw['parked'] as Map).keys, ['acct']);
      // The app restarts as the guest, then the account signs in again online.
      final e2 = await makeEnv(
        now: () => now,
        auth: FakeAuth(state: const AuthState(AuthKind.guest, uid: 'guest-9')),
        prefs: {'streak': jsonEncode(raw)},
      );
      e2.container.listen(streakProvider, (_, _) {});
      await settle();
      expect(e2.repo.activity, isEmpty);
      e2.auth.switchTo(const AuthState(AuthKind.account, uid: 'acct'));
      await settle();
      await e2.streak.sync();
      expect(e2.repo.activity['2026-12-18']!.dictation, 1);
      expect(e2.read(streakProvider).days, {'2026-12-18'});
    });
  });
}
