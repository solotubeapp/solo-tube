import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:solo_tube/core/events.dart';
import 'package:solo_tube/data/repository.dart';
import 'package:solo_tube/features/clips/clip_player.dart';
import 'package:solo_tube/features/player/ad_detector.dart';
import 'package:youtube_player_iframe/youtube_player_iframe.dart' show PlayerState;
import 'package:solo_tube/features/translate/pronouncer.dart';
import 'package:solo_tube/models/clip.dart';
import 'package:solo_tube/models/models.dart';
import 'package:solo_tube/models/learning.dart';
import 'package:solo_tube/models/premium.dart' show TranslateResult;

import '../support/fake_audio.dart';

VideoCard video(String id, {String channel = 'UCchannel000000000000001', String channelTitle = 'Rail Stories', double level = 7, DateTime? published}) =>
    VideoCard(
      id: id,
      title: 'Video $id',
      thumbnailUrl: '',
      durationSec: 860,
      publishedAt: published ?? DateTime.utc(2026, 12, 1),
      level: level,
      topicIds: const [5],
      channel: ChannelRef(id: channel, title: channelTitle, thumbnailUrl: ''),
    );

Clip makeClip(
  String id, {
  String videoId = 'vid00000001',
  double start = 10,
  double end = 52,
  int first = 2,
  int last = 5,
  String? channel,
  String channelTitle = 'Rail Stories',
  double level = 7,
  double quality = 0.8,
  bool following = false,
  bool saved = false,
  Map<int, double> topics = const {5: 1},
  DateTime? published,
}) => Clip(
  id: id,
  videoId: videoId,
  startSec: start,
  endSec: end,
  firstCue: first,
  lastCue: last,
  title: 'Clip $id',
  level: level,
  quality: quality,
  video: video(videoId, channel: channel ?? 'UCchannel000000000000001', channelTitle: channelTitle, level: level, published: published),
  following: following,
  saved: saved,
  topicWeights: topics,
);

/// Track for vid00000001: cue 1 before the clip, 2..5 inside it (10-52 s), 6 after.
const track = [
  Cue(index: 1, start: 0, end: 10, en: 'Before the clip.', tr: 'Trước clip.'),
  Cue(index: 2, start: 10, end: 20, en: 'In Japan, a delay of one minute is news.', tr: 'Ở Nhật, trễ một phút là thành tin tức.'),
  Cue(index: 3, start: 20, end: 31, en: 'Trains here leave on time, to the second.', tr: 'Tàu ở đây chạy đúng giờ, chính xác tới từng giây.'),
  Cue(index: 4, start: 31, end: 41, en: 'And if they don’t, the company says sorry.', tr: 'Và nếu không, công ty sẽ xin lỗi.'),
  Cue(index: 5, start: 41, end: 52, en: 'That is the whole story.', tr: 'Câu chuyện chỉ có vậy.'),
  Cue(index: 6, start: 52, end: 60, en: 'After the clip.', tr: 'Sau clip.'),
];

/// In-memory repository: clip pages per tab, a subtitle track, a tiny dictionary.
class FakeRepo with FollowChangeEvents implements SoloRepository {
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

  FakeRepo({Map<ClipTab, List<ClipPage>>? pages}) : pages = pages ?? {};

  final Map<ClipTab, List<ClipPage>> pages;
  final feedCalls = <(ClipTab, String?)>[];
  final saveCalls = <(String, bool)>[];
  final followCalls = <(String, bool)>[];
  Object? feedError, saveError, followError;
  Completer<void>? saveGate;

  @override
  Future<ClipPage> clipsFeed(ClipTab tab, {String? cursor}) async {
    feedCalls.add((tab, cursor));
    if (feedError != null) throw feedError!;
    final list = pages[tab] ?? const [];
    if (list.isEmpty) return const ClipPage([], null);
    final i = cursor == null ? 0 : int.parse(cursor);
    return list[i];
  }

  @override
  Future<void> saveClip(String clipId, bool saved) async {
    if (saveGate != null) await saveGate!.future;
    if (saveError != null) throw saveError!;
    saveCalls.add((clipId, saved));
    saveCallers.add(caller?.call());
  }

  /// Who sent each save (the signed-in uid), when the test sets [caller].
  final saveCallers = <String?>[];
  String? Function()? caller;

