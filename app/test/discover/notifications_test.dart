import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/features/channels/follow_controller.dart';
import 'package:solo_tube/features/notifications/notifications_controller.dart';
import 'package:solo_tube/models/discover_models.dart';

import 'fakes.dart';

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 10));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('routeFromPush', () {
    test('only known in-app routes are opened', () {
      expect(routeFromPush({'route': '/watch/abcdefghijk'}), '/watch/abcdefghijk');
      expect(routeFromPush({'route': '/channel/UCaaaaaaaaaaaaaaaaaaaaaa'}), '/channel/UCaaaaaaaaaaaaaaaaaaaaaa');
      expect(routeFromPush({'route': '/notifications'}), '/notifications');
      expect(routeFromPush({'route': 'https://evil.example/x'}), isNull);
      expect(routeFromPush({'route': '/watch/abc/../../profile'}), isNull);
      expect(routeFromPush({}), isNull);
    });

    test('falls back to the video id', () {
      expect(routeFromPush({'video_id': 'abcdefghijk'}), '/watch/abcdefghijk');
      expect(routeFromPush({'route': '/bad', 'video_id': 'abcdefghijk'}), '/watch/abcdefghijk');
      expect(routeFromPush({'video_id': 'short'}), isNull);
    });
  });

  group('inbox', () {
    test('loads items and the unread count; opening marks everything read', () async {
      final repo = FakeRepo()
        ..inbox = [inboxItem('1'), inboxItem('2'), inboxItem('3', read: true)]
        ..unread = 2;
      final c = discoverContainer(await memoryStore(), repo);
      addTearDown(c.dispose);
      c.listen(inboxProvider, (_, _) {});
      await settle();
      expect(c.read(inboxProvider).items, hasLength(3));
      expect(c.read(unreadCountProvider), 2);

      await c.read(inboxProvider.notifier).markAllRead();
      expect(c.read(unreadCountProvider), 0);
      expect(repo.readCalls.single.all, isTrue);
      // The dots stay for this visit so the learner sees what is new.
      expect(c.read(inboxProvider).items.where((i) => !i.read), hasLength(2));
    });

    test('nothing unread: no server call', () async {
      final repo = FakeRepo()..inbox = [inboxItem('1', read: true)];
      final c = discoverContainer(await memoryStore(), repo);
      addTearDown(c.dispose);
      c.listen(inboxProvider, (_, _) {});
      await settle();
      await c.read(inboxProvider.notifier).markAllRead();
      expect(repo.readCalls, isEmpty);
    });

    test('a foreground push refreshes the badge', () async {
      final repo = FakeRepo();
      final push = FakePush(permitted: true);
      final c = discoverContainer(await memoryStore(), repo, push: push);
      addTearDown(c.dispose);
      c.listen(unreadCountProvider, (_, _) {});
      await c.read(pushControllerProvider.notifier).start();
      await settle();
      expect(c.read(unreadCountProvider), 0);
      repo.unread = 4;
      push.foregrounds.add({'type': 'new_video', 'video_id': 'abcdefghijk'});
      await settle();
      expect(c.read(unreadCountProvider), 4);
    });
  });

  group('inbox paging and opened pushes', () {
    test('Load more appends the next page once, skipping items already shown; errors keep the list', () async {
      final repo = _PagedRepo();
      final c = discoverContainer(await memoryStore(), repo);
      addTearDown(c.dispose);
      c.listen(inboxProvider, (_, _) {});
      await settle();
      final inbox = c.read(inboxProvider.notifier);
      expect(c.read(inboxProvider).items.map((i) => i.id), ['1', '2']);
      expect(c.read(inboxProvider).hasMore, isTrue);

      repo.failNext = true;
      await inbox.loadMore();
      expect(c.read(inboxProvider).error, isNotNull);
      expect(c.read(inboxProvider).items, hasLength(2));
      expect(c.read(inboxProvider).hasMore, isTrue, reason: 'the cursor is kept to try again');

      final first = inbox.loadMore();
      await inbox.loadMore(); // already loading: ignored
      await first;
      expect(repo.cursors, ['p2', 'p2']);
      expect(c.read(inboxProvider).items.map((i) => i.id), ['1', '2', '3']);
      expect(c.read(inboxProvider).hasMore, isFalse);
      await inbox.loadMore(); // nothing more
      expect(repo.cursors, hasLength(2));
    });

    test('a failed first load is an error with nothing listed', () async {
      final repo = _PagedRepo()..failNext = true;
      final c = discoverContainer(await memoryStore(), repo);
      addTearDown(c.dispose);
      c.listen(inboxProvider, (_, _) {});
      await settle();
      expect(c.read(inboxProvider).error, isNotNull);
      expect(c.read(inboxProvider).loadedOnce, isTrue);
    });

    test('a tapped notification opens its page (also the one that launched the app); unknown ones are ignored', () async {
      final repo = FakeRepo()..unread = 1;
      final push = FakePush()..initial = {'route': '/notifications'};
      final c = discoverContainer(await memoryStore(), repo, push: push);
      addTearDown(c.dispose);
      c.listen(unreadCountProvider, (_, _) {});
      final router = _RecordingRouter();
      final opened = router.pushed;
      final ctrl = c.read(pushControllerProvider.notifier)..router = router;
      await ctrl.start();
      await settle();
      expect(opened.last, '/notifications');
      expect(c.read(unreadCountProvider), 1);

      push.opens.add({'video_id': 'abcdefghijk'});
      await settle();
      expect(opened.last, '/watch/abcdefghijk');
      final n = opened.length;
      push.opens.add({'route': 'https://evil.example'});
      await settle();
      expect(opened, hasLength(n));
    });

    test('a token that cannot be read is logged, not thrown', () async {
      final repo = FakeRepo();
      final c = discoverContainer(await memoryStore(), repo, push: _NoTokenPush(permitted: true));
      addTearDown(c.dispose);
      await c.read(pushControllerProvider.notifier).start();
      expect(c.read(pushControllerProvider), PushPermission.granted);
      expect(repo.pushTokens, isEmpty);
    });
  });

  group('push token', () {
    test('registered at start when already allowed, and again on refresh / account change', () async {
      final repo = FakeRepo();
      final push = FakePush(permitted: true);
      final c = discoverContainer(await memoryStore(), repo, push: push);
      addTearDown(c.dispose);
      final ctrl = c.read(pushControllerProvider.notifier);
      await ctrl.start();
      expect(c.read(pushControllerProvider), PushPermission.granted);
      expect(repo.pushTokens, hasLength(1));
      push.tokenRefreshes.add('fresh-token-aaaaaaaaaaaaaaaa');
      await settle();
      expect(repo.pushTokens.last, 'fresh-token-aaaaaaaaaaaaaaaa');
      await ctrl.onAccountChanged();
      expect(repo.pushTokens, hasLength(3));
      expect(push.requests, 0, reason: 'never prompts on its own');
    });

    test('not allowed yet: nothing registered until the learner says yes', () async {
      final repo = FakeRepo();
      final push = FakePush();
      final c = discoverContainer(await memoryStore(), repo, push: push);
      addTearDown(c.dispose);
      final ctrl = c.read(pushControllerProvider.notifier);
      await ctrl.start();
      await ctrl.onAccountChanged();
      expect(repo.pushTokens, isEmpty);
      expect(await ctrl.requestAndRegister(), isTrue);
      expect(repo.pushTokens, hasLength(1));
    });

    test('declined at the system prompt', () async {
      final repo = FakeRepo();
      final c = discoverContainer(await memoryStore(), repo, push: FakePush(grant: false));
      addTearDown(c.dispose);
      expect(await c.read(pushControllerProvider.notifier).requestAndRegister(), isFalse);
      expect(c.read(pushControllerProvider), PushPermission.denied);
      expect(repo.pushTokens, isEmpty);
    });

    test('without push support nothing happens', () async {
      final repo = FakeRepo();
      final c = discoverContainer(await memoryStore(), repo, push: FakePush(supported: false));
      addTearDown(c.dispose);
      await c.read(pushControllerProvider.notifier).start();
      expect(c.read(pushControllerProvider), PushPermission.unsupported);
      expect(await c.read(pushControllerProvider.notifier).requestAndRegister(), isFalse);
    });
  });

  group('pre-permission on first follow', () {
    Future<(FakeRepo, FakePush, List<String>, ProviderContainer)> setup({FakePush? push, Map<String, Object> prefs = const {}}) async {
      final repo = FakeRepo();
      final p = push ?? FakePush();
      final c = discoverContainer(await memoryStore(prefs), repo, push: p);
      addTearDown(c.dispose);
      final opened = <String>[];
      c.read(followControllerProvider.notifier).open = opened.add;
      return (repo, p, opened, c);
    }

    test('the first follow opens our screen once, with the channel name', () async {
      final (repo, _, opened, c) = await setup();
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true, title: 'City Diaries');
      await settle();
      expect(opened, ['/notifications/permission?channel=City+Diaries']);
      expect(c.read(followControllerProvider).isFollowing('UCaaaaaaaaaaaaaaaaaaaaaa'), isTrue);

      await c.read(followControllerProvider.notifier).setFollow('UCbbbbbbbbbbbbbbbbbbbbbb', true, title: 'Food Lab');
      await settle();
      expect(opened, hasLength(1), reason: 'offered once');
      expect(repo.follows, hasLength(2));
    });

    test('follows made elsewhere (the player) open it too', () async {
      final (repo, _, opened, c) = await setup();
      c.read(followControllerProvider); // the app creates it at start
      await repo.setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(opened, ['/notifications/permission']);
      expect(c.read(followControllerProvider).isFollowing('UCaaaaaaaaaaaaaaaaaaaaaa'), isTrue);
    });

    test('follows from the player or a clip look the channel name up for the sample alert', () async {
      final repo = _NamedRepo();
      final c = discoverContainer(await memoryStore(), repo, push: FakePush());
      addTearDown(c.dispose);
      final opened = <String>[];
      c.read(followControllerProvider.notifier).open = opened.add;
      await repo.setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(opened, ['/notifications/permission?channel=Rail+Stories']);
    });

    test('a follow refreshes the bell badge', () async {
      final (repo, _, _, c) = await setup(prefs: {'notif_permission_asked': true});
      c.read(followControllerProvider);
      await settle();
      expect(c.read(unreadCountProvider), 0);
      repo.unread = 2; // the followed channel's new videos
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(c.read(unreadCountProvider), 2);
    });

    test('unfollowing never asks', () async {
      final (_, _, opened, c) = await setup();
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', false);
      await settle();
      expect(opened, isEmpty);
    });

    test('already allowed in system settings: registers without our screen', () async {
      final (repo, push, opened, c) = await setup(push: FakePush(permitted: true));
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(opened, isEmpty);
      expect(repo.pushTokens, hasLength(1));
      expect(push.requests, 1);
    });

    test('app builds without push (no Firebase yet): no screen to promise alerts', () async {
      final (_, _, opened, c) = await setup(push: FakePush(supported: false));
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(opened, isEmpty);
    });

    test('already asked before: nothing', () async {
      final (_, _, opened, c) = await setup(prefs: {'notif_permission_asked': true});
      await c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true);
      await settle();
      expect(opened, isEmpty);
    });

    test('a failed follow rolls back and asks nothing', () async {
      final repo = _FailingRepo();
      final c = discoverContainer(await memoryStore(), repo, push: FakePush());
      addTearDown(c.dispose);
      final opened = <String>[];
      c.read(followControllerProvider.notifier).open = opened.add;
      await expectLater(c.read(followControllerProvider.notifier).setFollow('UCaaaaaaaaaaaaaaaaaaaaaa', true), throwsException);
      await settle();
      expect(c.read(followControllerProvider).isFollowing('UCaaaaaaaaaaaaaaaaaaaaaa'), isFalse);
      expect(opened, isEmpty);
    });
  });

  group('settings', () {
    test('kept on the device and sent to the server; turning on asks for permission', () async {
      final repo = FakeRepo();
      final push = FakePush();
      final local = await memoryStore();
      final c = discoverContainer(local, repo, push: push);
      addTearDown(c.dispose);
      final n = c.read(notificationSettingsProvider.notifier);
      await n.setEnabled(false);
      expect(c.read(notificationSettingsProvider).enabled, isFalse);
      expect(local.notificationSettingsSync!['settings']['enabled'], false);
      expect(local.notificationSettingsSync!['owner'], 'guest-1');
      expect(local.notificationSettingsSync!['dirty'], false);
      expect(repo.settingsUpdates.last.$1, 'guest-1');
      expect(repo.settingsUpdates.last.$2.enabled, isFalse);
      expect(push.requests, 0);
      await n.setEnabled(true);
      expect(push.requests, 1);
      await n.update(c.read(notificationSettingsProvider).copyWith(activeStartMin: 9 * 60, activeEndMin: 21 * 60 + 30));
      expect(c.read(notificationSettingsProvider).hoursLabel, '9:00–21:30');
      expect(repo.serverSettings['guest-1']!.activeStartMin, 9 * 60);
    });

    test('first launch loads the account settings from the server', () async {
      final repo = FakeRepo()..serverSettings['guest-1'] = const NotificationSettings(enabled: false);
      final c = discoverContainer(await memoryStore(), repo);
      addTearDown(c.dispose);
      c.listen(notificationSettingsProvider, (_, _) {});
      await settle();
      expect(c.read(notificationSettingsProvider).enabled, isFalse);
      expect(repo.settingsUpdates, isEmpty);
    });

    test('a change made offline is sent on the next launch', () async {
      final repo = FakeRepo()..settingsOffline = true;
      final local = await memoryStore();
      final c = discoverContainer(local, repo);
      await c.read(notificationSettingsProvider.notifier).setEnabled(false);
      expect(local.notificationSettingsSync!['dirty'], true);
      c.dispose();

      repo.settingsOffline = false;
      final c2 = discoverContainer(local, repo);
      addTearDown(c2.dispose);
      c2.listen(notificationSettingsProvider, (_, _) {});
      await settle();
      expect(c2.read(notificationSettingsProvider).enabled, isFalse);
      expect(repo.settingsUpdates.single.$1, 'guest-1');
      expect(local.notificationSettingsSync!['dirty'], false);
    });

    test("another account never gets the previous account's settings", () async {
      final auth = FakeAuth(state: const AuthState(AuthKind.account, uid: 'alice'));
      final repo = FakeRepo()..serverSettings['bob'] = const NotificationSettings(activeStartMin: 7 * 60);
      final local = await memoryStore();
      final c = discoverContainer(local, repo, auth: auth);
      addTearDown(c.dispose);
      c.listen(notificationSettingsProvider, (_, _) {});
      await settle();
      await c.read(notificationSettingsProvider.notifier).update(const NotificationSettings(enabled: false, activeStartMin: 10 * 60));
      expect(repo.settingsUpdates.single.$1, 'alice');

      // Alice signs out (a new guest), then Bob signs in on the same phone.
      auth.switchTo(const AuthState(AuthKind.guest, uid: 'guest-2'));
      await settle();
      expect(c.read(notificationSettingsProvider).enabled, isTrue);
      expect(c.read(notificationSettingsProvider).activeStartMin, 8 * 60);
      auth.switchTo(const AuthState(AuthKind.account, uid: 'bob'));
      await settle();
      expect(c.read(notificationSettingsProvider).activeStartMin, 7 * 60);
      expect(repo.settingsUpdates, hasLength(1), reason: "nothing was sent in another account's name");
      expect(local.notificationSettingsSync!['owner'], 'bob');

      // Relaunch: still Bob's.
      final c2 = discoverContainer(local, repo, auth: auth);
      addTearDown(c2.dispose);
      expect(c2.read(notificationSettingsProvider).activeStartMin, 7 * 60);
    });

    test("a guest's unsent change goes with the guest into the account", () async {
      final auth = FakeAuth();
      final repo = FakeRepo()..settingsOffline = true;
      final c = discoverContainer(await memoryStore(), repo, auth: auth);
      addTearDown(c.dispose);
      c.listen(notificationSettingsProvider, (_, _) {}); // the settings screen is open
      await c.read(notificationSettingsProvider.notifier).setEnabled(false);
      expect(repo.settingsUpdates, isEmpty);

      repo.settingsOffline = false;
      auth.switchTo(const AuthState(AuthKind.account, uid: 'alice'));
      await settle();
      expect(c.read(notificationSettingsProvider).enabled, isFalse);
      expect(repo.settingsUpdates.single.$1, 'alice');
      expect(repo.serverSettings['alice']!.enabled, isFalse);
    });

    test("a guest's synced settings stay with the guest; the account's are loaded", () async {
      final auth = FakeAuth();
      final repo = FakeRepo()..serverSettings['alice'] = const NotificationSettings(activeEndMin: 23 * 60);
      final c = discoverContainer(await memoryStore(), repo, auth: auth);
      addTearDown(c.dispose);
      await c.read(notificationSettingsProvider.notifier).setEnabled(false);
      // No screen shows the settings now: main.dart's account-change hook refreshes them.
      auth.switchTo(const AuthState(AuthKind.account, uid: 'alice'));
      await c.read(pushControllerProvider.notifier).onAccountChanged();
      await settle();
      expect(c.read(notificationSettingsProvider).activeEndMin, 23 * 60);
      expect(c.read(notificationSettingsProvider).enabled, isTrue);
      expect(repo.settingsUpdates.map((u) => u.$1), ['guest-1']);
    });
  });
}

