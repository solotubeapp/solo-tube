import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/entitlements.dart';
import 'package:solo_tube/core/streak.dart';
import 'package:solo_tube/core/words.dart';
import 'package:solo_tube/models/fsrs.dart';

import 'support/fakes.dart';

final now = DateTime.utc(2026, 12, 18, 10);

void main() {
  group('Free limit', () {
    test('the 51st word is refused on Free; Premium and server-unlimited accounts bypass it', () async {
      final e = await makeEnv(now: () => now);
      e.repo.offline = true; // limits are enforced on the device too
      for (var i = 0; i < FreeLimits.savedWords; i++) {
        expect(await e.words.save(word('w$i')), SaveResult.saved);
      }
      expect(await e.words.save(word('extra')), SaveResult.limitReached);
      expect(e.read(savedWordsProvider), hasLength(50));
      // Re-saving a word already in the list is not a new word.
      expect(await e.words.save(word('w3')), SaveResult.saved);

      await e.read(entitlementProvider.notifier).setDevPremium(true);
      expect(await e.words.save(word('extra')), SaveResult.saved);
      expect(e.read(savedWordsProvider), hasLength(51));
    });

    test('the server saying the account is unlimited lifts the device cap', () async {
      final repo = FakeRepo()..limit = null;
      final e = await makeEnv(repo: repo, words: [for (var i = 0; i < 50; i++) word('w$i')]);
      await e.words.sync();
      expect(await e.words.save(word('extra')), SaveResult.saved);
    });

    test('a word the server refuses (its list filled up on another device) leaves the queue and the list', () async {
      final repo = FakeRepo()..putRejections = {'grind'};
      final e = await makeEnv(repo: repo);
      await e.words.save(word('grind'));
      await e.words.sync();
      expect(e.words.pendingChanges, 0);
      expect(e.words.contains('grind'), isFalse);
    });
  });

  group('offline queue', () {
    test('changes made offline are kept, survive a restart and are sent in order once online', () async {
      final e = await makeEnv();
      e.repo.offline = true;
      await e.words.save(word('commute'));
      await e.words.save(word('grind'));
      await e.words.remove('grind');
      await e.words.sync();
      expect(e.words.pendingChanges, 2); // put commute, delete grind (its put superseded)

      // A new container on the same storage = app restart.
      final restarted = await makeEnv(repo: e.repo, prefs: {'saved_words': _raw(e, 'saved_words'), 'words_sync': _raw(e, 'words_sync')});
      expect(restarted.words.pendingChanges, 2);
      e.repo.offline = false;
      await restarted.words.sync();
      expect(restarted.words.pendingChanges, 0);
      expect(e.repo.calls.where((c) => c.startsWith('put') || c.startsWith('delete')), ['put commute', 'delete grind']);
      expect(e.repo.server.keys, containsAll(['commute', 'grind']));
      expect(e.repo.server['grind'], isNull);
    });

    test('a request the server rejects for good does not block the queue', () async {
      final repo = _RejectingRepo();
      final e = await makeEnv(repo: repo);
      await e.words.save(word('bad'));
      await e.words.save(word('good'));
      await e.words.sync();
      expect(e.words.pendingChanges, 0);
      expect(repo.server.keys, ['good']);
    });

    test('words saved before sync existed (wave 1) are uploaded once', () async {
      final e = await makeEnv(words: [word('old1'), word('old2')]);
      expect(e.words.pendingChanges, 2);
      await settle();
      expect(e.repo.server.keys, unorderedEquals(['old1', 'old2']));
      expect(e.words.pendingChanges, 0);
    });
  });

  group('pull and merge', () {
    test('changes from other devices arrive; deleted words go; our unsent change wins', () async {
      final e = await makeEnv();
      await e.words.save(word('commute'));
      await e.words.save(word('grind'));
      await e.words.sync();
      // Another device: deletes grind, updates commute, adds punctual.
      e.repo.serverDelete('grind');
      e.repo.serverPut(word('commute', meaning: 'đi làm'));
      e.repo.serverPut(word('punctual'));
      // Meanwhile, offline, this device deletes commute.
      e.repo.offline = true;
      await e.words.remove('commute');
      e.repo.offline = false;
      // Push happens first, so the server's commute is deleted before the pull.
      await e.words.sync();
      final keys = e.read(savedWordsProvider).map((w) => w.key).toSet();
      expect(keys, {'punctual'});
    });

    test('pulled cards replace local scheduling state', () async {
      final e = await makeEnv();
      await e.words.save(word('commute'));
      await e.words.sync();
      e.repo.serverPut(word('commute', card: reviewCard(now, inDays: 30, stability: 40)));
      await e.words.sync();
      expect(e.words.find('commute')!.flashcard.stability, 40);
    });

    test('a guest who signs in takes their words to the account; signing out leaves them behind', () async {
      final e = await makeEnv();
      await e.words.save(word('commute'));
      await e.words.sync();
      // Sign in lands on an existing account (another uid) that has other words.
      final account = FakeRepo();
      account.serverPut(word('punctual'));
      final e2 = await makeEnv(
        repo: account,
        auth: FakeAuth(state: const AuthState(AuthKind.guest, uid: 'guest-1')),
        prefs: {'saved_words': _raw(e, 'saved_words'), 'words_sync': _raw(e, 'words_sync')},
      );
      await settle();
      e2.auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-1'));
      await settle();
      await e2.words.sync();
      expect(account.server.keys, containsAll(['commute', 'punctual']));
      expect(e2.read(savedWordsProvider).map((w) => w.key).toSet(), {'commute', 'punctual'});

      // Sign out: a fresh guest must not get the account's words. (Offline, so the
      // fake server, which does not separate users, can't hand them back.)
      account.offline = true;
      e2.auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-2'));
      await settle();
      await e2.words.sync();
      expect(e2.read(savedWordsProvider), isEmpty);
      expect(account.server.keys, containsAll(['commute', 'punctual']));
    });
  });

  group('reviews', () {
    test('a review reschedules on the device, counts for the streak and syncs', () async {
      final e = await makeEnv(now: () => now);
      await e.words.save(word('commute', savedAt: now));
      await e.words.sync();
      final r = e.words.review('commute', Rating.good)!;
      expect(r.after.state, CardState.review);
      expect(e.words.find('commute')!.flashcard.due, now.add(const Duration(days: 2)));
      await settle();
      expect(e.repo.reviews, hasLength(1));
      expect(e.repo.reviews.single['rating'], 3);
      expect(e.read(streakProvider).days, contains('2026-12-18'));
    });

    test('answers are held during a session, undo takes back the last one, the rest go in one batch', () async {
      final e = await makeEnv(now: () => now);
      for (final l in ['a1', 'a2', 'a3']) {
        await e.words.save(word(l, savedAt: now));
      }
      await e.words.sync();
      e.words.beginSession();
      e.words.review('a1', Rating.good);
      e.words.review('a2', Rating.again);
      final last = e.words.review('a3', Rating.good)!;
      await e.words.sync();
      expect(e.repo.reviews, isEmpty);
      expect(e.words.undoReview(last), isTrue);
      expect(e.words.find('a3')!.flashcard.isNew, isTrue);
      e.words.endSession();
      await settle();
      expect(e.repo.calls.where((c) => c.startsWith('reviews')), ['reviews 2']);
      expect(e.repo.reviews.map((r) => r['lemma']), ['a1', 'a2']);
      expect(e.words.undoReview(last), isFalse);
    });

    test('remove mastered words', () async {
      final e = await makeEnv(now: () => now);
      await e.words.save(word('known', card: reviewCard(now, inDays: 40, stability: 60)));
      await e.words.save(word('fresh'));
      expect(await e.words.removeMastered(), 1);
      expect(e.read(savedWordsProvider).map((w) => w.key), ['fresh']);
    });

    test('remove + restore keeps the flashcard', () async {
      final e = await makeEnv(now: () => now);
      await e.words.save(word('known', card: reviewCard(now, inDays: 3)));
      final gone = await e.words.remove('known');
      await e.words.restore(gone!);
      expect(e.words.find('known')!.flashcard.stability, 5);
    });
  });

  group('buckets and labels', () {
    final local = DateTime(2026, 12, 18, 10);
    test('due, learning, mastered', () {
      expect(bucketOf(word('x', card: reviewCard(local, inDays: -1)), local), WordBucket.review);
      expect(bucketOf(word('x', card: reviewCard(local, inDays: 3)), local), WordBucket.learning);
      expect(bucketOf(word('x', card: reviewCard(local, inDays: 30, stability: 30)), local), WordBucket.mastered);
      expect(bucketOf(word('x', savedAt: local.toUtc()), local), WordBucket.review); // a new word is due at once
    });

    test('due labels', () {
      String label(double d) => dueLabel(word('x', card: reviewCard(local, inDays: d)), local);
      expect(label(-2), 'Due today');
      expect(label(0.2), 'Due today');
      expect(label(1), 'Tomorrow');
      expect(label(3), 'In 3 days');
      expect(label(7), 'In 1 week');
      expect(label(16), 'In 2 weeks');
      expect(label(45), 'In 1 month');
      expect(dueLabel(word('x', card: reviewCard(local, inDays: 30, stability: 30)), local), 'Mastered');
    });
  });

  test('static mode keeps everything on the device', () async {
    final e = await makeEnv(repo: FakeRepo(syncs: false));
    await e.words.save(word('commute'));
    await e.words.sync();
    expect(e.repo.calls, isEmpty);
    expect(e.local.savedWords.single.key, 'commute');
    // Nothing piles up in the outbox; undo still works inside a session.
    expect(e.words.pendingChanges, 0);
    e.words.beginSession();
    final r = e.words.review('commute', Rating.again)!;
    await e.words.sync();
    expect(e.words.undoReview(r), isTrue);
    e.words.review('commute', Rating.good);
    e.words.endSession();
    await settle();
    expect(e.words.pendingChanges, 0);
    expect(e.words.find('commute')!.flashcard.state, CardState.review);
  });
}

String _raw(Env e, String key) => switch (key) {
  'saved_words' => jsonEncode([for (final w in e.local.savedWords) w.toJson()]),
  _ => jsonEncode(e.local.wordsSync),
};

class _RejectingRepo extends FakeRepo {
  @override
  Future<void> putWord(w, String lang) async {
    if (w.key == 'bad') throw httpError(400);
    return super.putWord(w, lang);
  }
}
