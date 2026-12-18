/// Profile > Channel vote and unavailable-video reports (wave 3).
library;

/// A suggested YouTube channel.
class ChannelSuggestion {
  const ChannelSuggestion({
    required this.id,
    required this.title,
    this.channelId,
    this.handle = '',
    this.thumbnailUrl = '',
    this.topicId,
    this.levelLabel = '',
    this.status = 'open',
    this.statusReason = '',
    this.votes = 0,
    this.voted = false,
    this.wonWeek,
    this.input = '',
  });

  final int id;
  final String title, handle, thumbnailUrl, levelLabel, status, statusReason, input;
  final String? channelId;
  final int? topicId;
  final int votes;
  final bool voted;
  final DateTime? wonWeek;

  bool get isOpen => status == 'open';
  bool get isPending => status == 'pending_review';
  bool get isRejected => status == 'rejected';

  /// What to call it: its title once known, else what the learner pasted.
  String get label => title.isNotEmpty
      ? title
      : handle.isNotEmpty
      ? handle
      : input;

  ChannelSuggestion withVote({required int votes, required bool voted}) => ChannelSuggestion(
    id: id,
    title: title,
    channelId: channelId,
    handle: handle,
    thumbnailUrl: thumbnailUrl,
    topicId: topicId,
    levelLabel: levelLabel,
    status: status,
    statusReason: statusReason,
    votes: votes,
    voted: voted,
    wonWeek: wonWeek,
    input: input,
  );

  factory ChannelSuggestion.fromJson(Map<String, dynamic> j) => ChannelSuggestion(
    id: (j['id'] as num).toInt(),
    title: j['title'] as String? ?? '',
    channelId: j['channel_id'] as String?,
    handle: j['handle'] as String? ?? '',
    thumbnailUrl: j['thumbnail_url'] as String? ?? '',
    topicId: (j['topic_id'] as num?)?.toInt(),
    levelLabel: j['level_label'] as String? ?? '',
    status: j['status'] as String? ?? 'open',
    statusReason: j['status_reason'] as String? ?? '',
    votes: (j['votes'] as num?)?.toInt() ?? 0,
    voted: j['voted'] == true,
    wonWeek: DateTime.tryParse(j['won_week'] as String? ?? ''),
    input: j['input'] as String? ?? '',
  );
}

/// The Channel vote screen.
class ChannelVoteBoard {
  const ChannelVoteBoard({
    required this.weekStart,
    required this.endsAt,
    this.weeklyLimit = 3,
    this.votesLeft = 3,
    this.totalVotes = 0,
    this.canVote = false,
    this.autoCheck = false,
    this.candidates = const [],
    this.winners = const [],
    this.mySuggestions = const [],
    this.readOnly = false,
  });

  final DateTime weekStart, endsAt;
  final int weeklyLimit, votesLeft, totalVotes;

  /// False for guests (they must sign in to vote or suggest).
  final bool canVote;

  /// Suggestions are checked automatically (else they wait for review).
  final bool autoCheck;
  final List<ChannelSuggestion> candidates, winners, mySuggestions;

  /// The static preview: a sample board, nothing can be sent.
  final bool readOnly;

  ChannelVoteBoard copyWith({int? votesLeft, int? totalVotes, List<ChannelSuggestion>? candidates, List<ChannelSuggestion>? mySuggestions}) => ChannelVoteBoard(
    weekStart: weekStart,
    endsAt: endsAt,
    weeklyLimit: weeklyLimit,
    votesLeft: votesLeft ?? this.votesLeft,
    totalVotes: totalVotes ?? this.totalVotes,
    canVote: canVote,
    autoCheck: autoCheck,
    candidates: candidates ?? this.candidates,
    winners: winners,
    mySuggestions: mySuggestions ?? this.mySuggestions,
    readOnly: readOnly,
  );

  static List<ChannelSuggestion> _list(Object? v) => [for (final e in (v as List? ?? const [])) ChannelSuggestion.fromJson((e as Map).cast<String, dynamic>())];

  factory ChannelVoteBoard.fromJson(Map<String, dynamic> j, {bool readOnly = false}) {
    final week = DateTime.tryParse(j['week_start'] as String? ?? '') ?? DateTime.now();
    return ChannelVoteBoard(
      weekStart: week,
      endsAt: DateTime.tryParse(j['ends_at'] as String? ?? '') ?? week.add(const Duration(days: 7)),
      weeklyLimit: (j['weekly_limit'] as num?)?.toInt() ?? 3,
      votesLeft: (j['votes_left'] as num?)?.toInt() ?? 3,
      totalVotes: (j['total_votes'] as num?)?.toInt() ?? 0,
      canVote: j['can_vote'] == true && !readOnly,
      autoCheck: j['auto_check'] == true,
      candidates: _list(j['candidates']),
      winners: _list(j['winners']),
      mySuggestions: _list(j['my_suggestions']),
      readOnly: readOnly,
    );
  }
}

/// The state after a vote or unvote.
class VoteResult {
  const VoteResult({required this.votes, required this.votesLeft, required this.voted});
  final int votes, votesLeft;
  final bool voted;

  factory VoteResult.fromJson(Map<String, dynamic> j) =>
      VoteResult(votes: (j['votes'] as num?)?.toInt() ?? 0, votesLeft: (j['votes_left'] as num?)?.toInt() ?? 0, voted: j['voted'] == true);
}

/// A suggestion that was accepted (or already existed).
class SuggestResult {
  const SuggestResult({required this.suggestion, this.existing = false});
  final ChannelSuggestion suggestion;
  final bool existing;
}

/// A refused suggestion or vote. [code] is the API's error code (sign_in_required,
/// vote_limit, closed, already_added, not_english, shorts_only, video_link, bad_link,
/// channel_not_found, rejected, static); [message] is ready to show.
class ChannelVoteException implements Exception {
  const ChannelVoteException(this.code, this.message);
  final String code, message;
  @override
  String toString() => message;
}

/// Why YouTube would not play a video (POST /v1/videos/{id}/unavailable).
enum UnavailableReason {
  removed('removed'),
  private('private'),
  embedDisabled('embed_disabled'),
  region('region'),
  unknown('unknown');

  const UnavailableReason(this.wire);
  final String wire;
}