class _FailingRepo extends FakeRepo {
  @override
  Future<void> setFollow(String channelId, bool follow) async => throw Exception('offline');
}

class _NamedRepo extends FakeRepo {
  @override
  Future<ChannelSummary> channel(String id) async => ChannelSummary(id: id, title: 'Rail Stories', thumbnailUrl: '', videoCount: 3, levelMin: 4, levelMax: 6);
}

class _PagedRepo extends FakeRepo {
  bool failNext = false;
  final cursors = <String?>[];
  @override
  Future<InboxPage> notifications({String? cursor}) async {
    if (cursor != null) cursors.add(cursor);
    if (failNext) {
      failNext = false;
      throw Exception('offline');
    }
    return cursor == null ? InboxPage([inboxItem('1'), inboxItem('2')], 'p2', 0) : InboxPage([inboxItem('2'), inboxItem('3')], null, 0);
  }
}

class _NoTokenPush extends FakePush {
  _NoTokenPush({super.permitted});
  @override
  Future<String?> token() async => throw Exception('no APNs token yet');
}

class _RecordingRouter extends Fake implements GoRouter {
  final pushed = <String>[];
  @override
  Future<T?> push<T extends Object?>(String location, {Object? extra}) async {
    pushed.add(location);
    return null;
  }
}
