// Invites (referral) and share links (wave 3).

DateTime? _date(Object? v) => v is String ? DateTime.tryParse(v) : null;
int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// A friend who joined with the learner's invite.
class InvitedFriend {
  const InvitedFriend({required this.name, required this.joinedAt, required this.rewarded, this.pending = false});
  final String name;
  final DateTime? joinedAt;

  /// False past the caps of rewarded invites (the friend still got theirs).
  final bool rewarded;

  /// The learner's bonus for this friend waits until the friend has used Solo Tube a
  /// little (watched 10 minutes or saved 3 words).
  final bool pending;

  factory InvitedFriend.fromJson(Map<String, dynamic> j) =>
      InvitedFriend(name: j['name'] as String? ?? '', joinedAt: _date(j['joined_at']), rewarded: j['rewarded'] == true, pending: j['pending'] == true);
}

/// The invite this account claimed.
class Redemption {
  const Redemption({required this.code, required this.inviterName, required this.bonus, this.redeemedAt, this.inviterRewarded = true});
  final String code, inviterName;
  final int bonus;
  final DateTime? redeemedAt;
  final bool inviterRewarded;

  factory Redemption.fromJson(Map<String, dynamic> j) => Redemption(
    code: j['code'] as String? ?? '',
    inviterName: j['inviter_name'] as String? ?? '',
    bonus: _int(j['bonus']),
    redeemedAt: _date(j['redeemed_at']),
    inviterRewarded: j['inviter_rewarded'] != false,
  );
}

/// The Invite friends screen's data (GET /v1/referral).
class ReferralInfo {
  const ReferralInfo({
    required this.code,
    required this.url,
    this.joined = 0,
    this.rewarded = 0,
    this.pending = 0,
    this.bonusEarned = 0,
    this.reward = 100,
    this.maxRewarded = 50,
    this.friends = const [],
    this.redeemed,
    this.canRedeem = false,
    this.redeemUntil,
    this.bonusTranslations = 0,
  });

  final String code, url;
  final int joined, rewarded, bonusEarned, reward, maxRewarded, bonusTranslations;

  /// Friends whose bonus for the learner is still waiting for their first real use.
  final int pending;
  final List<InvitedFriend> friends;
  final Redemption? redeemed;
  final bool canRedeem;
  final DateTime? redeemUntil;

  factory ReferralInfo.fromJson(Map<String, dynamic> j) => ReferralInfo(
    code: j['code'] as String? ?? '',
    url: j['url'] as String? ?? '',
    joined: _int(j['joined']),
    rewarded: _int(j['rewarded']),
    pending: _int(j['pending']),
    bonusEarned: _int(j['bonus_earned']),
    reward: _int(j['reward'] ?? 100),
    maxRewarded: _int(j['max_rewarded'] ?? 50),
    friends: [for (final f in (j['friends'] as List? ?? const [])) InvitedFriend.fromJson((f as Map).cast<String, dynamic>())],
    redeemed: j['redeemed'] is Map ? Redemption.fromJson((j['redeemed'] as Map).cast<String, dynamic>()) : null,
    canRedeem: j['can_redeem'] == true,
    redeemUntil: _date(j['redeem_until']),
    bonusTranslations: _int(j['bonus_translations']),
  );
}

/// A claimed invite (POST /v1/referral/redeem).
class RedeemResult {
  const RedeemResult({required this.redemption, required this.already, required this.bonusTranslations});
  final Redemption redemption;

  /// The same code was claimed before (a retry): nothing new was granted.
  final bool already;
  final int bonusTranslations;

  factory RedeemResult.fromJson(Map<String, dynamic> j) => RedeemResult(
    redemption: Redemption.fromJson(((j['redeemed'] as Map?) ?? const {}).cast<String, dynamic>()),
    already: j['already'] == true,
    bonusTranslations: _int(j['bonus_translations']),
  );
}

/// Why an invite could not be claimed: the server's error code, with the sentence
/// the app shows.
class RedeemException implements Exception {
  const RedeemException(this.code);
  final String code;

