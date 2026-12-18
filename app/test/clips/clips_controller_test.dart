import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart' show NotFoundException;
import 'package:solo_tube/data/static_repository.dart';
import 'package:solo_tube/features/clips/clips_controller.dart';
import 'package:solo_tube/models/clip.dart';

import '../support/fakes.dart' show FakeAuth;
import 'fakes.dart';

Future<(ProviderContainer, LocalStore)> container(FakeRepo repo, {Map<String, Object> prefs = const {}, FakeAuth? auth}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final local = await LocalStore.open();
  final c = ProviderContainer(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(repo),
      authServiceProvider.overrideWithValue(auth ?? FakeAuth()),
    ],
  );
  addTearDown(c.dispose);
  return (c, local);
}

const accountA = AuthState(AuthKind.account, uid: 'acct-a', email: 'a@example.com');
const accountB = AuthState(AuthKind.account, uid: 'acct-b', email: 'b@example.com');
const guest2 = AuthState(AuthKind.guest, uid: 'guest-2');

Future<void> settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('ClipFeedNotifier', () {
    test('loads the first page, pages on, de-duplicates and keeps request ids', () async {
      final repo = FakeRepo(
        pages: {
          ClipTab.forYou: [
            ClipPage([makeClip('a'), makeClip('b'), makeClip('c'), makeClip('d')], '1', requestId: 'req1'),
            ClipPage([makeClip('d'), makeClip('e')], null, requestId: 'req1'),
          ],
        },
      );
      final (c, _) = await container(repo);
      final sub = c.listen(clipsFeedProvider(ClipTab.forYou), (_, _) {});
      addTearDown(sub.close);
      expect(c.read(clipsFeedProvider(ClipTab.forYou)).loading, isTrue);
      await settle();
      var s = c.read(clipsFeedProvider(ClipTab.forYou));
      expect(s.items.map((x) => x.id), ['a', 'b', 'c', 'd']);
      expect(s.hasMore, isTrue);
      expect(s.requestIds['a'], 'req1');

      // Moving near the end prefetches the next page.
      c.read(clipsFeedProvider(ClipTab.forYou).notifier).setIndex(1);
      await settle();
      s = c.read(clipsFeedProvider(ClipTab.forYou));
      expect(s.items.map((x) => x.id), ['a', 'b', 'c', 'd', 'e']);
      expect(s.hasMore, isFalse);
      expect(s.index, 1);
      expect(repo.feedCalls, [(ClipTab.forYou, null), (ClipTab.forYou, '1')]);

      // No more pages: no more calls.
      c.read(clipsFeedProvider(ClipTab.forYou).notifier).setIndex(4);
      await settle();
      expect(repo.feedCalls.length, 2);
    });

    test('an error keeps what was loaded and can be retried', () async {
      final repo = FakeRepo(
        pages: {
          ClipTab.following: [
            ClipPage([makeClip('a')], null),
          ],
        },
      )..feedError = Exception('offline');
      final (c, _) = await container(repo);
      final sub = c.listen(clipsFeedProvider(ClipTab.following), (_, _) {});
      addTearDown(sub.close);
      await settle();
      var s = c.read(clipsFeedProvider(ClipTab.following));
      expect(s.error, isNotNull);
      expect(s.loadedOnce, isTrue);
      expect(s.items, isEmpty);
      repo.feedError = null;
      await c.read(clipsFeedProvider(ClipTab.following).notifier).refresh();
      s = c.read(clipsFeedProvider(ClipTab.following));
      expect(s.error, isNull);
      expect(s.items.single.id, 'a');
    });
  });

  group('SavedClipsNotifier', () {
    test('saves on the device first, then syncs', () async {
      final repo = FakeRepo()..saveGate = Completer<void>();
      final (c, local) = await container(repo);
      final n = c.read(savedClipsProvider.notifier);
      final a = makeClip('a');
      expect(n.isSaved(a), isFalse);
      final saved = await n.toggle(a);
      expect(saved, isTrue);
      expect(n.isSaved(a), isTrue);
      expect(local.savedClips.single.id, 'a', reason: 'written before the server answers');
      expect(local.pendingClipSaves, {'a': true});
      repo.saveGate!.complete();
      await settle();
      await settle();
      expect(repo.saveCalls, [('a', true)]);
      expect(local.pendingClipSaves, isEmpty);
    });

    test('a failed sync stays pending and is retried on the next launch', () async {
      final repo = FakeRepo()..saveError = Exception('offline');
      final (c, local) = await container(repo);
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      expect(local.pendingClipSaves, {'a': true});

      // Next launch: a new container over the same device storage.
      repo.saveError = null;
      final c2 = ProviderContainer(
        overrides: [localStoreProvider.overrideWithValue(local), repositoryProvider.overrideWithValue(repo), authServiceProvider.overrideWithValue(FakeAuth())],
      );
      addTearDown(c2.dispose);
      expect(c2.read(savedClipsProvider).single.id, 'a');
      await settle();
      await settle();
      expect(repo.saveCalls, [('a', true)]);
      expect(local.pendingClipSaves, isEmpty);
    });

    test('unsaving a clip the server reported as saved', () async {
      final repo = FakeRepo();
      final (c, local) = await container(repo);
      final n = c.read(savedClipsProvider.notifier);
      final a = makeClip('a', saved: true);
      expect(n.isSaved(a), isTrue);
      expect(await n.toggle(a), isFalse);
      expect(n.isSaved(a), isFalse);
      await settle();
      expect(repo.saveCalls, [('a', false)]);
      expect(n.isSaved(a), isFalse, reason: 'the stale server flag on the card must not win');
      expect(local.savedClips, isEmpty);
    });
  });

  group('SavedClipsNotifier owner', () {
    Future<(ProviderContainer, LocalStore, FakeAuth, FakeRepo)> signedIn(AuthState who) async {
      final auth = FakeAuth(state: who);
      final repo = FakeRepo()..caller = () => auth.current.uid;
      final (c, local) = await container(repo, auth: auth);
      final sub = c.listen(savedClipsProvider, (_, _) {});
      addTearDown(sub.close);
      await settle();
      return (c, local, auth, repo);
    }

    test("the next identity on the device doesn't see a signed-out account's clips", () async {
      final (c, local, auth, repo) = await signedIn(accountA);
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      expect(repo.saveCallers, ['acct-a']);

      auth.switchTo(const AuthState(AuthKind.none));
      auth.switchTo(guest2);
      await settle();
      final n = c.read(savedClipsProvider.notifier);
      expect(c.read(savedClipsProvider), isEmpty);
      expect(n.isSaved(makeClip('a')), isFalse);
      expect(local.savedClips, isEmpty);
      expect(local.savedClipsOwner, (uid: 'guest-2', guest: true));
    });

    test("an account's unsent saves are never sent with another identity, and go out when it is back", () async {
      final (c, local, auth, repo) = await signedIn(accountA);
      repo.saveError = Exception('offline');
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      expect(local.pendingClipSaves, {'a': true});

      auth.switchTo(accountB);
      await settle();
      repo.saveError = null;
      await c.read(savedClipsProvider.notifier).toggle(makeClip('b'));
      await settle();
      expect(repo.saveCalls, [('b', true)]);
      expect(repo.saveCallers, ['acct-b']);
      expect(local.parkedClipSaves, {
        'acct-a': {'a': true},
      });

      auth.switchTo(accountA);
      await settle();
      await settle();
      expect(repo.saveCalls, [('b', true), ('a', true)]);
      expect(repo.saveCallers, ['acct-b', 'acct-a']);
      expect(local.parkedClipSaves.containsKey('acct-a'), isFalse);
      expect(local.pendingClipSaves, isEmpty);
    });

    test("a guest's clips go with them into the account they sign in to", () async {
      final (c, local, auth, repo) = await signedIn(const AuthState(AuthKind.guest, uid: 'guest-1'));
      repo.saveError = Exception('offline');
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      repo.saveError = null;
      auth.switchTo(accountA);
      await settle();
      await settle();
      expect(c.read(savedClipsProvider).single.id, 'a');
      expect(repo.saveCalls, [('a', true)]);
      expect(repo.saveCallers, ['acct-a'], reason: 'sent with the account the guest became');
      expect(local.savedClipsOwner, (uid: 'acct-a', guest: false));
    });

    test('a save in flight when the identity changes is not marked done for the new one', () async {
      final (c, local, auth, repo) = await signedIn(accountA);
      repo.saveGate = Completer<void>();
      await c.read(savedClipsProvider.notifier).toggle(makeClip('a'));
      await settle();
      auth.switchTo(guest2);
      await settle();
      repo.saveGate!.complete();
      repo.saveGate = null;
      await settle();
      await settle();
      expect(c.read(savedClipsProvider), isEmpty);
      expect(local.pendingClipSaves, isEmpty, reason: "the guest has nothing to send; A's save was sent before the switch");
    });

    test('data saved before owners were recorded stays with the identity that finds it', () async {
      final auth = FakeAuth(state: accountA);
      final repo = FakeRepo();
      final (c, local) = await container(repo, auth: auth, prefs: {'saved_clips': '[${jsonEncode(makeClip('a').toJson())}]'});
      expect(c.read(savedClipsProvider).single.id, 'a');
      await settle();
      expect(c.read(savedClipsProvider).single.id, 'a');
      expect(local.savedClipsOwner, (uid: 'acct-a', guest: false));
    });
  });

  group('ClipFollowsNotifier', () {
    test('a follow saved elsewhere in the app shows in Clips', () async {
      final repo = FakeRepo();
      final (c, _) = await container(repo);
      final n = c.read(clipFollowsProvider.notifier);
      final a = makeClip('a');
      expect(n.isFollowing(a), isFalse);
      repo.notifyFollowChanged(a.channel.id, true); // e.g. the player's Follow button
      await settle();
      expect(c.read(clipFollowsProvider.notifier).isFollowing(a), isTrue);
      repo.notifyFollowChanged(a.channel.id, false);
      await settle();
      expect(n.isFollowing(a), isFalse);
    });

    test('optimistic, reverted when the server refuses', () async {
      final repo = FakeRepo();
      final (c, _) = await container(repo);
      final n = c.read(clipFollowsProvider.notifier);
      final a = makeClip('a');
      await n.set(a, true);
      expect(n.isFollowing(a), isTrue);
      expect(n.isFollowing(makeClip('b')), isTrue, reason: 'same channel');
      repo.followError = Exception('offline');
      await expectLater(n.set(a, false), throwsException);
      expect(n.isFollowing(a), isTrue);
      expect(repo.followCalls, [(a.channel.id, true)]);
    });
  });

  group('StaticRepository clips', () {
    test('a shared clip opens by its full id or the short id of the preview links', () async {
      const a = '78cfefdd-841b-59f9-a18a-f0e405436ccb', b = '78cfefdd-9999-59f9-a18a-f0e405436ccb';
      final snapshot = {
        'clips': [makeClip(a, videoId: 'vidA0000000').toJson(), makeClip(b, videoId: 'vidB0000000').toJson()],
      };
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open();
      final repo = StaticRepository(local, dio: Dio()..httpClientAdapter = _JsonAdapter({'data/clips.json': snapshot}), base: 'data');
      expect((await repo.clip(a)).id, a);
      expect((await repo.clip('78cfefdd841b')).id, a);
      expect((await repo.clip('78CFEFDD9999')).id, b);
      await expectLater(repo.clip('000000000000'), throwsA(isA<NotFoundException>()));
    });

    test('reads clips.json, ranks on the device, Following = followed channels, saves stay local', () async {
      final snapshot = {
        'clips': [
          makeClip('a', videoId: 'vidA0000000', quality: 0.9).toJson(),
          makeClip('a2', videoId: 'vidA0000000', quality: 0.85).toJson(),
          makeClip('b', videoId: 'vidB0000000', quality: 0.5, channel: 'UCother00000000000000002').toJson(),
        ],
      };
      SharedPreferences.setMockInitialValues({
        'level': 7.0,
        'topics': ['5'],
        'follows': ['UCother00000000000000002'],
      });
      final local = await LocalStore.open();
      final dio = Dio()..httpClientAdapter = _JsonAdapter({'data/clips.json': snapshot});
      final repo = StaticRepository(local, dio: dio, base: 'data');

      var page = await repo.clipsFeed(ClipTab.forYou);
      expect(page.items.map((c) => c.id), ['a', 'b', 'a2']);
      expect(page.nextCursor, isNull);
      expect(page.items[1].following, isTrue);
      expect((await repo.clipsFeed(ClipTab.forYou, cursor: 'x')).items, isEmpty);

      await local.markClipSeen('a');
      page = await repo.clipsFeed(ClipTab.forYou);
      expect(page.items.last.id, 'a', reason: 'recently seen clips go last');

      page = await repo.clipsFeed(ClipTab.following);
      expect(page.items.map((c) => c.id), ['b']);

      await local.setSavedClips([makeClip('b')]);
      page = await repo.clipsFeed(ClipTab.following);
      expect(page.items.single.saved, isTrue);
      expect((await repo.savedClips()).items.single.id, 'b');
    });

    test('a failed load is retried on the next call', () async {
      SharedPreferences.setMockInitialValues({});
      final local = await LocalStore.open();
      final adapter = _JsonAdapter({});
      final repo = StaticRepository(local, dio: Dio()..httpClientAdapter = adapter, base: 'data');
      await expectLater(repo.clipsFeed(ClipTab.forYou), throwsA(anything));
      adapter.files['data/clips.json'] = {
        'clips': [makeClip('a').toJson()],
      };
      expect((await repo.clipsFeed(ClipTab.forYou)).items.single.id, 'a');
    });
  });

  test('seen clips are bounded in time and size', () async {
    SharedPreferences.setMockInitialValues({});
    final local = await LocalStore.open();
    final now = DateTime(2026, 12, 18);
    await local.markClipSeen('old', at: now.subtract(const Duration(days: 8)));
    await local.markClipSeen('new', at: now);
    expect(local.seenClips.keys, ['new']);
    for (var i = 0; i < 510; i++) {
      await local.markClipSeen('c$i', at: now.add(Duration(seconds: i)));
    }
    expect(local.seenClips.length, 500);
    expect(local.seenClips.containsKey('c509'), isTrue);
  });
}

/// Serves JSON files by path; anything else is a 404.
class _JsonAdapter implements HttpClientAdapter {
  _JsonAdapter(this.files);
  final Map<String, Object> files;

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final f = files[options.path];
    if (f == null) return ResponseBody.fromString('not found', 404);
    return ResponseBody.fromString(
      jsonEncode(f),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
