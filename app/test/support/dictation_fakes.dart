import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solo_tube/auth/auth_service.dart';
import 'package:solo_tube/core/providers.dart';
import 'package:solo_tube/data/local_store.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/dictation/dictation_audio.dart';
import 'package:solo_tube/features/dictation/dictation_items.dart';
import 'package:solo_tube/models/explain_dictation.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/theme/app_theme.dart';
import 'package:solo_tube/models/learning.dart';

class FakeAuth implements AuthService {
  FakeAuth({this.kind = AuthKind.account});
  AuthKind kind;

  @override
  Stream<AuthState> get changes => const Stream.empty();
  @override
  AuthState get current => AuthState(kind, uid: 'u1');
  @override
  Future<void> ensureGuest() async {}
  @override
  Future<String?> idToken({bool forceRefresh = false}) async => 'dev:u1';
  @override
  bool get supportsApple => false;
  @override
  bool get supportsGoogle => true;
  @override
  bool get supportsEmail => true;
  @override
  Future<void> signInWithGoogle() async {}
  @override
  Future<void> signInWithApple() async {}
  @override
  bool get usesApple => false;
  @override
  Future<String?> appleAuthorizationCode() async => null;
  @override
  Future<void> startEmail(String email) async {}
  @override
  Future<void> verifyEmail(String email, String code) async {}
  @override
  Future<void> signOut() async {}
}

VideoCard card(String id, String title) => VideoCard(
  id: id,
  title: title,
  thumbnailUrl: '',
  durationSec: 600,
  publishedAt: DateTime(2026),
  level: 5,
  topicIds: const [2],
  channel: const ChannelRef(id: 'UCx', title: 'Chan', thumbnailUrl: ''),
);

const explainAnswer = ExplainAnswer(
  meaning: 'Người nói than rằng chi phí đi lại mỗi ngày còn cao hơn tiền ăn trưa.',
  points: [
    ExplainPoint(
      term: 'commute',
      kind: 'word',
      explain: 'ở đây là **danh từ**: quãng đường đi làm hằng ngày.',
      example: ExplainExample(en: 'I commute by train.', tr: 'Tôi đi làm bằng tàu.'),
    ),
  ],
  tip: '“daily” đứng trước danh từ.',
  suggestions: ['Give me 2 more examples', 'How do I pronounce it?'],
);

/// In-memory repository: subtitles per video, recently watched, dictation and
/// explain calls recorded.
class FakeRepo implements SoloRepository {
  // Saved words / streak (wave 2): kept on the device in these tests.
  @override
  bool get syncsLearnerState => false;
  @override
  Future<WordsDelta> wordsSince(String cursor) async => WordsDelta(items: const [], cursor: cursor, hasMore: false, limit: null);
  @override
  Future<void> putWord(SavedWord w, String lang, {bool legacy = false}) async {}
  @override
  Future<void> deleteWord(String lemma) async {}
  @override
  Future<void> postReviews(List<Map<String, Object?>> reviews) async {}
  @override
  Future<StreakSnapshot> postActivity(int tzOffsetMinutes, Map<String, ActivityTotals> days) async => const StreakSnapshot(current: 0, best: 0, days: []);
  @override
  Future<void> updateSettings(Map<String, Object?> patch) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('FakeRepo: ${invocation.memberName}');

  FakeRepo({Map<String, List<Cue>>? subs, List<VideoCard>? sources}) : subs = subs ?? {}, sources = sources ?? [];

  final Map<String, List<Cue>> subs;
  final List<VideoCard> sources;
  final Map<String, DictEntry> dict = {};
  final dictationCalls = <String>[];
  final _doneDays = <String>[];

  /// Sentences done today on other devices (any day).
  int serverUsed = 0;
  bool offline = false;

  // AI explain behaviour.
  ExplainFailure? explainFails;
  Object? explainError; // any other failure (no connection)
  ExplainFailure? followupFails;
  int freeUsed = 0;
  bool chargesExplain = true; // false: a sentence explained before (free to re-open)
  bool premium = false;
  bool followupsSupported = true;
  final explainCalls = <String>[];
  final followupCalls = <String>[];
  Completer<void>? explainGate;
  String lastFocus = '';

  ExplainQuota get _quota => ExplainQuota(premium: premium, freeLimit: 5, freeUsed: freeUsed);
  List<ExplainFollowup> followups = [];

  ExplainResult _result() => ExplainResult(
    id: 'e1',
    videoId: 'vid00000001',
    cue: 3,
    sentence: 'My daily commute costs more than my lunch.',
    translation: 'Tiền đi lại mỗi ngày còn đắt hơn bữa trưa của tôi.',
    answer: explainAnswer,
    followups: List.of(followups),
    followupsLeft: followupsSupported ? 2 - followups.length : 0,
    quota: _quota,
    followupsSupported: followupsSupported,
    focus: lastFocus,
  );

  @override
  Future<ExplainQuota> explainQuota() async => _quota;

  @override
  Future<ExplainResult> explain({
    required String videoId,
    int? cue,
    double? at,
    String focus = '',
    required String lang,
    required String idempotencyKey,
  }) async {
    explainCalls.add('$videoId|$cue|$at|$focus|$idempotencyKey');
    lastFocus = focus;
    await explainGate?.future;
    if (explainFails != null) throw ExplainException(explainFails!);
    if (explainError != null) throw explainError!;
    if (chargesExplain) freeUsed++;
    return _result();
  }

