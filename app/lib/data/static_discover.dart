part of 'static_repository.dart';

/// Search, channels and notifications for the static preview (no backend): everything
/// is derived on the device from the published catalog and subtitles.
mixin _StaticDiscover {
  LocalStore get _local;
  Future<dynamic> _json(String path);
  Future<List<_Video>> _videos();
  VideoCard _withProgress(VideoCard c);
  DateTime Function() get _now;

  /// How recent a video must be to come as a new (unread) alert in the preview.
  static const _newFor = Duration(days: 30);

  /// English words of each video's subtitles, loaded once in the background.
  final Map<String, WordSet> _transcripts = {};
  Future<void>? _transcriptsLoading;

  static const _maxTranscripts = 300;

  Future<void> _loadTranscripts() => _transcriptsLoading ??= () async {
    final all = await _videos();
    final ids = [for (final v in all.take(_maxTranscripts)) v.card.id];
    for (var i = 0; i < ids.length; i += 4) {
      await Future.wait([
        for (final id in ids.skip(i).take(4))
          _json('subs/$id.${_local.nativeLang}.json')
              .then((j) {
                final text = [for (final c in ((j as Map)['cues'] as List? ?? const [])) (c as Map)['en'] ?? ''].join(' ');
                _transcripts[id] = WordSet(text);
              })
              .catchError((Object _) {}),
      ]);
    }
  }();

  Map<String, ChannelSummary> _channelsOf(List<_Video> all) {
    final byId = <String, List<_Video>>{};
    for (final v in all) {
      (byId[v.card.channel.id] ??= []).add(v);
    }
    final follows = _local.follows, muted = _local.mutedChannels;
    return {
      for (final e in byId.entries)
        e.key: () {
          final vs = e.value;
          final topics = <int, double>{};
          for (final v in vs) {
            v.topics.forEach((t, w) => topics[t] = (topics[t] ?? 0) + w);
          }
          final topic = topics.entries.isEmpty ? null : (topics.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
          final levels = [for (final v in vs) v.card.level];
          final dates = [for (final v in vs) ?v.card.publishedAt]..sort();
          final c = vs.first.card.channel;
          final about = vs.firstWhere((v) => v.channelDescription.isNotEmpty, orElse: () => vs.first);
          return ChannelSummary(
            id: c.id,
            title: c.title,
            thumbnailUrl: c.thumbnailUrl,
            description: about.channelDescription,
            subscriberCount: about.channelSubscribers,
            videoCount: vs.length,
            levelMin: levels.reduce(math.min),
            levelMax: levels.reduce(math.max),
            topicId: topic,
            latestVideoAt: dates.isEmpty ? null : dates.last,
            following: follows.contains(c.id),
            muted: muted.contains(c.id),
          );
        }(),
    };
  }

  Future<SearchResult> search(String query, {SearchFilter filter = SearchFilter.all, int? topic, String? cursor}) async {
    if (cursor != null) return const SearchResult(); // one page on the device
    final words = searchWords(query, max: 8);
    if (words.isEmpty && topic == null) return const SearchResult();
    final all = await _videos();
    // Subtitles widen recall; don't hold the first search up for long while they load.
    await _loadTranscripts().timeout(const Duration(seconds: 3), onTimeout: () {});
    final level = _local.level;

    double textScore(_Video v, {required bool all}) {
      if (words.isEmpty) return 0.5;
      final fields = [
        (WordSet(v.card.title), 1.0),
        (WordSet(v.card.channel.title), 0.6),
        (WordSet(v.description), 0.3),
        (_transcripts[v.card.id] ?? WordSet(''), 0.15),
      ];
      var sum = 0.0, matched = 0;
      for (final w in words) {
        var best = 0.0;
        for (final (set, weight) in fields) {
          if (weight > best && set.hasPrefix(w)) best = weight;
        }
        if (best > 0) matched++;
        sum += best;
      }
      if (all ? matched < words.length : matched == 0) return -1;
      return sum / words.length;
    }

    // Found only through the subtitles: nothing in the title, channel or description.
    bool spokenOnly(_Video v) {
      if (words.isEmpty) return false;
      final text = [WordSet(v.card.title), WordSet(v.card.channel.title), WordSet(v.description)];
      return !words.any((w) => text.any((set) => set.hasPrefix(w)));
    }

    // Rank videos (every word first, then any word).
    var matchAny = false;
    List<(_Video, double)> scoreAll({required bool every}) => [
      for (final v in all)
        if ((topic == null || v.topics.containsKey(topic)) && (filter != SearchFilter.myLevel || (v.card.level - level).abs() <= 1.5))
          if (textScore(v, all: every) case final t when t >= 0)
            (v, 0.65 * t + 0.2 * (1 - (v.card.level - (level + 0.3)).abs() / 3).clamp(0.0, 1.0) + 0.15 * v.popularity),
    ];
    var hits = filter == SearchFilter.channels ? <(_Video, double)>[] : scoreAll(every: true);
    if (hits.isEmpty && words.length > 1 && filter != SearchFilter.channels) {
      hits = scoreAll(every: false);
      matchAny = hits.isNotEmpty;
    }
    hits.sort((a, b) => b.$2.compareTo(a.$2));

    var channels = <ChannelSummary>[];
    if (words.isNotEmpty && (filter == SearchFilter.all || filter == SearchFilter.channels)) {
      channels = _channelsOf(all).values.where((c) {
        final set = WordSet(c.title);
        return words.every(set.hasPrefix);
      }).toList()..sort((a, b) => b.videoCount.compareTo(a.videoCount));
      if (filter == SearchFilter.all) channels = channels.take(3).toList();
    }
    return SearchResult(
      videos: [for (final h in hits) _withProgress(h.$1.card)],
      channels: channels,
      matchedAnyWord: matchAny,
      spokenMatches: {
        for (final h in hits)
          if (spokenOnly(h.$1)) h.$1.card.id,
      },
    );
  }

  Future<List<SearchSuggestion>> suggest(String query) async {
    final words = searchWords(query, max: 8);
    if (words.isEmpty) return const [];
    final all = await _videos();
    bool matches(String title) {
      final set = WordSet(title);
      return words.every(set.hasPrefix);
    }

    final channels = _channelsOf(all).values.where((c) => matches(c.title)).take(3);
    final videos = (all.where((v) => matches(v.card.title)).toList()..sort((a, b) => b.popularity.compareTo(a.popularity))).take(7);
    return [
      for (final c in channels) SearchSuggestion(kind: 'channel', id: c.id, text: c.title),
      for (final v in videos) SearchSuggestion(kind: 'video', id: v.card.id, text: v.card.title),
    ];
  }

  Future<ChannelSummary> channel(String id) async {
    final c = _channelsOf(await _videos())[id];
    if (c == null) throw const NotFoundException();
    return c;
  }

  Future<FeedPage> channelVideos(String id, {ChannelSort sort = ChannelSort.latest, String? cursor}) async {
    if (cursor != null) return const FeedPage([], null);
    final list = (await _videos()).where((v) => v.card.channel.id == id).toList();
    switch (sort) {
      case ChannelSort.latest:
        list.sort((a, b) => (b.card.publishedAt ?? DateTime(0)).compareTo(a.card.publishedAt ?? DateTime(0)));
      case ChannelSort.easiest:
        list.sort((a, b) => a.card.level.compareTo(b.card.level));
    }
    return FeedPage([for (final v in list) _withProgress(v.card)], null);
  }

  Future<List<ChannelSummary>> followedChannels() async {
    final follows = _local.follows;
    final list = _channelsOf(await _videos()).values.where((c) => follows.contains(c.id)).toList()
      ..sort((a, b) => (b.latestVideoAt ?? DateTime(0)).compareTo(a.latestVideoAt ?? DateTime(0)));
    return list;
  }

  Future<void> setChannelMuted(String channelId, bool muted) {
    final m = _local.mutedChannels;
    muted ? m.add(channelId) : m.remove(channelId);
    return _local.setMutedChannels(m);
  }

  /// The preview has no push: the inbox is the latest videos of followed channels.
  Future<List<InboxItem>> _derivedInbox() async {
    final follows = _local.follows;
    if (follows.isEmpty) return const [];
    final read = _local.readNotifications;
    final perChannel = <String, int>{};
    // The snapshot has no "posted after you followed": recent videos stand in for
    // new ones. Older videos are not news: a channel without recent videos shows
    // only its latest, already read.
    final cutoff = _now().subtract(_newFor);
    final list = (await _videos()).where((v) => follows.contains(v.card.channel.id)).toList()
      ..sort((a, b) => (b.card.publishedAt ?? DateTime(0)).compareTo(a.card.publishedAt ?? DateTime(0)));
    final out = <InboxItem>[];
    for (final v in list) {
      final n = perChannel[v.card.channel.id] = (perChannel[v.card.channel.id] ?? 0) + 1;
      final recent = v.card.publishedAt?.isAfter(cutoff) ?? false;
      if (n > 3 || (!recent && n > 1)) continue;
      final id = 'n_${v.card.id}';
      out.add(
        InboxItem(
          id: id,
          kind: 'new_video',
          createdAt: v.card.publishedAt ?? _now(),
          read: !recent || read.contains(id),
          channel: v.card.channel,
          video: _withProgress(v.card),
        ),
      );
      if (out.length == 30) break;
    }
    return out;
  }

  Future<InboxPage> notifications({String? cursor}) async {
    if (cursor != null) return const InboxPage([], null, 0);
    final items = await _derivedInbox();
    return InboxPage(items, null, items.where((i) => !i.read).length);
  }

  Future<int> unreadNotifications() async => (await _derivedInbox()).where((i) => !i.read).length;

  Future<void> markNotificationsRead({List<String> ids = const [], bool all = false}) async {
    final read = _local.readNotifications;
    if (all) {
      read.addAll([for (final i in await _derivedInbox()) i.id]);
    } else {
      read.addAll(ids);
    }
    await _local.setReadNotifications(read);
  }

  Future<NotificationSettings> notificationSettings() async {
    final j = _local.notificationSettings;
    return j == null ? const NotificationSettings() : NotificationSettings.fromJson(j.cast<String, dynamic>());
  }

  Future<NotificationSettings> updateNotificationSettings(NotificationSettings settings) async {
    await _local.setNotificationSettings(settings.toJson());
    return settings;
  }

  Future<void> registerPushToken(String token, {required String deviceId, required String platform, required int utcOffsetMin}) async {}

  Future<void> deletePushToken(String deviceId) async {}
}
