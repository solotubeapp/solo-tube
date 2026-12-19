import '../models/clip.dart';

import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/models.dart';
import 'install_secrets.dart';

/// Small on-device state: onboarding answers, player settings, saved words and,
/// in static (no backend) mode, progress and follows.
class LocalStore {
  LocalStore(this._p, {InstallSecrets? secrets}) : _secrets = secrets ?? PrefsInstallSecrets(_p);
  final SharedPreferences _p;

  /// This install's device id/key and guest-merge token (never in backups on Android).
  final InstallSecrets _secrets;

  /// [secrets]: a store outside the main preferences (InstallSecrets.forThisDevice).
  /// Its keys found in the main preferences come from a build before the move on this
  /// same phone (an update): they move over, so the phone stays the same device for
  /// the server instead of a stale entry counting toward the 3-device limit (QA round 5
  /// Android L7). On a fresh install they came with a backup of another phone and are
  /// dropped: this install gets its own. [updatedInPlace] tells the two apart
  /// ([InstallSecrets.updatedInPlace]).
  static Future<LocalStore> open({InstallSecrets? secrets, Future<bool> Function()? updatedInPlace}) async {
    final p = await SharedPreferences.getInstance();
    if (secrets != null) {
      final found = [
        for (final k in InstallSecrets.keys)
          if (p.containsKey(k)) k,
      ];
      if (found.isNotEmpty) {
        final keep = await (updatedInPlace ?? InstallSecrets.updatedInPlace)();
        for (final k in found) {
          if (keep && secrets.get(k) == null) await secrets.set(k, p.get(k).toString());
          await p.remove(k);
        }
      }
    }
    return LocalStore(p, secrets: secrets);
  }

  // Onboarding / profile -----------------------------------------------------
  bool get onboarded => _p.getBool('onboarded') ?? false;
  Future<void> setOnboarded(bool v) => _p.setBool('onboarded', v);
  String get nativeLang => _p.getString('native_lang') ?? 'vi';
  Future<void> setNativeLang(String v) => _p.setString('native_lang', v);

  /// Whether the learner has confirmed a native language (the first onboarding
  /// step): until then, the first run opens the language picker.
  bool get nativeLangChosen => _p.getBool('native_lang_chosen') ?? false;
  Future<void> setNativeLangChosen(bool v) => _p.setBool('native_lang_chosen', v);
  double get level => _p.getDouble('level') ?? 5;
  Future<void> setLevel(double v) => _p.setDouble('level', v);

  /// The learner's topics. A retired topic (7, TV Shows) or an unreadable entry saved
  /// by an older build is dropped here, so nothing downstream ever sees it.
  List<int> get topics => Topic.activeOnly([for (final s in _p.getStringList('topics') ?? const <String>[]) ?int.tryParse(s)]);
  Future<void> setTopics(List<int> v) => _p.setStringList('topics', [for (final t in v) '$t']);

  /// Whether Home should ask the learner, once, to pick topics again: their saved
  /// choice lost a retired topic (TV Shows) and fewer than [Topic.minPicked] remain
  /// (QA round 6 Android L5: they saw "0 selected" and were never asked).
  bool get shouldAskToRepickTopics {
    if (!onboarded || (_p.getBool('topics_repick_asked') ?? false)) return false;
    final saved = [for (final s in _p.getStringList('topics') ?? const <String>[]) ?int.tryParse(s)];
    return saved.any((id) => !Topic.isActive(id)) && topics.length < Topic.minPicked;
  }

  Future<void> setAskedToRepickTopics() => _p.setBool('topics_repick_asked', true);

  /// The guest of builds without Firebase: this install's (never in backups on Android).
  String? get guestId => _secrets.get('guest_id');
  Future<void> setGuestId(String v) => _secrets.set('guest_id', v);

  // Player settings ----------------------------------------------------------
  Map<String, Object?> get settings {
    final raw = _p.getString('settings');
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, Object?>();
  }

  Future<void> mergeSettings(Map<String, Object?> patch) => _p.setString('settings', jsonEncode({...settings, ...patch}));

  // Saved words --------------------------------------------------------------
  List<SavedWord> get savedWords {
    final raw = _p.getString('saved_words');
    if (raw == null) return [];
    return [for (final j in jsonDecode(raw) as List) SavedWord.fromJson((j as Map).cast<String, dynamic>())];
  }

  Future<void> setSavedWords(List<SavedWord> v) => _p.setString('saved_words', jsonEncode([for (final w in v) w.toJson()]));

