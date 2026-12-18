part of 'static_repository.dart';

/// Profile and Channel pages for the static preview (wave 2, QA #10): history and saved
/// videos live on the device; channel words are counted from the snapshot's subtitles
/// with the API's rules (channel_vocab.dart).
mixin _StaticProfile {
  LocalStore get _local;
  Future<dynamic> _json(String path);
  Future<List<_Video>> _videos();
  Future<_Video> _find(String id);
  VideoCard _withProgress(VideoCard c);
  Future<List<Clip>> _allClips();
  Future<Map<String, dynamic>> _dictionary(String lang);

  /// Lemma counts of each snapshot video (null: subtitles missing), loaded once.
  final Map<String, Map<String, int>?> _lemmas = {};

  Future<void> saveVideo(String videoId, bool saved) async {} // the device list is the store

  Future<VideoListPage> savedVideos({String? cursor}) async {
    if (cursor != null) return const VideoListPage([], null);
    final items = [for (final j in (_local.savedVideosSync?['items'] as List? ?? const [])) ListedVideo.fromJson((j as Map).cast<String, dynamic>())];
    return VideoListPage(items, null, total: items.length);
  }

  Future<VideoListPage> watchHistory({String? cursor}) async {
    if (cursor != null) return const VideoListPage([], null); // one page on the device
    final entries = _local.progress.entries.toList()..sort((a, b) => b.value[2].compareTo(a.value[2]));
    final out = <ListedVideo>[];
    for (final e in entries) {
      try {
        out.add(ListedVideo(_withProgress((await _find(e.key)).card), DateTime.fromMillisecondsSinceEpoch(e.value[2].toInt())));
      } on NotFoundException {
        continue; // no longer in the snapshot
      }
    }
    return VideoListPage(out, null);
  }

  Future<WatchTime> watchTime(int days, int tzOffsetMinutes) async => const {};

  Future<ClipPage> channelClips(String channelId, {String? cursor}) async {
    if (cursor != null) return const ClipPage([], null);
    final follows = _local.follows;
    final saved = {for (final c in _local.savedClips) c.id};
    final list = (await _allClips()).where((c) => c.video.channel.id == channelId).toList()
      ..sort((a, b) {
        final t = (b.video.publishedAt ?? DateTime(0)).compareTo(a.video.publishedAt ?? DateTime(0));
        if (t != 0) return t;
        final v = b.videoId.compareTo(a.videoId);
        return v != 0 ? v : a.startSec.compareTo(b.startSec);
      });
    return ClipPage([for (final c in list) c.copyWith(following: follows.contains(c.video.channel.id), saved: saved.contains(c.id))], null);
  }

  /// Same sample as the API: the channel's newest 40 videos.
  static const _vocabSample = 40;

  Future<List<ChannelWord>> channelWords(String channelId, {int limit = 6}) async {
    final all = await _videos();
    final lang = _local.nativeLang;
    final dict = await _dictionary(lang);
    final forms = ((dict['forms'] as Map?) ?? const {}).cast<String, String>();
    final entries = ((dict['entries'] as Map?) ?? const {}).cast<String, dynamic>();
    await Future.wait([
      for (final v in all.take(300))
        if (!_lemmas.containsKey(v.card.id))
          _json('subs/${v.card.id}.$lang.json')
              .then((j) {
                final text = [for (final c in ((j as Map)['cues'] as List? ?? const [])) (c as Map)['en'] ?? ''].join(' ');
                _lemmas[v.card.id] = lemmaCounts(text, forms);
              })
              .catchError((Object _) {
                _lemmas[v.card.id] = null;
              }),
    ]);
    final counted = [for (final v in all) ?_lemmas[v.card.id]];
    final df = <String, int>{};
    for (final m in counted) {
      for (final l in m.keys) {
        df[l] = (df[l] ?? 0) + 1;
      }
    }
    final mine = all.where((v) => v.card.channel.id == channelId && _lemmas[v.card.id] != null).toList()
      ..sort((a, b) => (b.card.publishedAt ?? DateTime(0)).compareTo(a.card.publishedAt ?? DateTime(0)));
    final sample = mine.take(_vocabSample).toList();
    final stats = <String, ({int videos, int hits})>{};
    for (final v in sample) {
      _lemmas[v.card.id]!.forEach((l, n) {
        final s = stats[l];
        stats[l] = (videos: (s?.videos ?? 0) + 1, hits: (s?.hits ?? 0) + n);
      });
    }
    final ranked = rankVocab(
      [for (final e in stats.entries) VocabStat(e.key, videos: e.value.videos, hits: e.value.hits, df: df[e.key] ?? 0)],
      sampled: sample.length,
      catalog: counted.length,
    );
    final cands = vocabForLevel(ranked, _local.level).take(3 * limit).toList();
    final glosses = {for (final w in cands) w.lemma: chipGloss(w.lemma, ((entries[w.lemma] as Map?)?['meaning'] as String?) ?? '')};
    return [
      for (final withMeaning in [true, false]) // with a useful meaning first, then the rest
        for (final w in cands)
          if (glosses[w.lemma]!.isNotEmpty == withMeaning) ChannelWord(w.lemma, glosses[w.lemma]!),
    ].take(limit).toList();
  }
}