  @override
  Future<ClipPage> savedClips({String? cursor}) async => const ClipPage([], null);

  /// Clips opened by id (a link or a reloaded /clips?c=).
  final clipsById = <String, Clip>{};

  @override
  Future<Clip> clip(String id) async => clipsById[id] ?? (throw const NotFoundException());

  @override
  Future<List<Cue>> subtitles(String id, String lang) async => track;

  @override
  Future<void> setFollow(String channelId, bool follow) async {
    if (followError != null) throw followError!;
    followCalls.add((channelId, follow));
    notifyFollowChanged(channelId, follow);
  }

  @override
  Future<TranslateResult> translate(String word, String lang) async => TranslateResult(await lookup(word, lang));

  @override
  Future<DictEntry> lookup(String word, String lang, {bool audioOnly = false}) async =>
      DictEntry(lemma: word.toLowerCase(), ipaUs: '/test/', ipaUk: '/test/', pos: 'noun', meaning: 'nghĩa', definition: '', tip: '');

  @override
  Future<void> sendEvents(String batchId, List<Map<String, Object?>> events) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

/// A player that does what it is told instantly; tests drive the position.
class FakePlayback extends ClipPlayback {
  FakePlayback(super.clip, {required super.onEvent, this.autoStart = true});

  /// Whether play() starts playback (false = the browser blocks autoplay).
  bool autoStart;
  final calls = <String>[];
  bool disposedFlag = false;

  @override
  Future<void> playerPlay() async {
    calls.add('play');
    if (autoStart) onPlaying(true);
  }

  @override
  Future<void> playerPause() async {
    calls.add('pause');
    onPlaying(false);
  }

  @override
  Future<void> playerSeek(double seconds) async {
    calls.add('seek:$seconds');
    position.value = seconds;
  }

  @override
  Future<void> playerRate(double r) async => calls.add('rate:$r');

  void tick(double t) => onTick(t);

  /// The player reports playing ([p]) or not.
  void reportPlaying(bool p) => onPlaying(p);
  void fail() => onError();

  /// The player reports an ad ([on]) or the clip's video again, read at [at].
  void adReading(bool on, Duration at) => onAdSample(
    AdSample(at: at, state: PlayerState.playing, time: on ? 1 : clip.startSec, duration: on ? 30 : clip.video.durationSec.toDouble(), videoId: on ? 'adVideo0001' : clip.videoId),
  );

  /// An ad starts (two readings, enough for the detector).
  void startAd() {
    adReading(true, const Duration(seconds: 100));
    adReading(true, const Duration(seconds: 101));
  }

  /// The ad is over.
  void endAd() => adReading(false, const Duration(seconds: 130));

  @override
  void playerSetAd(bool ad) => calls.add('ad $ad');

  @override
  Widget buildVideo(BuildContext context) => ColoredBox(color: Colors.black, key: ValueKey('video-${clip.id}'));

  @override
  void dispose() {
    disposedFlag = true;
    super.dispose();
  }
}

/// Records the players the feed creates.
class PlaybackRecorder {
  final all = <FakePlayback>[];
  bool autoStart = true;
  FakePlayback of(String clipId) => all.lastWhere((p) => p.clip.id == clipId && !p.disposedFlag, orElse: () => throw StateError('no live player for $clipId'));

  ClipPlaybackFactory get factory => (clip, {required onEvent, required rate}) {
    final p = FakePlayback(clip, onEvent: onEvent, autoStart: autoStart)..rate = rate;
    all.add(p);
    return p;
  };
}

class RecordingEvents extends EventLogger {
  RecordingEvents(super.ref);
  final logged = <(String, Map<String, Object?>?)>[];

  @override
  void log(
    String type, {
    String? videoId,
    String? channelId,
    String? surface,
    int? rank,
    String? requestId,
    double? positionSec,
    Map<String, Object?>? props,
  }) => logged.add((type, props));
}

class SilentPronouncer extends Pronouncer {
  SilentPronouncer() : super(clips: FakeClips(), speech: FakeSpeech());
  @override
  Future<void> speak(String word, Voice v) async {}
  @override
  Future<void> stop() async {}
}

final silentPronouncer = pronouncerProvider.overrideWithValue(SilentPronouncer());