  String get message => switch (code) {
    'sign_in_required' => 'Sign in to claim your invite.',
    'unknown_code' => "That code doesn't exist. Check it and try again.",
    'own_code' => "That's your own code. Share it with a friend instead.",
    'already_redeemed' => "You've already claimed an invite on this account.",
    'too_late' => 'Invites can be claimed in the first 7 days after you sign up.',
    'same_device' => "Invites can't be claimed on the inviter's phone. Use your own device.",
    'device_used' => 'An invite was already claimed on this device.',
    'device_required' => 'Invites can be claimed in the Solo Tube app or website. Update the app and try again.',
    'reciprocal' => 'You invited this friend, so their code is for others.',
    'rate_limited' => 'Too many tries. Try again in an hour.',
    _ => "Couldn't reach Solo Tube. Check your connection and try again.",
  };

  @override
  String toString() => message;
}

/// What a share card links to. The server checks the target and writes the link
/// preview itself; [path] is where the app (and the web app) opens it.
sealed class ShareTarget {
  const ShareTarget();

  /// Body of POST /v1/links.
  Map<String, Object?> toJson();

  /// The app route the link opens (also the long link when there is no server).
  String get path;

  /// Identifies the target, so one card asks for its link once.
  String get key => '${toJson()}';

  @override
  bool operator ==(Object other) => other is ShareTarget && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

class VideoShare extends ShareTarget {
  const VideoShare(this.videoId, {this.at = 0});
  final String videoId;
  final int at;
  @override
  Map<String, Object?> toJson() => {'kind': 'video', 'video_id': videoId, 't': at};
  @override
  String get path => '/watch/${Uri.encodeComponent(videoId)}${at > 0 ? '?t=$at' : ''}';
}

/// One subtitle line ([cue] is its id, the "i" of the track).
class SentenceShare extends ShareTarget {
  const SentenceShare(this.videoId, {required this.cue, required this.startSec});
  final String videoId;
  final int cue;
  final double startSec;
  @override
  Map<String, Object?> toJson() => {'kind': 'sentence', 'video_id': videoId, 'cue': cue};
  @override
  String get path => VideoShare(videoId, at: startSec.floor()).path;
}

class ClipShare extends ShareTarget {
  const ClipShare(this.clipId);
  final String clipId;
  @override
  Map<String, Object?> toJson() => {'kind': 'clip', 'clip_id': clipId};
  @override
  String get path => '/clip/${Uri.encodeComponent(clipId)}';

  /// The same route with [shortClipId]: for the static preview's long links, which
  /// have no `/s/<id>` server link (a full UUID wrapped to 3 lines on a card).
  String get shortPath => '/clip/${Uri.encodeComponent(shortClipId(clipId))}';
}

/// A clip id as printed in a link without a server: a UUID becomes its first 12 hex
/// digits (48 bits of an already-hashed v5 UUID: stable, and unique in any catalog
/// the preview ships; the lookup checks). Other ids are kept.
String shortClipId(String id) {
  final hex = id.replaceAll('-', '');
  return id.length == 36 && RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(hex) ? hex.substring(0, 12).toLowerCase() : id;
}

/// Whether link id [q] names clip [id]: the full id, or its [shortClipId].
bool clipIdMatches(String id, String q) => id == q || (q.length == 12 && shortClipId(id) == q.toLowerCase());

class WordShare extends ShareTarget {
  const WordShare(this.word, {this.videoId, this.at = 0});
  final String word;
  final String? videoId;
  final int at;
  @override
  Map<String, Object?> toJson() => {'kind': 'word', 'word': word, if (videoId != null) 'video_id': videoId, if (videoId != null) 't': at};
  @override
  String get path => videoId != null ? VideoShare(videoId!, at: at).path : '/search?q=${Uri.encodeQueryComponent(word)}';
}

class StreakShare extends ShareTarget {
  const StreakShare({required this.tzOffsetMinutes});
  final int tzOffsetMinutes;
  @override
  Map<String, Object?> toJson() => {'kind': 'streak', 'tz_offset': tzOffsetMinutes};
  @override
  String get path => '/home';
}

/// A share link: a short `/s/<id>` link from the server, or the long app link.
class ShareUrl {
  const ShareUrl(this.url, {this.short = false});
  final String url;
  final bool short;

  /// The link as printed on a card: no scheme, no trailing slash.
  String get display => url.replaceFirst(RegExp(r'^https?://'), '').replaceFirst(RegExp(r'/$'), '');
}

/// What a `/s/<id>` link opens.
class ResolvedLink {
  const ResolvedLink({required this.kind, required this.path});
  final String kind, path;

  factory ResolvedLink.fromJson(Map<String, dynamic> j) => ResolvedLink(kind: j['kind'] as String? ?? '', path: j['path'] as String? ?? '/home');
}