  @override
  Future<ExplainResult> explainFollowup(String id, String question, String idempotencyKey, {String focus = ''}) async {
    followupCalls.add('$id|$question|$idempotencyKey${focus.isEmpty ? '' : '|$focus'}');
    if (followupFails != null) throw ExplainException(followupFails!);
    followups.add(
      ExplainFollowup(
        question: question,
        answer: 'Trả lời cho "$question".',
        examples: const [ExplainExample(en: 'Ex one.', tr: 'Ví dụ.')],
        suggestions: const [],
      ),
    );
    return _result();
  }

  @override
  Future<List<VideoCard>> dictationSources() async {
    if (offline) throw Exception('offline');
    return sources;
  }

  @override
  Future<DictationDay> dictationToday(String day) async {
    if (offline) throw Exception('offline');
    return DictationDay(day: day, used: serverUsed + _doneDays.where((d) => d == day).length, limit: 5, premium: false);
  }

  @override
  Future<DictationDay> dictationDone(String day, String key, int correct, int total) async {
    if (offline) throw Exception('offline');
    dictationCalls.add(key);
    _doneDays.add(day);
    return dictationToday(day);
  }

  @override
  Future<List<Cue>> subtitles(String id, String lang) async {
    final s = subs[id];
    if (s == null) throw const NotFoundException();
    return s;
  }

  @override
  Future<VideoDetail> video(String id) async => VideoDetail(card: card(id, 'Video $id'), description: '', following: false);

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async {
    final e = dict[word.toLowerCase()];
    if (e == null) throw const NotFoundException();
    return e;
  }

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  // Unused by these tests.
  @override
  Future<UserProfile> me() => throw UnimplementedError();
  @override
  Future<UserProfile> updateProfile({String? nativeLang, double? level, List<int>? topics, bool onboarded = false}) => throw UnimplementedError();
  @override
  Future<FeedPage> feed(FeedTab tab, {String? cursor}) => throw UnimplementedError();
  @override
  Future<VideoCard?> continueWatching() async => null;
  @override
  Future<List<VideoCard>> related(String id) async => const [];
  @override
  Future<void> saveProgress(String id, double positionSec, int durationSec, {double watchedDelta = 0}) async {}
  @override
  Future<void> setFollow(String channelId, bool follow) async {}
  @override
  Future<void> mergeGuest(String guestToken) async {}
  @override
  Future<void> deleteAccount({String? appleAuthorizationCode}) async {}
}

/// Records what the dictation screen asks the player to do.
class FakeAudio extends ChangeNotifier implements SegmentAudio {
  final log = <String>[];
  bool _playing = false, _slow = false;

  @override
  bool get playing => _playing;
  @override
  bool get failed => false;
  @override
  bool get slow => _slow;

  @override
  Future<void> prepare(DictationItem item) async => log.add('prepare ${item.key}');
  @override
  Future<void> play() async {
    log.add('play');
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> setSlow(bool slow) async {
    log.add('slow $slow');
    _slow = slow;
    notifyListeners();
  }

  @override
  Widget view() => const SizedBox.expand(key: ValueKey('dictation-video'));
}

bool _fontsLoaded = false;

/// Loads the app's Inter font so text measures as on a phone (the default test font
/// draws every glyph as a wide box).
Future<void> loadAppFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  final loader = FontLoader('Inter');
  for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) {
    loader.addFont(rootBundle.load('assets/fonts/Inter-$w.ttf'));
  }
  await loader.load();
}

Future<LocalStore> freshStore([Map<String, Object> values = const {}]) async {
  SharedPreferences.setMockInitialValues(values);
  return LocalStore.open();
}

/// Wraps [child] in a ProviderScope + MaterialApp with the app theme.
/// [routed]: [child] is the /dictation route of a router whose /words and /signin
/// routes show "route:words", "route:signin" and "route:premium FEATURE", so leaving the screen can be checked.
Widget harness({
  required LocalStore local,
  required SoloRepository repo,
  required Widget child,
  AuthService? auth,
  List<Override> overrides = const [],
  bool routed = false,
  List<NavigatorObserver> observers = const [],
  void Function(GoRouter router)? onRouter,
}) {
  final router = routed
      ? GoRouter(
          initialLocation: '/dictation',
          observers: observers,
          routes: [
            GoRoute(path: '/dictation', builder: (_, _) => child),
            GoRoute(
              path: '/words',
              builder: (_, _) => const Scaffold(body: Text('route:words')),
            ),
            GoRoute(
              path: '/home',
              builder: (_, _) => const Scaffold(body: Text('route:home')),
            ),
            GoRoute(
              path: '/signin',
              builder: (_, _) => const Scaffold(body: Text('route:signin')),
            ),
            GoRoute(
              path: '/premium',
              builder: (_, s) => Scaffold(body: Text('route:premium ${s.uri.queryParameters['feature']}')),
            ),
          ],
        )
      : null;
  if (router != null) onRouter?.call(router);
  return ProviderScope(
    overrides: [
      localStoreProvider.overrideWithValue(local),
      repositoryProvider.overrideWithValue(repo),
      authServiceProvider.overrideWithValue(auth ?? FakeAuth()),
      ...overrides,
    ],
    child: routed
        ? MaterialApp.router(
            theme: buildTheme(Brightness.dark),
            routerConfig: router!,
          )
        : MaterialApp(theme: buildTheme(Brightness.dark), home: child),
  );
}