  // Static-mode progress & follows -------------------------------------------
  Map<String, List<num>> get progress {
    final raw = _p.getString('progress');
    if (raw == null) return {};
    return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k as String, (v as List).cast<num>()));
  }

  /// position, duration, updatedAt(ms) per video.
  Future<void> saveProgress(String id, double pos, int dur) {
    final p = progress..[id] = [pos, dur, DateTime.now().millisecondsSinceEpoch];
    return _p.setString('progress', jsonEncode(p));
  }

  Set<String> get follows => (_p.getStringList('follows') ?? const <String>[]).toSet();
  Future<void> setFollows(Set<String> v) => _p.setStringList('follows', v.toList());

  // A guest -> account merge that could not reach the server yet. The guest's Firebase
  // token is only valid for about an hour, so it is retried on the next launches
  // within that window.
  (String token, DateTime at)? get pendingMerge {
    final t = _secrets.get('pending_merge_token');
    final at = int.tryParse(_secrets.get('pending_merge_at') ?? '');
    return t == null || at == null ? null : (t, DateTime.fromMillisecondsSinceEpoch(at));
  }

  Future<void> setPendingMerge(String? token) async {
    if (token == null) {
      await _secrets.set('pending_merge_token', null);
      await _secrets.set('pending_merge_at', null);
    } else {
      await _secrets.set('pending_merge_token', token);
      await _secrets.set('pending_merge_at', '${DateTime.now().millisecondsSinceEpoch}');
    }
  }

  // Wave 2: words sync (outbox, cursor) and streak days. Opaque JSON documents owned
  // by core/words.dart and core/streak.dart.
  Map<String, dynamic>? get wordsSync => _json('words_sync');
  Future<void> setWordsSync(Map<String, dynamic> v) => _p.setString('words_sync', jsonEncode(v));
  Map<String, dynamic>? get streak => _json('streak');
  Future<void> setStreak(Map<String, dynamic> v) => _p.setString('streak', jsonEncode(v));

  Map<String, dynamic>? _json(String key) {
    final raw = _p.getString(key);
    return raw == null ? null : (jsonDecode(raw) as Map).cast<String, dynamic>();
  }

  // Dictation + AI explain (wave 2) -------------------------------------------
  // Small JSON documents owned by features/dictation and features/explain.

  Map<String, Object?> get dictationState {
    final raw = _p.getString('dictation_state');
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, Object?>();
  }

  Future<void> setDictationState(Map<String, Object?> v) => _p.setString('dictation_state', jsonEncode(v));

  /// Static preview only: sentences explained on this device (videoId:cue), which
  /// stand in for the server's lifetime Free counter.
  List<String> get explainUsed => _p.getStringList('explain_used') ?? const [];
  Future<void> setExplainUsed(List<String> v) => _p.setStringList('explain_used', v);

  // Clips (wave 2) -----------------------------------------------------------
  /// Saved clips, most recently saved first (source of truth on the device; synced
  /// to the account in the background).
  List<Clip> get savedClips {
    final raw = _p.getString('saved_clips');
    if (raw == null) return [];
    return [for (final j in jsonDecode(raw) as List) Clip.fromJson((j as Map).cast<String, dynamic>())];
  }

  Future<void> setSavedClips(List<Clip> v) => _p.setString('saved_clips', jsonEncode([for (final c in v) c.toJson()]));

  /// Save / unsave operations not yet confirmed by the server (clip id -> saved).
  Map<String, bool> get pendingClipSaves {
    final raw = _p.getString('clip_saves_pending');
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, bool>();
  }

  Future<void> setPendingClipSaves(Map<String, bool> v) => _p.setString('clip_saves_pending', jsonEncode(v));

  /// Whose saved clips and pending saves these are: the uid and whether it was a
  /// guest. Null until the first identity is known.
  ({String uid, bool guest})? get savedClipsOwner {
    final raw = _p.getString('saved_clips_owner');
    if (raw == null) return null;
    final j = (jsonDecode(raw) as Map).cast<String, Object?>();
    final uid = j['uid'] as String?;
    return uid == null ? null : (uid: uid, guest: j['guest'] as bool? ?? true);
  }

  Future<void> setSavedClipsOwner(String uid, {required bool guest}) => _p.setString('saved_clips_owner', jsonEncode({'uid': uid, 'guest': guest}));

  /// Saves of accounts that signed out before they reached the server (uid -> clip
  /// id -> saved), sent when that account signs in here again.
  Map<String, Map<String, bool>> get parkedClipSaves {
    final raw = _p.getString('clip_saves_parked');
    if (raw == null) return {};
    return {for (final e in (jsonDecode(raw) as Map).entries) e.key as String: (e.value as Map).cast<String, bool>()};
  }

  Future<void> setParkedClipSaves(Map<String, Map<String, bool>> v) => _p.setString('clip_saves_parked', jsonEncode(v));

  /// Clips viewed recently (clip id -> viewed at, ms), for "not recently seen" ranking
  /// in static mode. Bounded: entries older than [seenWindow] or past 500 are dropped.
  Map<String, int> get seenClips {
    final raw = _p.getString('clips_seen');
    return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, int>();
  }

  static const seenWindow = Duration(days: 7);

  Future<void> markClipSeen(String id, {DateTime? at}) {
    final now = (at ?? DateTime.now()).millisecondsSinceEpoch;
    final cutoff = now - seenWindow.inMilliseconds;
    final m = seenClips..removeWhere((_, t) => t < cutoff);
    m[id] = now;
    if (m.length > 500) {
      final keep = (m.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(500);
      return _p.setString('clips_seen', jsonEncode(Map.fromEntries(keep)));
    }
    return _p.setString('clips_seen', jsonEncode(m));
  }

  // Search & notifications (wave 2) -----------------------------------------
  /// Stable id of this app install (push tokens are stored per install).
  String get deviceId {
    final id = _secrets.get('device_id');
    if (id != null) return id;
    final fresh = const Uuid().v4();
    _secrets.set('device_id', fresh);
    return fresh;
  }

  /// The install's secret key (wave 3): sent with [deviceId] so a copied id alone does
  /// not count as this device on the server. Never shown or sent anywhere else.
  String get deviceKey {
    final k = _secrets.get('device_key');
    if (k != null) return k;
    final r = Random.secure();
    final fresh = base64Url.encode([for (var i = 0; i < 32; i++) r.nextInt(256)]).replaceAll('=', '');
    _secrets.set('device_key', fresh);
    return fresh;
  }

  // Invites (wave 3) -----------------------------------------------------------
  /// An invite code to claim once signed in: {"code": ..., "at": ms}. The /i/<code>
  /// landing page writes the same key in the browser (localStorage
  /// "flutter.pending_invite"), so a code opened on the web survives sign-up.
  Map<String, dynamic>? get pendingInvite {
    try {
      return _json('pending_invite');
    } catch (_) {
      return null; // written by the landing page: never trust its shape
    }
  }

  Future<void> setPendingInvite(Map<String, dynamic>? v) => v == null ? _p.remove('pending_invite') : _p.setString('pending_invite', jsonEncode(v));

  List<String> get recentSearches => _p.getStringList('recent_searches') ?? const [];
  Future<void> setRecentSearches(List<String> v) => _p.setStringList('recent_searches', v);

  /// The pre-permission screen was shown (it is offered once, on the first follow).
  bool get notifPermissionAsked => _p.getBool('notif_permission_asked') ?? false;
  Future<void> setNotifPermissionAsked(bool v) => _p.setBool('notif_permission_asked', v);

  Map<String, Object?>? get notificationSettings {
    final raw = _p.getString('notification_settings');
    return raw == null ? null : (jsonDecode(raw) as Map).cast<String, Object?>();
  }

  Future<void> setNotificationSettings(Map<String, Object?> v) => _p.setString('notification_settings', jsonEncode(v));

  /// The push settings the app shows, with the account they belong to and whether a
  /// change still has to reach the server. Owned by NotificationSettingsNotifier
  /// (`notificationSettings` above is the static mode's server copy).
  Map<String, dynamic>? get notificationSettingsSync => _json('notification_settings_sync');
  Future<void> setNotificationSettingsSync(Map<String, dynamic> v) => _p.setString('notification_settings_sync', jsonEncode(v));

  // Static mode: per-channel mute and which derived notifications were read.
  Set<String> get mutedChannels => (_p.getStringList('muted_channels') ?? const <String>[]).toSet();
  Future<void> setMutedChannels(Set<String> v) => _p.setStringList('muted_channels', v.toList());
  Set<String> get readNotifications => (_p.getStringList('read_notifications') ?? const <String>[]).toSet();
  Future<void> setReadNotifications(Set<String> v) => _p.setStringList('read_notifications', v.toList());

  // Profile (wave 2): saved videos ("Save for later"): the device's list, unsent
  // saves and the identity they belong to. Owned by features/profile/saved_videos.dart.
  Map<String, dynamic>? get savedVideosSync => _json('saved_videos_sync');
  Future<void> setSavedVideosSync(Map<String, dynamic> v) => _p.setString('saved_videos_sync', jsonEncode(v));

  // Premium (wave 3) ---------------------------------------------------------
  /// The server's last entitlement answer (offline starts keep Premium).
  Map<String, dynamic>? get entitlement => _json('entitlement');
  Future<void> setEntitlement(Map<String, dynamic>? v) => v == null ? _p.remove('entitlement') : _p.setString('entitlement', jsonEncode(v));

  /// Words translated today in the static preview (no server counts them there).
  ({String day, List<String> words}) get translations {
    final j = _json('translations');
    return (day: j?['day'] as String? ?? '', words: [for (final w in (j?['words'] as List? ?? const [])) '$w']);
  }

  Future<void> setTranslations(String day, List<String> words) => _p.setString('translations', jsonEncode({'day': day, 'words': words}));

  /// The Premium period the learner chose "Continue with Free on this device" for
  /// (the DeviceLimit screen is not shown again for it).
  String? get deviceLimitDismissed => _p.getString('device_limit_dismissed');
  Future<void> setDeviceLimitDismissed(String? v) => v == null ? _p.remove('device_limit_dismissed') : _p.setString('device_limit_dismissed', v);

  Future<void> clearAll() async {
    await _p.clear();
    for (final k in InstallSecrets.keys) {
      await _secrets.set(k, null);
    }
  }
}
