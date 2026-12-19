import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/features/profile/saved_videos.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/profile_models.dart';

import '../support/fakes.dart';
import 'profile_screen_test.dart' show ProfileRepo;

VideoCard _card(String id) => VideoCard(
  id: id,
  title: 'Video $id',
  thumbnailUrl: '',
  durationSec: 300,
  publishedAt: DateTime.utc(2026, 12, 1),
  level: 5,
  topicIds: const [4],
  channel: const ChannelRef(id: 'UCcitycitycitycitycityci', title: 'City Diaries', thumbnailUrl: ''),
);

/// A server whose calls can be held.
class _GatedRepo extends ProfileRepo {
  _GatedRepo() : super(syncs: true);
  Completer<void>? saveGate, listGate;
  int lists = 0;

  @override
  Future<void> saveVideo(String videoId, bool saved) async {
    await saveGate?.future;
    return super.saveVideo(videoId, saved);
  }

  @override
  Future<VideoListPage> savedVideos({String? cursor}) async {
    lists++;
    await listGate?.future;
    return super.savedVideos(cursor: cursor);
  }
}

Future<(ProviderContainer, FakeAuth, LocalStore)> _env(ProfileRepo repo, {AuthState auth = const AuthState(AuthKind.guest, uid: 'guest-1')}) async {
  SharedPreferences.setMockInitialValues({});
  final local = LocalStore(await SharedPreferences.getInstance());
  final a = FakeAuth(state: auth);
  final c = ProviderContainer(overrides: [localStoreProvider.overrideWithValue(local), authServiceProvider.overrideWithValue(a), repositoryProvider.overrideWithValue(repo)]);
  addTearDown(c.dispose);
  c.listen(savedVideosProvider, (_, _) {}); // watched, as by the screens (a read alone pauses it)
  await settle();
  return (c, a, local);
}

void main() {
  test('a guest who links a sign-in method keeps the list (same account), now as an account', () async {
    final repo = ProfileRepo(syncs: true);
    final (c, auth, local) = await _env(repo);
    await c.read(savedVideosProvider.notifier).setSaved(_card('aaaaaaaaaaa'), true);
    await settle();
    expect(local.savedVideosSync!['owner_guest'], isTrue);
    auth.switchTo(const AuthState(AuthKind.account, uid: 'guest-1', email: 'a@b.c'));
    await settle();
    expect(local.savedVideosSync!['owner_guest'], isFalse);
    expect([for (final v in c.read(savedVideosProvider)) v.video.id], ['aaaaaaaaaaa']);
  });

  test('unsent saves are kept for the last five accounts only', () async {
    final repo = ProfileRepo(syncs: true)..offline = true;
    final (c, auth, local) = await _env(repo, auth: const AuthState(AuthKind.account, uid: 'acct-0', email: 'a@b.c'));
    final saved = c.read(savedVideosProvider.notifier);
    for (var i = 0; i < 7; i++) {
      auth.switchTo(AuthState(AuthKind.account, uid: 'acct-$i', email: 'a@b.c'));
      await settle();
      await saved.setSaved(_card('video00000$i'), true);
      await settle();
    }
    auth.switchTo(const AuthState(AuthKind.account, uid: 'acct-new', email: 'a@b.c'));
    await settle();
    expect((local.savedVideosSync!['parked'] as Map).keys, ['acct-2', 'acct-3', 'acct-4', 'acct-5', 'acct-6']);
  });

  test('a save made while a sync runs is sent by a second run right after', () async {
    final repo = _GatedRepo()..saveGate = Completer<void>();
    final (c, _, _) = await _env(repo);
    final saved = c.read(savedVideosProvider.notifier);
    await saved.setSaved(_card('aaaaaaaaaaa'), true); // its sync waits on the server
    await settle();
    await saved.setSaved(_card('bbbbbbbbbbb'), true); // a sync now only asks for another run
    repo.saveGate!.complete();
    await settle();
    await settle();
    expect(repo.saves, ['aaaaaaaaaaa true', 'bbbbbbbbbbb true']);
  });

  test('a video saved while the list loads stays on top until the server has it', () async {
    final repo = _GatedRepo();
    final (c, _, _) = await _env(repo);
    final saved = c.read(savedVideosProvider.notifier);
    repo
      ..serverSaved = [ListedVideo(_card('sssssssssss'), DateTime.utc(2026, 12, 10))]
      ..listGate = Completer<void>()
      ..saveGate = Completer<void>();
    final sync = saved.sync(); // the list is asked for and held
    await settle();
    expect(repo.lists, greaterThan(1));
    // Meanwhile the pull is answered without the new save (still on its way).
    await saved.setSaved(_card('nnnnnnnnnnn'), true);
    repo.listGate!.complete();
    await sync;
    expect([for (final v in c.read(savedVideosProvider)) v.video.id], ['nnnnnnnnnnn', 'sssssssssss']);
    repo.saveGate!.complete();
    await settle();
    await settle();
    expect([for (final v in c.read(savedVideosProvider)) v.video.id], ['nnnnnnnnnnn', 'sssssssssss']);
  });
}
