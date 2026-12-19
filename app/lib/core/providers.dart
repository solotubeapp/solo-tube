import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/auth_service.dart';
import '../data/local_store.dart';
import '../data/repository.dart';
import '../models/models.dart';

/// Overridden in main() once SharedPreferences is loaded.
final localStoreProvider = Provider<LocalStore>((ref) => throw UnimplementedError('localStoreProvider'));

/// Overridden in main() (Firebase or local guest auth).
final authServiceProvider = Provider<AuthService>((ref) => throw UnimplementedError('authServiceProvider'));

/// Overridden in main() (API or static snapshot).
final repositoryProvider = Provider<SoloRepository>((ref) => throw UnimplementedError('repositoryProvider'));

final authStateProvider = StreamProvider<AuthState>((ref) {
  final auth = ref.watch(authServiceProvider);
  return auth.changes;
});

/// The learner's profile as the app uses it. Local answers are the source of truth
/// until the server confirms them, so onboarding works offline.
class Profile {
  const Profile({required this.nativeLang, required this.level, required this.topics, required this.onboarded});
  final String nativeLang;
  final double level;
  final List<int> topics;
  final bool onboarded;

  Profile copyWith({String? nativeLang, double? level, List<int>? topics, bool? onboarded}) => Profile(
    nativeLang: nativeLang ?? this.nativeLang,
    level: level ?? this.level,
    topics: topics ?? this.topics,
    onboarded: onboarded ?? this.onboarded,
  );
}

class ProfileNotifier extends Notifier<Profile> {
  @override
  Profile build() {
    final l = ref.read(localStoreProvider);
    return Profile(nativeLang: l.nativeLang, level: l.level, topics: l.topics, onboarded: l.onboarded);
  }

  LocalStore get _l => ref.read(localStoreProvider);

  Future<void> setNativeLang(String v) async {
    await _l.setNativeLang(v);
    state = state.copyWith(nativeLang: v);
  }

  Future<void> setLevel(double v) async {
    await _l.setLevel(v);
    state = state.copyWith(level: v);
  }

  Future<void> setTopics(List<int> v) async {
    await _l.setTopics(v);
    state = state.copyWith(topics: v);
  }

  /// Finishes onboarding: creates the guest identity and syncs the answers.
  /// The sync is best-effort; [syncToServer] runs again on the next launch.
  Future<void> completeOnboarding() async {
    await _l.setOnboarded(true);
    state = state.copyWith(onboarded: true);
    unawaited(syncToServer());
  }

  Future<void> syncToServer() async {
    if (!state.onboarded) return;
    try {
      await ref.read(authServiceProvider).ensureGuest();
      final repo = ref.read(repositoryProvider);
      await repo.updateProfile(nativeLang: state.nativeLang, level: state.level, topics: state.topics, onboarded: true);
    } catch (_) {
      // Offline or server down: local answers stay and are sent next time.
    }
  }

  /// After sign-in to an existing account, adopt the server's profile.
  Future<void> adoptServer(UserProfile p) async {
    if (!p.onboarded) return syncToServer();
    await _l.setNativeLang(p.nativeLang);
    await _l.setLevel(p.level);
    if (p.topics.length >= 3) await _l.setTopics(p.topics);
    state = state.copyWith(nativeLang: p.nativeLang, level: p.level, topics: p.topics.length >= 3 ? p.topics : null);
  }

  Future<void> reset() async {
    await _l.clearAll();
    state = build();
  }
}

final profileProvider = NotifierProvider<ProfileNotifier, Profile>(ProfileNotifier.new);

/// Player preferences (saved on device; also mirrored to the account settings).
class PlayerPrefs {
  const PlayerPrefs({
    this.showEn = true,
    this.showNative = true,
    this.rate = 1.0,
    this.autoPause = false,
    this.subSize = 1.0,
  });
  final bool showEn, showNative, autoPause;
  final double rate, subSize;

  PlayerPrefs copyWith({bool? showEn, bool? showNative, double? rate, bool? autoPause, double? subSize}) => PlayerPrefs(
    showEn: showEn ?? this.showEn,
    showNative: showNative ?? this.showNative,
    rate: rate ?? this.rate,
    autoPause: autoPause ?? this.autoPause,
    subSize: subSize ?? this.subSize,
  );
}

class PlayerPrefsNotifier extends Notifier<PlayerPrefs> {
  @override
  PlayerPrefs build() {
    final s = ref.read(localStoreProvider).settings;
    return PlayerPrefs(
      showEn: s['sub_en'] as bool? ?? true,
      showNative: s['sub_native'] as bool? ?? true,
      rate: (s['rate'] as num?)?.toDouble() ?? 1.0,
      autoPause: s['auto_pause'] as bool? ?? false,
      subSize: (s['sub_size'] as num?)?.toDouble() ?? 1.0,
    );
  }

  Future<void> update(PlayerPrefs p) async {
    state = p;
    await ref.read(localStoreProvider).mergeSettings({
      'sub_en': p.showEn,
      'sub_native': p.showNative,
      'rate': p.rate,
      'auto_pause': p.autoPause,
      'sub_size': p.subSize,
    });
  }
}

final playerPrefsProvider = NotifierProvider<PlayerPrefsNotifier, PlayerPrefs>(PlayerPrefsNotifier.new);

/// Saved words (wave 1 keeps them on the device; wave 2 syncs and adds flashcards).
class SavedWordsNotifier extends Notifier<List<SavedWord>> {
  @override
  List<SavedWord> build() => ref.read(localStoreProvider).savedWords;

  bool contains(String lemma) => state.any((w) => w.entry.lemma.toLowerCase() == lemma.toLowerCase());

  Future<void> toggle(SavedWord w) async {
    final exists = contains(w.entry.lemma);
    state = exists
        ? state.where((x) => x.entry.lemma.toLowerCase() != w.entry.lemma.toLowerCase()).toList()
        : [w, ...state];
    await ref.read(localStoreProvider).setSavedWords(state);
  }

  Future<void> remove(String lemma) async {
    state = state.where((x) => x.entry.lemma != lemma).toList();
    await ref.read(localStoreProvider).setSavedWords(state);
  }
}

final savedWordsProvider = NotifierProvider<SavedWordsNotifier, List<SavedWord>>(SavedWordsNotifier.new);
